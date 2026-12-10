;;; test-helper.el --- paths and loaders shared by the unit tests -*- lexical-binding: t; -*-

;; Each unit file loads this first; the packages suites load tests/packages-harness.el instead.

(defconst th-root
  (expand-file-name "../" (file-name-directory (or load-file-name buffer-file-name)))
  "Repo root, with a trailing slash.")

(defun th-path (rel)
  "Absolute path of REL under the repo root."
  (expand-file-name rel th-root))

(defun th-load-core (&rest files)
  "Load lisp/doom-lib.el, then FILES (paths relative to the repo root)."
  (dolist (file (cons "lisp/doom-lib.el" files))
    (load (th-path file) nil t)))

(load (th-path "tests/packages-paths.el") nil t)

(defun th-add-evil-to-load-path (&rest packages)
  "Add the built evil, goto-chg and PACKAGES dirs to `load-path' when they exist."
  (dolist (pkg (append '("evil" "goto-chg") packages))
    (let ((dir (tpp-build-dir th-root pkg)))
      (when (file-directory-p dir) (add-to-list 'load-path dir)))))

(provide 'test-helper)
;;; test-helper.el ends here
