;;; coverage.el --- line coverage for the unit tests via undercover  -*- lexical-binding: t -*-
;; Loaded with -l before a test file when COVERAGE=1 (see tests/run.sh).

(require 'cl-lib)

(defconst coverage--root
  (file-name-directory (directory-file-name (file-name-directory (expand-file-name load-file-name)))))
(defconst coverage--report (expand-file-name ".coverage/resultset.json" coverage--root))

;; UNDERCOVER_DEPS holds one clone each of undercover, dash and shut-up.
(let ((deps (or (getenv "UNDERCOVER_DEPS") (user-error "Set UNDERCOVER_DEPS"))))
  (dolist (d (directory-files deps t "\\`[^.]"))
    (when (file-directory-p d) (add-to-list 'load-path d))))
(require 'undercover)

(defconst coverage--files
  (cl-loop for dir in '("lisp" "modules" "config")
           append (directory-files-recursively
                   (expand-file-name dir coverage--root) "\\.el\\'")
           into all
           finally return
           (cl-remove-if (lambda (f) (string= (file-name-nondirectory f) "packages.el")) all)))

;; Reports are written on kill and merged, so each per-file Emacs adds to one JSON.
(setenv "UNDERCOVER_FORCE" "1")
(setq undercover-force-coverage t)
(make-directory (file-name-directory coverage--report) t)
(eval `(undercover (:files ,@coverage--files)
                   (:report-format 'simplecov)
                   (:report-file ,coverage--report)
                   (:merge-report t)
                   (:send-report nil)))
