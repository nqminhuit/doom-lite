;;; ghostel-tests.el --- the ghostel module downloads into doom-data-dir -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)

(defconst gh-test-root
  (expand-file-name "../../" (file-name-directory (or load-file-name buffer-file-name))))

(defvar doom-data-dir "/fake/data/")
(defvar doom-real-buffer-modes nil)
(defvar ghostel-module-auto-install 'ask)
(defvar ghostel-module-directory nil)
(defvar ghostel-pre-spawn-hook nil)
(defvar solaire-global-mode-hook nil)
(defvar solaire-global-mode nil)

(load (expand-file-name "lisp/doom-lib.el" gh-test-root) nil t)

;; Run only :init and :config, as when ghostel loads; hooks/conditions are not evaluated.
(defmacro use-package! (_name &rest args)
  (let (forms in-body)
    (dolist (a args)
      (cond ((memq a '(:init :config)) (setq in-body t))
            ((keywordp a) (setq in-body nil))
            (in-body (push a forms))))
    `(progn ,@(nreverse forms))))

;; Loaded (not read and eval'd) so the coverage instrumentation sees the file.
(load (expand-file-name "modules/term/ghostel/config.el" gh-test-root) nil t)

(ert-deftest gh-test-module-is-downloaded-outside-the-package-tree ()
  (should (eq ghostel-module-auto-install 'download))
  (should (equal ghostel-module-directory "/fake/data/ghostel/")))

(ert-deftest gh-test-ghostel-buffers-count-as-real-buffers ()
  (should (memq 'ghostel-mode doom-real-buffer-modes)))

(ert-deftest gh-test-direnv-vars-are-stripped-only-when-direnv-is-active ()
  (with-temp-buffer
    (let ((process-environment '("PATH=/bin" "DIRENV_DIR=/x" "HOME=/h")))
      (+ghostel-strip-direnv-initvars-h)
      (should (equal process-environment '("PATH=/bin" "DIRENV_DIR=/x" "HOME=/h"))))
    (let ((process-environment '("PATH=/bin" "DIRENV_DIR=/x" "DIRENV_FILE=/x/.envrc" "HOME=/h")))
      (+ghostel-strip-direnv-initvars-h)
      (should (equal process-environment '("PATH=/bin" "HOME=/h")))
      (should (local-variable-p 'process-environment)))))

(ert-deftest gh-test-solaire-hook-follows-solaire-mode ()
  (defface ghostel-default '((t nil)) "Stand-in for the face ghostel defines.")
  (unwind-protect
      (progn
        (provide 'ghostel-faces)
        (let ((solaire-global-mode t))
          (+ghostel-init-solaire-h)
          (should (eq (face-attribute 'ghostel-default :inherit t) 'solaire-default-face)))
        (let ((solaire-global-mode nil))
          (+ghostel-init-solaire-h)
          (should (eq (face-attribute 'ghostel-default :inherit t) 'default))))
    (setq features (delq 'ghostel-faces features))))

(ert-deftest gh-test-solaire-hook-is-registered ()
  (should (memq '+ghostel-init-solaire-h solaire-global-mode-hook)))

(ert-deftest gh-test-direnv-hook-is-registered ()
  (should (memq '+ghostel-strip-direnv-initvars-h ghostel-pre-spawn-hook)))
