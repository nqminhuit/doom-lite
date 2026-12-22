;;; evil-ex-tests.el --- ex commands in modules/editor/evil/autoload/ex.el -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(defconst eex--root th-root)

(th-add-evil-to-load-path "general")

(defconst eex--evil-p (require 'evil nil t))
(when eex--evil-p
  (load (expand-file-name "modules/editor/evil/autoload/ex.el" eex--root) nil t)
  ;; Same mapping as modules/editor/evil/+commands.el.
  (evil-ex-define-cmd "killm[atch]" #'+evil:kill-matching-buffers))

(defmacro eex--test (name &rest body)
  (declare (indent 1))
  `(ert-deftest ,(intern (format "evil-ex/%s" name)) ()
     (skip-unless eex--evil-p)
     ,@body))

(defun eex--run-killm (cmd)
  "Run ex CMD with `doom/kill-matching-buffers' stubbed; return its argument lists."
  (let (calls)
    (cl-letf (((symbol-function 'doom/kill-matching-buffers)
               (lambda (&rest args) (push args calls)))
              ((symbol-function 'doom-project-buffer-list)
               (lambda () '(project-buf))))
      (evil-ex-execute cmd))
    calls))

(eex--test killmatch-without-bang-uses-all-buffers
  (should (equal (eex--run-killm "killm foo") '(("foo" nil)))))

(eex--test killmatch-with-bang-uses-project-buffers
  (should (equal (eex--run-killm "killm! foo") '(("foo" (project-buf))))))

;;; evil-ex-tests.el ends here
