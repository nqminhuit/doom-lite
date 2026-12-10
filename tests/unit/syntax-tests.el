;;; syntax-tests.el --- flymake backend cleanup -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'flymake)
(require 'sh-script)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(defconst syntax-test--root th-root)

;; Evaluate only the hook function; the rest of config.el needs Doom macros.
(with-temp-buffer
  (insert-file-contents (expand-file-name "modules/checkers/syntax/config.el" syntax-test--root))
  (goto-char (point-min))
  (let (form)
    (while (and (not form) (not (eobp)))
      (let ((f (read (current-buffer))))
        (when (and (eq (car-safe f) 'defun)
                   (eq (nth 1 f) '+syntax-drop-missing-shellcheck-h))
          (setq form f))))
    (eval form t)))

;; The ESC hook sits inside an `add-hook!' form, so its tick defvar and defun are read out by name.
(defun syntax-test--esc-forms ()
  (with-temp-buffer
    (insert-file-contents (expand-file-name "modules/checkers/syntax/config.el" syntax-test--root))
    (goto-char (point-min))
    (let (out)
      (condition-case nil
          (while t
            (let ((f (read (current-buffer))))
              (cond ((eq (car-safe f) 'defvar-local) (push f out))
                    ((eq (car-safe f) 'add-hook!) (push (car (last f)) out)))))
        (end-of-file nil))
      (nreverse out))))

(dolist (f (syntax-test--esc-forms))
  (eval f t))

(defmacro syntax-test--with-flymake (count &rest body)
  "Run BODY in a temp buffer with flymake on; `flymake-start' calls are counted in COUNT."
  (declare (indent 1))
  `(let ((,count 0))
     (with-temp-buffer
       (setq-local flymake-mode t)
       (cl-letf (((symbol-function 'flymake-start) (lambda (&rest _) (cl-incf ,count))))
         ,@body))))

(defun syntax-test--sh-backends (program)
  (let ((sh-shellcheck-program program)
        (sh-base-mode-hook (list #'+syntax-drop-missing-shellcheck-h)))
    (with-temp-buffer
      (sh-mode)
      (memq #'sh-shellcheck-flymake flymake-diagnostic-functions))))

(ert-deftest syntax/missing-shellcheck-backend-removed ()
  (should-not (syntax-test--sh-backends "no-such-shellcheck-program")))

(ert-deftest syntax/present-shellcheck-backend-kept ()
  (should (syntax-test--sh-backends "sh")))

(ert-deftest syntax/esc-checks-on-first-escape ()
  (syntax-test--with-flymake calls
    (should-not (+syntax-check-buffer-h))
    (should (= 1 calls))))

(ert-deftest syntax/esc-skips-unchanged-buffer ()
  (syntax-test--with-flymake calls
    (+syntax-check-buffer-h)
    (+syntax-check-buffer-h)
    (should (= 1 calls))))

(ert-deftest syntax/esc-rechecks-after-edit ()
  (syntax-test--with-flymake calls
    (+syntax-check-buffer-h)
    (insert "x")
    (+syntax-check-buffer-h)
    (should (= 2 calls))))

(ert-deftest syntax/esc-ignores-buffers-without-flymake ()
  (let ((calls 0))
    (with-temp-buffer
      (cl-letf (((symbol-function 'flymake-start) (lambda (&rest _) (cl-incf calls))))
        (should-not (+syntax-check-buffer-h))))
    (should (= 0 calls))))
