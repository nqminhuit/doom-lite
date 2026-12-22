;;; minh-bindings-tests.el --- personal keybindings, real buffers and autoloads -*- lexical-binding: t; -*-

(require 'ert)
(require 'seq)
(require 'sh-script)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(defconst mbt--root th-root)

(load (expand-file-name "tests/config-dir.el" mbt--root) nil t)

(defun mbt--path (rel) (expand-file-name rel mbt--root))

(th-add-evil-to-load-path "general")
(defvar doom-after-init-hook nil)
(defvar doom-after-modules-init-hook nil)
(th-load-core "lisp/lib/buffers.el")
(unless (fboundp 'modulep!) (defmacro modulep! (&rest _) nil))

(defconst mbt--evil-p (require 'evil nil t))
(when mbt--evil-p
  (load (mbt--path "modules/doom/compat/+keybinds.el") nil t))

(defvar magit-mode-map nil)
(defvar doom-real-buffer-modes)

(define-derived-mode gis-status-mode special-mode "GIS")
(define-derived-mode podel-list-mode special-mode "Podel")
(define-derived-mode podel-containers-mode podel-list-mode "Podel containers")
(define-derived-mode markdown-ts-mode text-mode "Markdown")
(define-derived-mode markdown-ts-view-mode markdown-ts-mode "Markdown view"
  (setq buffer-read-only t))

(tcd-load "modules/minh/utils/autoload.el")
(tcd-load "modules/minh/dashboard/config.el")

(defun mbt--state-binding (state map key)
  (lookup-key (evil-get-auxiliary-keymap map state) (kbd key)))

(defun mbt--load-keybindings ()
  "Load the personal keybindings config with `map!' expanding."
  (let ((noninteractive nil))
    (tcd-load "modules/minh/keybindings/config.el")))

(defun mbt--forms (file)
  "The top-level forms of FILE, read as data."
  (with-temp-buffer
    (insert-file-contents file)
    (goto-char (point-min))
    (let (forms)
      (condition-case nil
          (while t (push (read (current-buffer)) forms))
        (end-of-file nil))
      (nreverse forms))))

(defun mbt--use-package-commands (file package)
  "The symbols after `:commands' in the `use-package!' form for PACKAGE in FILE."
  (let* ((form (seq-find (lambda (f) (and (eq (car-safe f) 'use-package!)
                                          (eq (cadr f) package)))
                         (mbt--forms file)))
         (tail (cdr (memq :commands form))))
    (seq-take-while (lambda (x) (and (symbolp x) (not (keywordp x)))) tail)))

;;; personal keybindings with Evil

(ert-deftest minh-bindings/sh-tab-indents-in-normal-state-only ()
  (skip-unless mbt--evil-p)
  (let ((doom-leader-map (make-sparse-keymap)))
    (mbt--load-keybindings)
    (let ((outline (mbt--state-binding 'normal sh-base-mode-map "<tab>")))
      (should (commandp outline))
      (should-not (eq (lookup-key sh-base-mode-map (kbd "<tab>")) outline))
      (should-not (eq (lookup-key sh-base-mode-map (kbd "TAB")) outline))
      (should-not (eq (mbt--state-binding 'insert sh-base-mode-map "<tab>") outline))
      (should-not (eq (mbt--state-binding 'insert sh-base-mode-map "TAB") outline)))))

(ert-deftest minh-bindings/magit-ret-is-not-overridden-in-the-plain-map ()
  (skip-unless mbt--evil-p)
  (let ((doom-leader-map (make-sparse-keymap))
        (magit-mode-map (make-sparse-keymap))
        (after-load-alist after-load-alist))
    (unwind-protect
        (progn
          ;; Stands in for magit having loaded, so the `:after magit' block runs now.
          (provide 'magit)
          (mbt--load-keybindings)
          (should (eq (mbt--state-binding 'normal magit-mode-map "I") #'m/magit-copy-current-branch))
          (dolist (key '("RET" "<RET>" "<return>"))
            (should-not (lookup-key magit-mode-map (kbd key)))))
      (setq features (delq 'magit features)))))

(ert-deftest minh-bindings/startup-q-quits-in-plain-map ()
  (should (eq (lookup-key m-startup-mode-map (kbd "q")) #'quit-window)))

(ert-deftest minh-bindings/startup-q-quits-in-normal-state ()
  (skip-unless mbt--evil-p)
  (should (eq (mbt--state-binding 'normal m-startup-mode-map "q") #'quit-window)))

;;; autoloads for commands bound before their libraries load

(ert-deftest minh-bindings/ffap-other-window-is-autoloaded ()
  (let ((form (seq-find (lambda (f) (and (eq (car-safe f) 'autoload)
                                         (equal (cadr f) '(quote ffap-other-window))))
                        (mbt--forms (mbt--path "modules/editor/evil/config.el")))))
    (should form)
    (unwind-protect
        (progn
          (eval form t)
          (should (commandp 'ffap-other-window)))
      (fmakunbound 'ffap-other-window))))

(ert-deftest minh-bindings/eglot-bound-commands-are-autoloaded ()
  (let ((commands (mbt--use-package-commands (mbt--path "modules/tools/lsp/+eglot.el") 'eglot)))
    (should (memq 'eglot-rename commands))
    (should (memq 'eglot-code-actions commands))))

(ert-deftest minh-bindings/magit-find-git-config-file-is-autoloaded ()
  (should (memq 'magit-find-git-config-file
                (mbt--use-package-commands (mbt--path "modules/tools/magit/config.el") 'magit))))

;;; markdown view toggle

(ert-deftest minh-bindings/markdown-toggle-once-enters-read-only-view ()
  (with-temp-buffer
    (markdown-ts-mode)
    (m/toggle-markdown-view)
    (should (derived-mode-p 'markdown-ts-view-mode))
    (should buffer-read-only)))

(ert-deftest minh-bindings/markdown-toggle-twice-restores-writable-source ()
  (with-temp-buffer
    (markdown-ts-mode)
    (m/toggle-markdown-view)
    (m/toggle-markdown-view)
    (should (eq major-mode 'markdown-ts-mode))
    (should-not buffer-read-only)))

(ert-deftest minh-bindings/markdown-toggle-twice-keeps-read-only-source ()
  (with-temp-buffer
    (markdown-ts-mode)
    (read-only-mode 1)
    (m/toggle-markdown-view)
    (m/toggle-markdown-view)
    (should (eq major-mode 'markdown-ts-mode))
    (should buffer-read-only)))

;;; real buffers for the gis and podel listings

(defun mbt--load-real-buffer-config ()
  "Load the gis and podel config files that register their buffers as real."
  (unless (fboundp 'set-popup-rule!)
    (defun set-popup-rule! (&rest _) nil))
  (tcd-load "modules/minh/gis/config.el")
  (tcd-load "modules/minh/utils/config.el"))

(defmacro mbt--with-buffer (var name mode &rest body)
  "Bind VAR to a buffer named NAME in MODE, and kill it after BODY."
  (declare (indent 3))
  `(let ((,var (generate-new-buffer ,name)))
     (unwind-protect
         (progn (with-current-buffer ,var (,mode)) ,@body)
       (kill-buffer ,var))))

(ert-deftest minh-bindings/gis-status-buffer-is-real ()
  (let ((doom-real-buffer-modes doom-real-buffer-modes))
    (mbt--load-real-buffer-config)
    (mbt--with-buffer buf "*gis: x*" gis-status-mode
      (should (doom-real-buffer-p buf)))))

(ert-deftest minh-bindings/podel-listing-buffers-are-real ()
  (let ((doom-real-buffer-modes doom-real-buffer-modes))
    (mbt--load-real-buffer-config)
    (mbt--with-buffer buf "*podel*" podel-containers-mode
      (should (doom-real-buffer-p buf)))))

(ert-deftest minh-bindings/special-buffer-stays-unreal ()
  (let ((doom-real-buffer-modes doom-real-buffer-modes))
    (mbt--load-real-buffer-config)
    (mbt--with-buffer buf "*x*" special-mode
      (should-not (doom-real-buffer-p buf)))))

;;; minh-bindings-tests.el ends here
