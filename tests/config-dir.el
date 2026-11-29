;;; config-dir.el --- where the user's Doom config lives -*- lexical-binding: t; no-byte-compile: t; -*-

;; Shared by the unit tests that load config modules; the config is not part of this repo.

(defconst tcd-default-config-dir
  "/opt/minh/linux-config/configs/dotfiles/emacs/doom-lite/")

(defun tcd--dir ()
  (file-name-as-directory
   (expand-file-name (or (getenv "DOOM_LITE_CONFIG") tcd-default-config-dir))))

(defun tcd--missing-in-ci-p ()
  "Non-nil on CI without a config: the config is private, so tests needing it skip there."
  (and (getenv "CI") (not (file-exists-p (expand-file-name "init.el" (tcd--dir))))))

(defun tcd-config-dir ()
  "The config dir ($DOOM_LITE_CONFIG or the default) with a trailing slash.
Without an init.el, skip the running test on CI and signal an error elsewhere."
  (let ((dir (tcd--dir)))
    (unless (file-exists-p (expand-file-name "init.el" dir))
      (if (tcd--missing-in-ci-p)
          (ert-skip (format "Doom config not found on CI: %s" dir))
        (error "Doom config not found (set DOOM_LITE_CONFIG): %s" dir)))
    dir))

(defun tcd-load (relative)
  "Load RELATIVE from the config dir; a no-op on CI without a config, so each test skips instead."
  (unless (tcd--missing-in-ci-p)
    (load (expand-file-name relative (tcd-config-dir)) nil t)))

(provide 'config-dir)
;;; config-dir.el ends here
