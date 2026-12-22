;;; install-grammars.el --- install the tree-sitter grammars smoke needs, at doom-lite's pins  -*- lexical-binding: t; -*-
;; Usage: emacs --batch -Q -l tests/install-grammars.el --eval '(ig-install "OUT-DIR")'
;; Reuses the recipe table in modules/tools/tree-sitter/config.el so CI builds the same grammars as a real install.
(require 'cl-lib)
(require 'treesit)

(defconst ig-module-dir
  (expand-file-name "../modules/tools/tree-sitter/"
                    (file-name-directory (or load-file-name buffer-file-name))))

(defconst ig-config (expand-file-name "config.el" ig-module-dir))

(load (expand-file-name "autoload/tree-sitter.el" ig-module-dir) nil t)

(defconst ig-languages
  (delete-dups (apply #'append (mapcar #'cdr +tree-sitter-module-grammars)))
  "Every grammar the enabled modules load on startup, from the module's own table.")

(defun ig-recipes ()
  "The `treesit-language-source-alist' entries from the module's recipe table."
  (cl-letf (((symbol-function '+tree-sitter-source)
             (lambda (name &rest args)
               (cons name (list (plist-get args :url) (plist-get args :rev) (plist-get args :source-dir)
                                nil nil (plist-get args :commit))))))
    (with-temp-buffer
      (insert-file-contents ig-config)
      (search-forward "(dolist (map `(")
      (goto-char (match-beginning 0))
      (let (alist)
        (dolist (map (eval (cadr (cadr (read (current-buffer)))) t))
          (push (apply #'+tree-sitter-source map) alist))
        (nreverse alist)))))

(defun ig-install (out-dir)
  "Build every grammar in `ig-languages' into OUT-DIR that is not already there."
  (let ((treesit-language-source-alist (ig-recipes))
        (warning-minimum-level :error)) ; the post-install load check looks in the wrong dir and only warns
    (make-directory out-dir t)
    (dolist (lang ig-languages)
      (unless (file-exists-p (expand-file-name (format "libtree-sitter-%s%s" lang module-file-suffix) out-dir))
        (treesit-install-language-grammar lang out-dir)))))
