;;; loaddefs-tests.el --- loaddefs scanning uses loaddefs-gen, not `autoload' -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'subr-x)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(defconst ldt--root th-root)

(defvar ldt--bootstrap
  (format "(progn
  (require 'subr-x)
  (defvar doom-emacs-dir %S)
  (defvar doom-core-dir (expand-file-name \"lisp/\" doom-emacs-dir))
  (defvar doom-user-dir (file-name-as-directory (make-temp-file \"ldt-user\" t)))
  (defvar doom-data-dir (file-name-as-directory (make-temp-file \"ldt-data\" t)))
  (defvar doom-local-dir (file-name-as-directory (make-temp-file \"ldt-local\" t)))
  (defvar doom-module-load-path nil)
  (defmacro print! (&rest _) nil)
  (defmacro print-group! (&rest body) (macroexp-progn body))
  (dolist (f '(\"lisp/doom-lib.el\" \"lisp/lib/files.el\" \"lisp/lib/process.el\"
               \"lisp/doom-modules.el\" \"lisp/cli/loaddefs.el\"))
    (load (expand-file-name f doom-emacs-dir) nil t)))"
                  ldt--root)
  "Form that loads the doom core pieces doom-loaddefs needs, for `emacs --batch'.")

(unless (fboundp 'doom-loaddefs-scan)
  (eval `(progn
           (defvar doom-emacs-dir ,ldt--root)
           (defvar doom-core-dir (expand-file-name "lisp/" doom-emacs-dir))
           (defvar doom-user-dir (file-name-as-directory (make-temp-file "ldt-user" t)))
           (defvar doom-data-dir (file-name-as-directory (make-temp-file "ldt-data" t)))
           (defvar doom-local-dir (file-name-as-directory (make-temp-file "ldt-local" t)))
           (defvar doom-module-load-path nil)
           (defmacro print! (&rest _) nil)
           (defmacro print-group! (&rest body) (macroexp-progn body))
           (dolist (f '("lisp/doom-lib.el" "lisp/lib/files.el" "lisp/lib/process.el"
                        "lisp/doom-modules.el" "lisp/cli/loaddefs.el"))
             (load (expand-file-name f doom-emacs-dir) nil t)))
        t))

(defun ldt--fixture (contents)
  "Write CONTENTS to a temp .el file and return its path."
  (let ((file (make-temp-file "ldt-fixture" nil ".el")))
    (with-temp-file file (insert contents))
    file))

(defun ldt--find-forms (tree pred)
  "All subforms of TREE (recursively) that satisfy PRED."
  (let (found)
    (cl-labels ((walk (x)
                  (when (funcall pred x) (push x found))
                  (when (consp x)
                    (walk (car x))
                    (walk (cdr x)))))
      (walk tree))
    (nreverse found)))

(defun ldt--autoload-forms (tree)
  (ldt--find-forms tree (lambda (x) (and (consp x) (eq (car x) 'autoload)))))

(defun ldt--autoload-name (form)
  "The unquoted function name of the autoload FORM."
  (cadr (nth 1 form)))

(ert-deftest loaddefs/does-not-load-obsolete-autoload-library ()
  (let ((fixture (ldt--fixture ";;;###autoload (defun ldt-foo () (interactive) 1)\n"))
        (emacs (expand-file-name invocation-name invocation-directory)))
    (unwind-protect
        (with-temp-buffer
          (let ((status (call-process
                         emacs nil t nil "--batch" "-Q" "--eval"
                         (format "(progn %s (doom-loaddefs-scan %S) (princ (format \"%%S\" (featurep 'autoload))))"
                                 ldt--bootstrap fixture))))
            (should (eq status 0))
            (should (equal (buffer-string) "nil"))))
      (delete-file fixture))))

(ert-deftest loaddefs/autoload-uses-absolute-abbreviated-path ()
  (let* ((fixture (ldt--fixture ";;;###autoload\n(defun ldt-foo () (interactive) 1)\n"))
         (forms (doom-loaddefs-scan fixture))
         (expected (abbreviate-file-name (file-name-sans-extension fixture)))
         (match (cl-find-if (lambda (f) (eq (ldt--autoload-name f) 'ldt-foo))
                            (ldt--autoload-forms forms))))
    (unwind-protect
        (progn
          (should match)
          (should (equal match `(autoload 'ldt-foo ,expected nil t))))
      (delete-file fixture))))

(ert-deftest loaddefs/keeps-source-order ()
  (let* ((fixture (ldt--fixture (concat ";;;###autoload\n(defun ldt-a () 1)\n"
                                        ";;;###autoload\n(defun ldt-b () 2)\n"
                                        ";;;###autoload\n(defun ldt-c () 3)\n")))
         (names (mapcar #'ldt--autoload-name
                        (ldt--autoload-forms (doom-loaddefs-scan fixture)))))
    (unwind-protect
        (should (equal (cl-remove-if-not (lambda (n) (memq n '(ldt-a ldt-b ldt-c))) names)
                       '(ldt-a ldt-b ldt-c)))
      (delete-file fixture))))

(ert-deftest loaddefs/inline-autoload-form-is-copied ()
  (let* ((fixture (ldt--fixture ";;;###autoload (put 'ldt-sym 'ldt-prop 42)\n"))
         (forms (doom-loaddefs-scan fixture)))
    (unwind-protect
        (should (member '(put 'ldt-sym 'ldt-prop 42)
                        (ldt--find-forms forms (lambda (x) (equal x '(put 'ldt-sym 'ldt-prop 42))))))
      (delete-file fixture))))

(ert-deftest loaddefs/defcli-becomes-defcli-autoload ()
  (let* ((fixture (ldt--fixture ";;;###autoload (defcli! ldt-cmd () \"doc\" t)\n"))
         (forms (doom-loaddefs--read (list fixture) #'doom-loaddefs--scan-file)))
    (unwind-protect
        (should (ldt--find-forms forms
                                 (lambda (x) (and (consp x)
                                                  (eq (car x) 'defcli-autoload!)
                                                  (eq (cadr x) 'ldt-cmd)))))
      (delete-file fixture))))

(ert-deftest loaddefs/autodef-in-enabled-module ()
  (let* ((fixture (ldt--fixture ";;;###autodef\n(defun ldt-ad (x) x)\n"))
         (buffer (generate-new-buffer " *ldt-autodef*")))
    (unwind-protect
        (progn
          (doom-loaddefs--scan-autodefs fixture buffer 'ldt-mod t)
          (let ((forms (with-current-buffer buffer
                         (goto-char (point-min))
                         (let (out)
                           (condition-case nil
                               (while t (push (read (current-buffer)) out))
                             (end-of-file))
                           (nreverse out)))))
            (should (cl-find-if (lambda (f) (and (eq (car f) 'autoload) (eq (ldt--autoload-name f) 'ldt-ad)))
                                forms))
            (should (member '(put 'ldt-ad 'doom-module 'ldt-mod) forms))))
      (kill-buffer buffer)
      (delete-file fixture))))

(provide 'loaddefs-tests)
;;; loaddefs-tests.el ends here
