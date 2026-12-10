;;; cli-commands-tests.el --- removed CLI commands stay removed -*- lexical-binding: t; -*-

(require 'ert)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(defconst clit--root th-root)

(defun clit--read (file)
  (with-temp-buffer
    (insert-file-contents (expand-file-name file clit--root))
    (buffer-string)))

(ert-deftest clit-doom-has-no-stubs-or-obsolete-commands ()
  (let ((text (clit--read "bin/doom")))
    (dolist (s '("defcli-stub!" "defcli-obsolete!" "doom-cli-exec-path" "(defcli! run"))
      (should-not (string-search s text)))))

(ert-deftest clit-doom-env-has-no-obsolete-commands ()
  (should-not (string-search "defcli-obsolete!" (clit--read "bin/doom-env"))))
