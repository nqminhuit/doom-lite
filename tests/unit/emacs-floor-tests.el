;;; emacs-floor-tests.el --- Emacs 31 is the minimum; old backports are gone -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(defconst ef-test-root th-root)

(defconst ef-test-builtins
  '(ensure-list always file-name-concat with-environment-variables
    file-name-with-extension dlet with-memoization pos-bol pos-eol
    static-if static-when static-unless
    treesit-available-p treesit-library-abi-version treesit-language-abi-version
    major-mode-remap mode-line-invisible-mode))

(ert-deftest ef-test-shimmed-symbols-are-builtin ()
  (dolist (sym ef-test-builtins)
    (should (fboundp sym))))

(ert-deftest ef-test-backport-shims-removed ()
  (dolist (file '("lisp/doom-lib.el" "lisp/doom-emacs.el"))
    (with-temp-buffer
      (insert-file-contents (expand-file-name file ef-test-root))
      (dolist (sym ef-test-builtins)
        (should-not (search-forward (format "(unless (fboundp '%s)" sym) nil t))
        (goto-char (point-min))))))

(ert-deftest ef-test-doom-requires-emacs-31 ()
  (let ((form (with-temp-buffer
                (insert-file-contents (expand-file-name "lisp/doom.el" ef-test-root))
                (goto-char (point-min))
                (should (re-search-forward "^(when (version< emacs-version \"31.1\")" nil t))
                (goto-char (match-beginning 0))
                (read (current-buffer)))))
    (let ((emacs-version "31.0.90"))
      (should-error (eval form t) :type 'user-error))
    (let ((emacs-version "31.1"))
      (should-not (eval form t)))))

;;; emacs-floor-tests.el ends here
