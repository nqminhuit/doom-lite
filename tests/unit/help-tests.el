;;; help-tests.el --- doom/describe-module and the removed doom-docs -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'dired)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(defconst help-test--root th-root)

(load (expand-file-name "tests/config-dir.el" help-test--root) nil t)
(th-load-core)
(defvar doom-emacs-dir nil)
(load (expand-file-name "lisp/lib/help.el" help-test--root) nil t)

(defun help-test--describe (dir)
  "Run `doom/describe-module' with the module at DIR; return (FILE . MAJOR-MODE) of the visited buffer."
  (cl-letf (((symbol-function 'doom-module-locate-path) (lambda (&rest _) dir)))
    (save-window-excursion
      (doom/describe-module (list 'doom :lang 'go))
      (prog1 (cons buffer-file-name major-mode)
        (kill-buffer (current-buffer))))))

(defmacro help-test--with-dir (var &rest body)
  (declare (indent 1))
  `(let ((,var (make-temp-file "help-test" t)))
     (unwind-protect (progn ,@body) (delete-directory ,var t))))

(ert-deftest help/describe-module-visits-dir ()
  (help-test--with-dir dir
    (should (eq (cdr (help-test--describe dir)) 'dired-mode))))

(ert-deftest help/describe-module-missing-dir-errors ()
  (should-error (help-test--describe nil) :type 'user-error)
  (should-error (help-test--describe "/nonexistent/doom-lite-help-test") :type 'user-error))

(ert-deftest help/describe-active-minor-mode-describes-picked-mode ()
  (let (described)
    (with-temp-buffer
      (auto-fill-mode 1)
      (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "auto-fill-mode"))
                ((symbol-function 'describe-function) (lambda (sym) (push sym described))))
        (call-interactively #'doom/describe-active-minor-mode)))
    (should (equal described '(auto-fill-mode)))))

(ert-deftest help/package-config-jumps-to-matching-line ()
  (help-test--with-dir dir
    (let ((file (expand-file-name "x.el" dir))
          (doom-emacs-dir (file-name-as-directory dir)))
      (write-region "l1\nl2\nl3\nl4\nl5\n" nil file nil 'silent)
      (save-window-excursion
        (cl-letf (((symbol-function 'doom--help-package-configs)
                   (lambda (_) (list "x.el:3:match")))
                  ((symbol-function 'completing-read)
                   (lambda (&rest _) "x.el:3:match")))
          (doom/help-package-config 'foo))
        (should (equal buffer-file-name file))
        (should (= (line-number-at-pos) 3))
        (kill-buffer (current-buffer))))))

(defconst help-test--banned '("doom-docs" "doom/docs" "doom/help-search-headings"))

(ert-deftest help/no-mentions-of-removed-docs ()
  (let (hits)
    (dolist (d (list "lisp" "modules" (tcd-config-dir)))
      (dolist (f (directory-files-recursively
                  (expand-file-name d help-test--root) "\\.el\\'"))
        (with-temp-buffer
          (insert-file-contents f)
          (dolist (s help-test--banned)
            (goto-char (point-min))
            (when (search-forward s nil t) (push (cons f s) hits))))))
    (should-not hits)))

;;; help-tests.el ends here
