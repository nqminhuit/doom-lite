;;; tools/tree-sitter/doctor.el -*- lexical-binding: t; -*-

(unless (bound-and-true-p module-file-suffix)  ; requires dynamic-modules support
  (error! "Emacs not built with dynamic modules support"))

(unless (treesit-available-p)
  (error! "Emacs not built with tree-sitter support!"))

(when (treesit-available-p)
  (load (doom-module-expand-path '(:tools . tree-sitter) "autoload/tree-sitter.el") nil t)
  (when-let* ((missing (+tree-sitter-missing-grammars
                        (list (doom-profile-data-dir t "tree-sitter")))))
    (pcase-dolist (`((,group . ,name) . ,langs) missing)
      (warn! "Missing tree-sitter grammars for %s %s: %s" group name
             (mapconcat #'symbol-name langs ", ")))
    (explain! "Open a file of that language and answer y to the install prompt, or run M-x treesit-install-language-grammar.")))
