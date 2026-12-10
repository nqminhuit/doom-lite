;;; packages-harness.el --- shared setup for the `doom-packages' suites -*- lexical-binding: t; -*-

;; Loaded by packages-bump-tests.el and packages-rollback-tests.el; defines no tests.
;; Runs against temp `file://' git repos and temp packages.el files; no network.

(load (expand-file-name "test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)

(require 'ert)

(require 'cl-lib)

(defconst pbt-root th-root)

(defvar doom-emacs-dir (file-name-as-directory pbt-root))

(defvar doom-core-dir (expand-file-name "lisp/" pbt-root))

(defvar doom-user-dir (file-name-as-directory (make-temp-file "pbt-user" t)))

(defvar doom-data-dir (file-name-as-directory (make-temp-file "pbt-data" t)))

(defvar doom-local-dir (file-name-as-directory (make-temp-file "pbt-local" t)))

(defvar doom-module-load-path nil)

(defvar doom-state-dir (file-name-as-directory (make-temp-file "pbt-state" t)))

(add-hook 'kill-emacs-hook
          (lambda ()
            (delete-directory doom-user-dir t)
            (delete-directory doom-data-dir t)
            (delete-directory doom-local-dir t)
            (delete-directory doom-state-dir t)))

(defvar pbt-output nil "Lines the CLI output macros printed, newest first.")

;; Stand-ins for the CLI macros: (print! (kind FMT) ARGS...) or (print! FMT ARGS...).
(defmacro print! (msg &rest args)
  `(push (apply #'format ,(if (consp msg) (cadr msg) msg) (list ,@args)) pbt-output))

(defmacro print-group! (&rest body) (macroexp-progn body))

(defmacro format! (msg &rest args) `(format ,msg ,@args))

(th-load-core "lisp/lib/files.el" "lisp/lib/process.el" "lisp/doom-modules.el"
              "lisp/doom-packages.el"
              ;; sh.el first: doom-packages-upgrade expands the `sh!` macro when it is loaded.
              "lisp/cli/sh.el" "lisp/doom-packages-bump.el")

(defconst pbt-git-env
  '("GIT_CONFIG_GLOBAL=/dev/null" "GIT_CONFIG_NOSYSTEM=1"
    "GIT_AUTHOR_NAME=t" "GIT_AUTHOR_EMAIL=t@example.com"
    "GIT_COMMITTER_NAME=t" "GIT_COMMITTER_EMAIL=t@example.com"))

(defconst pbt-old "1111111111111111111111111111111111111111")

(defconst pbt-up-to-date "All pins are current")

(defvar pbt--root nil)

(defvar pbt--module-file nil)

(defvar pbt--user-file nil)

(defun pbt--git (dir &rest args)
  (let ((default-directory (file-name-as-directory dir))
        (process-environment (append pbt-git-env process-environment)))
    (with-temp-buffer
      (unless (zerop (apply #'call-process "git" nil t nil args))
        (error "git %S failed: %s" args (buffer-string)))
      (string-trim (buffer-string)))))

(defun pbt--commit (repo &optional branch)
  "Add a commit to upstream o/REPO (on BRANCH if given) and return its SHA."
  (let ((dir (format "%sup/o/%s.git/" pbt--root repo)))
    (unless (file-directory-p (concat dir ".git"))
      (make-directory dir t)
      (pbt--git dir "init" "--quiet" "-b" "main"))
    (when branch
      (if (equal (ignore-errors (pbt--git dir "branch" "--list" branch)) "")
          (pbt--git dir "checkout" "--quiet" "-b" branch)
        (pbt--git dir "checkout" "--quiet" branch)))
    (with-temp-file (concat dir "f.txt") (insert (format "%s %s" (random) (float-time))))
    (pbt--git dir "add" "-A")
    (pbt--git dir "commit" "--quiet" "-m" "x")
    (prog1 (pbt--git dir "rev-parse" "HEAD")
      (when branch (pbt--git dir "checkout" "--quiet" "main")))))

(defun pbt--read-files ()
  "Stand-in for `doom-package-list': evaluate the temp packages.el files in order."
  (let (alist)
    (dolist (file (doom-packages--package-files))
      (with-temp-buffer
        (insert-file-contents file)
        (goto-char (point-min))
        (condition-case nil
            (while t
              (pcase (read (current-buffer))
                (`(package! ,name . ,plist)
                 (let ((old (cdr (assq name alist))))
                   (cl-loop for (k v) on plist by #'cddr
                            do (when (or (eq k :pin) v) (setq old (plist-put old k (if (eq k :pin) (eval v) v)))))
                   (setf (alist-get name alist) (plist-put old :declared-in file))))))
          (end-of-file nil))))
    (nreverse alist)))

(defun pbt--recipe (name)
  (format "(:host github :repo \"o/%s\")" name))

(defmacro pbt--with-env (&rest body)
  "Run BODY with module and user packages.el files in temp dirs."
  (declare (indent 0))
  `(let* ((pbt--root (file-name-as-directory (make-temp-file "pbt" t)))
          (pbt--module-file (concat pbt--root "emacs/mod-packages.el"))
          (pbt--user-file (concat pbt--root "cfg/user-packages.el"))
          (process-environment (append pbt-git-env process-environment))
          (doom-emacs-dir (concat pbt--root "emacs/"))
          (doom-packages-dir (concat pbt--root "pk/"))
          (doom-packages-host-urls
           (list (cons 'github (format "file://%sup/%%s.git" pbt--root))
                 (cons 'codeberg (format "file://%sup/%%s.git" pbt--root))))
          (doom-packages nil)
          (doom-disabled-packages nil)
          (pbt-output nil))
     (unwind-protect
         (cl-letf (((symbol-function 'doom-packages--package-files)
                    (lambda () (cl-remove-if-not #'file-exists-p (list pbt--module-file pbt--user-file))))
                   ((symbol-function 'doom-package-list) #'pbt--read-files))
           ,@body)
       (delete-directory pbt--root t))))

(defun pbt--write (file text)
  (make-directory (file-name-directory file) t)
  (with-temp-file file (insert text)))

(defun pbt--remote-of (dir) (concat (directory-file-name dir) "-remote.git"))

(defun pbt--prepare (file)
  "Make FILE's dir a git repo with a bare remote and everything committed and pushed.
Does nothing if the dir is already a repo, so later edits stay uncommitted."
  (when (file-exists-p file)
    (let ((dir (file-name-directory file)))
      (unless (file-directory-p (concat dir ".git"))
        (pbt--git dir "init" "--quiet" "-b" "main")
        (pbt--git dir "init" "--quiet" "--bare" (pbt--remote-of dir))
        (pbt--git dir "remote" "add" "origin" (pbt--remote-of dir))
        (pbt--git dir "add" "-A")
        (pbt--git dir "commit" "--quiet" "-m" "base")
        (pbt--git dir "push" "--quiet" "-u" "origin" "main")))))

(defun pbt--head (dir) (pbt--git dir "rev-parse" "HEAD"))

(defun pbt--remote-head (dir) (pbt--git (pbt--remote-of dir) "rev-parse" "main"))

(defun pbt--slurp (file)
  (with-temp-buffer (insert-file-contents file) (buffer-string)))

(defun pbt--decl (name &optional pin comment extra)
  (format "(package! %s\n  :recipe %s%s\n  :pin \"%s\")%s\n"
          name (pbt--recipe name) (or extra "") (or pin pbt-old) (or comment "")))

(defun pbt--output () (string-join (reverse pbt-output) "\n"))

(defun pbt--pin (name) (plist-get (cdr (assq name doom-packages)) :pin))

(defun pbt--bump (&optional names answer)
  (pbt--prepare pbt--module-file)
  (pbt--prepare pbt--user-file)
  (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) answer)))
    (doom-packages-bump names)))

;;; Committing

(defun pbt--two-repos ()
  "Declare a in the emacs repo and c in the cfg repo; return (A2 C2)."
  (let ((a2 (pbt--commit "a")) (c2 (pbt--commit "c")))
    (pbt--write pbt--module-file (pbt--decl 'a))
    (pbt--write pbt--user-file (pbt--decl 'c))
    (list a2 c2)))

(defun pbt--bump-a ()
  "Bump package a in the emacs repo and return the emacs dir."
  (let ((emacs (concat pbt--root "emacs/")))
    (pbt--commit "a")
    (pbt--write pbt--module-file (pbt--decl 'a))
    (should (pbt--bump nil t))
    emacs))

(defun pbt--pushed-flags ()
  (mapcar (lambda (c) (plist-get c :pushed)) (plist-get (doom-packages--rollback-read) :commits)))

(defun pbt--canary-result-file () (concat pbt--root "canary-result"))

(defun pbt--load-shell-command ()
  "Define `doom-bump--shell-command' from bin/doom-bump, a doomscript that can't be loaded."
  (with-temp-buffer
    (insert-file-contents (expand-file-name "bin/doom-bump" pbt-root))
    (goto-char (point-min))
    (unless (search-forward "(defun doom-bump--shell-command" nil t)
      (error "bin/doom-bump has no `doom-bump--shell-command' defun"))
    (goto-char (match-beginning 0))
    (eval (read (current-buffer)) t)))

;;; Rebased bump commits

(defun pbt--rebase-onto-upstream-move (emacs)
  "Push an unrelated commit to EMACS's remote, then `git pull --rebase' EMACS onto it."
  (let ((other (concat pbt--root "other/")))
    (pbt--git pbt--root "clone" "--quiet" "-b" "main" (pbt--remote-of emacs) other)
    (pbt--write (concat other "unrelated.txt") "x\n")
    (pbt--git other "add" "-A")
    (pbt--git other "commit" "--quiet" "-m" "Unrelated")
    (pbt--git other "push" "--quiet" "origin" "main")
    (pbt--git emacs "pull" "--rebase" "--quiet")))

(defun pbt--first-bump-sha ()
  (plist-get (car (plist-get (doom-packages--rollback-read) :commits)) :sha))

(defun pbt--canary-plan-lines ()
  "The per-update lines and the N-of-M line of the current output, with commit SHAs masked."
  (mapcar (lambda (l) (replace-regexp-in-string "\\b[0-9a-f]\\{7,40\\}\\b" "SHA" l))
          (cl-remove-if-not (lambda (l) (string-match-p "-> \\|repos have updates" l))
                            (reverse pbt-output))))

(defun pbt--plan-fixture (bump)
  "Run BUMP in a fresh fixture of three in-tree pins (two behind, one current); return its plan lines."
  (pbt--with-env
    (let ((doom-state-dir (concat pbt--root "state/")))
      (pbt--commit "a")
      (pbt--commit "b")
      (let ((c2 (pbt--commit "c")))
        (pbt--write pbt--module-file (concat (pbt--decl 'a) (pbt--decl 'b) (pbt--decl 'c c2)))
        (pbt--prepare pbt--module-file)
        (funcall bump)
        (pbt--canary-plan-lines)))))

;;; Active install detection

(defvar pbt--home nil "Temp HOME for the `active-install-p' tests.")

(defun pbt--env-with-home (home)
  "`process-environment' with HOME set to HOME and XDG_CONFIG_HOME unset."
  (cons (concat "HOME=" home)
        (cl-remove-if (lambda (e) (string-prefix-p "XDG_CONFIG_HOME=" e))
                      process-environment)))

(defun pbt--xdg-env (dir)
  "`process-environment' with XDG_CONFIG_HOME set to DIR, on top of the current one."
  (cons (concat "XDG_CONFIG_HOME=" dir) process-environment))

(defmacro pbt--with-home (&rest body)
  "Run BODY with `pbt--home' bound to a fresh temp HOME, and HOME bound to it."
  (declare (indent 0))
  `(let* ((pbt--home (file-name-as-directory (make-temp-file "pbt-home" t)))
          (process-environment (pbt--env-with-home pbt--home)))
     (unwind-protect
         (progn
           (should (string-prefix-p pbt--home (expand-file-name "~/")))
           ,@body)
       (delete-directory pbt--home t))))

(provide 'packages-harness)
;;; packages-harness.el ends here
