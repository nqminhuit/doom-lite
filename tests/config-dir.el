;;; config-dir.el --- where the Doom config lives -*- lexical-binding: t; no-byte-compile: t; -*-

;; Shared by the unit tests that load config modules; the config is config/ in this repo.

(defconst tcd-default-config-dir
  (expand-file-name "../config/" (file-name-directory (or load-file-name buffer-file-name))))

(defun tcd-config-dir ()
  "The config dir ($DOOM_LITE_CONFIG or config/ in this repo) with a trailing slash.
Signals an error without an init.el: the config is always expected to be present."
  (let ((dir (file-name-as-directory
              (expand-file-name (or (getenv "DOOM_LITE_CONFIG") tcd-default-config-dir)))))
    (unless (file-exists-p (expand-file-name "init.el" dir))
      (error "Doom config not found (check DOOM_LITE_CONFIG): %s" dir))
    dir))

(defun tcd-load (relative)
  "Load RELATIVE from the config dir."
  (load (expand-file-name relative (tcd-config-dir)) nil t))

(provide 'config-dir)
;;; config-dir.el ends here
