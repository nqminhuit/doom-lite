;;; env-tests.el --- `doom-env' deny/allow rules and file permissions -*- lexical-binding: t; -*-

(require 'ert)

(defconst envt-root
  (expand-file-name "../../" (file-name-directory (or load-file-name buffer-file-name))))

(defconst envt-script (expand-file-name "bin/doom-env" envt-root))

(defvar doom-local-dir (file-name-as-directory (make-temp-file "envt-local" t)))
(add-hook 'kill-emacs-hook (lambda () (delete-directory doom-local-dir t)))

(load (expand-file-name "lisp/doom.el" envt-root) nil t)
(load (expand-file-name "lisp/doom-lib.el" envt-root) nil t)
(load (expand-file-name "lisp/doom-cli.el" envt-root) nil t)
(cl-letf (((symbol-function 'run!) #'ignore))
  (load envt-script nil t))

(defconst envt-deny
  (with-temp-buffer
    (insert-file-contents envt-script)
    (re-search-forward "^(defcustom doom-env-deny")
    (goto-char (match-beginning 0))
    (eval (nth 2 (read (current-buffer))) t)))

(defconst envt-always-deny
  (with-temp-buffer
    (insert-file-contents envt-script)
    (when (re-search-forward "^(defconst doom-env-always-deny" nil t)
      (goto-char (match-beginning 0))
      (eval (nth 2 (read (current-buffer))) t))))

(defun envt--denied-p (name)
  (cl-some (lambda (re) (string-match-p re name)) envt-deny))

(defun envt--always-denied-p (name)
  (cl-some (lambda (re) (string-match-p re name)) envt-always-deny))

(defun envt--generate (output-file env)
  "Write an envvar file to OUTPUT-FILE from ENV, with `--allow-all' rules."
  (let ((old (get 'process-environment 'initial-value)))
    (unwind-protect
        (progn
          (put 'process-environment 'initial-value env)
          (doom-cli-execute (doom-cli-get '(env))
                            `((allow-only . t) (deny-only . nil) (reload? . nil)
                              (rules . nil) (output-file . ,output-file))))
      (put 'process-environment 'initial-value old))))

(defun envt--read (file)
  (with-temp-buffer
    (insert-file-contents file)
    (buffer-string)))

(ert-deftest envt-denies-claude-session-vars ()
  (dolist (name '("CLAUDECODE" "CLAUDE_CODE_SESSION_TOKEN" "CLAUDE_PID" "CLAUDE_EFFORT"))
    (should (envt--always-denied-p name)))
  (dolist (name '("CLAUDE_HOME_DIR" "MY_CLAUDE"))
    (should-not (envt--always-denied-p name))))

(ert-deftest envt-keeps-user-vars ()
  (dolist (name '("PATH" "CLAUDE_CONFIG_DIR"))
    (should-not (envt--denied-p name))))

(ert-deftest envt-allow-rule-cannot-readmit-claude-vars ()
  (let ((out (make-temp-file "envt-env" nil ".el")))
    (unwind-protect
        (progn
          (envt--generate out '("CLAUDE_CODE_X=1" "FOO=1"))
          (let ((content (envt--read out)))
            (should (string-match-p "\"FOO=1\"" content))
            (should-not (string-match-p "CLAUDE_CODE_X" content))))
      (delete-file out))))

(ert-deftest envt-env-file-is-private ()
  (let ((out (make-temp-file "envt-env" nil ".el")))
    (unwind-protect
        (progn
          (set-file-modes out #o644)
          (envt--generate out '("FOO=1"))
          (should (= (file-modes out) #o600)))
      (delete-file out))))

;;; env-tests.el ends here
