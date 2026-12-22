;;; test-helper.el --- paths, temp dirs and loaders shared by the unit tests -*- lexical-binding: t; -*-

;; Each unit file loads this first. The packages suites also load packages-harness.el, which builds on it.

(defconst th-root
  (expand-file-name "../" (file-name-directory (or load-file-name buffer-file-name)))
  "Repo root, with a trailing slash.")

(defun th-path (rel)
  "Absolute path of REL under the repo root."
  (expand-file-name rel th-root))

;; Valued defvars make these special in every file, so tests can `let'-bind them.
(defvar doom-emacs-dir th-root)
(defvar doom-core-dir (th-path "lisp/"))
(defvar doom-user-dir nil)
(defvar doom-data-dir nil)
(defvar doom-local-dir nil)
(defvar doom-state-dir nil)
(defvar doom-module-load-path nil)

(defvar th-output nil "Lines the stubbed CLI output macros printed, newest first.")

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

(defun th-setup-doom-dirs (prefix &rest kinds)
  "Point the doom dir variables at the repo, and KINDS (user, data, local, state) at dirs under one temp root named PREFIX.
The root is deleted when Emacs exits. Return it, with a trailing slash."
  (let ((root (file-name-as-directory (make-temp-file prefix t))))
    (add-hook 'kill-emacs-hook (lambda () (delete-directory root t)))
    (setq doom-emacs-dir th-root
          doom-core-dir (th-path "lisp/")
          doom-module-load-path nil)
    (dolist (kind kinds)
      (let ((dir (file-name-as-directory (expand-file-name (symbol-name kind) root))))
        (make-directory dir t)
        (set (intern (format "doom-%s-dir" kind)) dir)))
    root))

(defconst th-package-files
  '("lisp/lib/files.el" "lisp/lib/process.el" "lisp/doom-modules.el" "lisp/doom-packages.el"
    ;; sh.el must precede any file that expands the `sh!' macro when loaded.
    "lisp/cli/sh.el")
  "The package core, in load order, relative to the repo root.")

(defun th-load-packages (&rest files)
  "Load lisp/doom-lib.el, the package core, then FILES (relative to the repo root)."
  (apply #'th-load-core (append th-package-files files)))

(defun th-stub-cli-output ()
  "Stand in for the CLI output macros: they evaluate their arguments and record the text in `th-output'."
  (defun relpath (path &optional dir)
    "Stand-in for the `relpath' argument form that print.el's `print!' accepts."
    (file-relative-name (expand-file-name path (or dir default-directory)) (or dir default-directory)))
  (eval '(defmacro print! (msg &rest args)
           (let ((fmt (if (consp msg) (cadr msg) msg))
                 (kind-args (if (consp msg) (cddr msg) nil)))
             `(push (apply #'format ,fmt (list ,@kind-args ,@args)) th-output)))
        t)
  (eval '(defmacro print-group! (&rest body) (macroexp-progn body)) t)
  (eval '(defmacro format! (msg &rest args) `(format ,msg ,@args)) t))

(provide 'test-helper)
;;; test-helper.el ends here
