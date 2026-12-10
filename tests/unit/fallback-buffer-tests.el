;;; fallback-buffer-tests.el --- plain startup/fallback buffer -*- lexical-binding: t; -*-

(require 'ert)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(defconst fbt--root th-root)

(th-load-core)
(load (expand-file-name "lisp/lib/buffers.el" fbt--root) nil t)

(ert-deftest fallback-buffer-name-is-scratch ()
  (should (equal doom-fallback-buffer-name "*scratch*")))

(ert-deftest fallback-buffer-is-live-scratch ()
  (let ((buf (doom-fallback-buffer)))
    (should (buffer-live-p buf))
    (should (equal (buffer-name buf) "*scratch*"))))

;;; fallback-buffer-tests.el ends here
