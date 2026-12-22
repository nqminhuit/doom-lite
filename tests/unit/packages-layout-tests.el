;;; packages-layout-tests.el --- built-in packages resolve inside the Emacs install -*- lexical-binding: t; -*-

(require 'ert)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(defconst pl-test-root th-root)

(defconst pl-test-builtins
  '(compat project eldoc seq external-completion which-key use-package flymake
    vc vc-annotate smerge-mode eglot jsonrpc xref transient treesit))

(defun pl-test--path (rel) (expand-file-name rel pl-test-root))

(ert-deftest pl-test-built-ins-come-from-emacs ()
  "Under `emacs -Q', every built-in package resolves inside the Emacs install."
  (dolist (name pl-test-builtins)
    (let ((file (locate-library (symbol-name name))))
      (should file)
      (should (file-in-directory-p file lisp-directory))
      (should-not (file-in-directory-p file (pl-test--path ".local"))))))

(provide 'packages-layout-tests)
;;; packages-layout-tests.el ends here
