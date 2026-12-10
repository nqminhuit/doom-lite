;;; env-tests.el --- `doom-env' deny/allow rules and file permissions -*- lexical-binding: t; -*-

(require 'ert)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(defconst envt-root th-root)

(defconst envt-script (expand-file-name "bin/doom-env" envt-root))

(defvar doom-local-dir (file-name-as-directory (make-temp-file "envt-local" t)))
(add-hook 'kill-emacs-hook (lambda () (delete-directory doom-local-dir t)))

(load (expand-file-name "lisp/doom.el" envt-root) nil t)
(th-load-core)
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

(defun envt--generate-with (output-file env options)
  "Write an envvar file to OUTPUT-FILE from ENV, with the `env' bindings OPTIONS."
  (let ((old (get 'process-environment 'initial-value)))
    (unwind-protect
        (progn
          (put 'process-environment 'initial-value env)
          (doom-cli-execute (doom-cli-get '(env))
                            (append options `((reload? . nil) (output-file . ,output-file)))))
      (put 'process-environment 'initial-value old))))

(defun envt--generate (output-file env)
  "Write an envvar file to OUTPUT-FILE from ENV, with `--allow-all' rules."
  (envt--generate-with output-file env '((allow-only . t) (deny-only . nil) (rules . nil))))

(defun envt--defaults (output-file env &optional rules)
  "Write an envvar file from ENV with the default deny list, plus RULES as (OPTION . REGEXP)."
  (envt--generate-with output-file env `((allow-only . nil) (deny-only . nil) (rules . ,rules))))

(defun envt--set-vars (file)
  "The strings FILE sets `process-environment' to, read back without evaluating it."
  (with-temp-buffer
    (insert-file-contents file)
    (goto-char (point-min))
    (let (forms)
      (condition-case nil
          (while t (push (read (current-buffer)) forms))
        (end-of-file nil))
      (cadr (cadr (caddr (seq-find (lambda (form) (eq (cadr form) 'process-environment))
                                   (nreverse forms))))))))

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

(defmacro envt--with-output (var &rest body)
  "Run BODY with VAR bound to a fresh temp envvar file name, deleted afterwards."
  (declare (indent 1))
  `(let ((,var (make-temp-file "envt-env" nil ".el")))
     (unwind-protect (progn ,@body)
       (delete-file ,var))))

(ert-deftest envt-file-sets-the-environment-it-was-given ()
  (envt--with-output out
    (envt--defaults out '("KEEP_ME=yes" "PATH=/usr/bin:/bin"))
    (let ((vars (envt--set-vars out)))
      (should (member "KEEP_ME=yes" vars))
      (should (member "PATH=/usr/bin:/bin" vars)))))

(ert-deftest envt-default-deny-list-drops-shell-display-and-doom-vars ()
  (envt--with-output out
    (envt--defaults out '("KEEP_ME=1" "HOME=/home/u" "DEBUG=1" "SSH_AUTH_SOCK=/tmp/agent"
                          "WAYLAND_DISPLAY=wayland-0" "__NIX_FOO=1" "DOOMDIR=/x"))
    (should (equal (envt--set-vars out) '("KEEP_ME=1")))))

(ert-deftest envt-allow-rule-readmits-a-default-denied-var ()
  (envt--with-output out
    (envt--defaults out '("HOME=/home/u" "KEEP_ME=1") '(("-a" . "^HOME$")))
    (let ((vars (envt--set-vars out)))
      (should (member "HOME=/home/u" vars))
      (should (member "KEEP_ME=1" vars)))))

(ert-deftest envt-deny-rule-drops-an-otherwise-kept-var ()
  (envt--with-output out
    (envt--defaults out '("FOO=1" "BAR=2") '(("-d" . "^FOO$")))
    (should (equal (envt--set-vars out) '("BAR=2")))))

(ert-deftest envt-value-with-quotes-and-newlines-round-trips ()
  (envt--with-output out
    (envt--generate out '("MSG=say \"hi\"\nbye\\now"))
    (should (member "MSG=say \"hi\"\nbye\\now" (envt--set-vars out)))))

;;; env-tests.el ends here
