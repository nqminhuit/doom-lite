;;; packages-bump-tests.el --- `doom-packages-bump' -*- lexical-binding: t; -*-

;; Runs against temp `file://' git repos and temp packages.el files; no network.

(require 'ert)
(require 'cl-lib)

(defconst pbt-root
  (expand-file-name "../.." (file-name-directory (or load-file-name buffer-file-name))))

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

(load (expand-file-name "lisp/doom-lib.el" pbt-root) nil t)
(load (expand-file-name "lisp/lib/files.el" pbt-root) nil t)
(load (expand-file-name "lisp/lib/process.el" pbt-root) nil t)
(load (expand-file-name "lisp/doom-modules.el" pbt-root) nil t)
(load (expand-file-name "lisp/doom-packages.el" pbt-root) nil t)
;; sh.el first: doom-packages-upgrade expands the `sh!` macro when it is loaded.
(load (expand-file-name "lisp/cli/sh.el" pbt-root) nil t)
(load (expand-file-name "lisp/doom-packages-bump.el" pbt-root) nil t)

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


;;; Tests

(ert-deftest pbt-bumps-only-repos-with-new-commits ()
  (pbt--with-env
    (let ((a (pbt--commit "a")) (b (pbt--commit "b")))
      (pbt--write pbt--module-file (concat (pbt--decl 'a pbt-old) (pbt--decl 'b b)))
      (let ((a2 (pbt--commit "a")))
        (pbt--bump nil t)
        (should (equal (pbt--pin 'a) a2))
        (should (equal (pbt--pin 'b) b))
        (should (string-match-p (regexp-quote (substring a2 0 7)) (pbt--output)))
        (should (string-match-p "1 of 2 repos have updates" (pbt--output)))
        (should (string-match-p "github.com/o/a/compare/" (pbt--output)))
        (should (string-match-p "Bumped 1 repos, committed" (pbt--output)))
        (ignore a)))))

(ert-deftest pbt-shared-repo-moves-together ()
  (pbt--with-env
    (let ((new (pbt--commit "shared")))
      (pbt--write pbt--module-file
                  (concat "(package! one\n  :recipe (:host github :repo \"o/shared\")\n  :pin \"" pbt-old "\")\n"
                          "(package! two\n  :recipe (:host github :repo \"o/shared\" :files (\"two.el\"))\n  :pin \"" pbt-old "\")\n"))
      (pbt--bump '(one) t)
      (should (equal (pbt--pin 'one) new))
      (should (equal (pbt--pin 'two) new)))))

(ert-deftest pbt-branch-recipe-follows-branch-head ()
  (pbt--with-env
    (pbt--commit "br")
    (let ((feature (pbt--commit "br" "feat")))
      (pbt--write pbt--module-file
                  (concat "(package! br\n  :recipe (:host github :repo \"o/br\" :branch \"feat\")\n  :pin \"" pbt-old "\")\n"))
      (pbt--bump nil t)
      (should (equal (pbt--pin 'br) feature)))))

(ert-deftest pbt-user-override-is-rewritten-in-user-file ()
  (pbt--with-env
    (let ((new (pbt--commit "a")))
      (pbt--write pbt--module-file (pbt--decl 'a pbt-old))
      (pbt--write pbt--user-file (format "(package! a :pin \"%s\")\n" pbt-old))
      (let ((module-before (pbt--slurp pbt--module-file)))
        (pbt--bump nil t)
        (should (equal (pbt--slurp pbt--module-file) module-before))
        (should (string-match-p new (pbt--slurp pbt--user-file)))
        (should (equal (pbt--pin 'a) new))
        (should (string-match-p "not pushed" (pbt--output)))))))

(ert-deftest pbt-version-comment-handling ()
  (pbt--with-env
    (let ((new (pbt--commit "a")))
      (pbt--commit "b")
      (pbt--write pbt--module-file
                  (concat (pbt--decl 'a pbt-old " ; 4.7.1")
                          (pbt--decl 'b pbt-old " ; keep me")))
      (pbt--bump nil t)
      (let ((text (pbt--slurp pbt--module-file)))
        (should (string-match-p (format ":pin \"%s\")\n" new) text))
        (should-not (string-match-p "4\\.7\\.1" text))
        (should (string-match-p "; keep me" text))))))

(ert-deftest pbt-answering-no-writes-nothing ()
  (pbt--with-env
    (pbt--commit "a")
    (pbt--write pbt--module-file (pbt--decl 'a pbt-old))
    (let ((before (pbt--slurp pbt--module-file)))
      (pbt--bump nil nil)
      (should (string-match-p "1 of 1 repos" (pbt--output)))
      (should (equal (pbt--slurp pbt--module-file) before))
      (should-not (string-match-p "Bumped" (pbt--output))))))

(ert-deftest pbt-unreachable-repo-is-skipped ()
  (pbt--with-env
    (let ((new (pbt--commit "a")))
      (pbt--write pbt--module-file (concat (pbt--decl 'a pbt-old) (pbt--decl 'gone pbt-old)))
      (pbt--bump nil t)
      (should (equal (pbt--pin 'a) new))
      (should (equal (pbt--pin 'gone) pbt-old))
      (should (string-match-p "Could not resolve gone" (pbt--output))))))

(ert-deftest pbt-nothing-to-bump ()
  (pbt--with-env
    (let ((a (pbt--commit "a")))
      (pbt--write pbt--module-file (pbt--decl 'a a))
      ;; nil tells the CLI there is nothing to sync.
      (should-not (pbt--bump nil t))
      (should (string-match-p pbt-up-to-date (pbt--output))))))

(ert-deftest pbt-unknown-package-is-an-error ()
  (pbt--with-env
    (pbt--write pbt--module-file (pbt--decl 'a))
    (should-error (pbt--bump '(nope) t) :type 'user-error)))

(ert-deftest pbt-unrewritable-pin-skips-its-repo-only ()
  (pbt--with-env
    (let ((new (pbt--commit "a")))
      (pbt--commit "shared")
      (pbt--write pbt--module-file
                  (concat (pbt--decl 'a pbt-old)
                          (format "(package! one\n  :recipe (:host github :repo \"o/shared\")\n  :pin \"%s\")\n" pbt-old)))
      (pbt--write pbt--user-file
                  (format "(package! two\n  :recipe (:host github :repo \"o/shared\")\n  :pin (concat \"%s\" \"%s\"))\n"
                          (substring pbt-old 0 20) (substring pbt-old 20)))
      (let ((before (pbt--slurp pbt--module-file))
            (user-before (pbt--slurp pbt--user-file)))
        (pbt--bump nil t)
        (should (equal (pbt--pin 'a) new))
        (should (equal (pbt--pin 'one) pbt-old))
        (should (equal (pbt--pin 'two) pbt-old))
        (should (string-match-p "Could not resolve shared.*not the literal" (pbt--output)))
        (should (equal (pbt--slurp pbt--user-file) user-before))
        (should-not (equal (pbt--slurp pbt--module-file) before))
        (should (string-match-p (format "\"%s\"" pbt-old) (pbt--slurp pbt--module-file)))))))


;;; Committing

(defun pbt--two-repos ()
  "Declare a in the emacs repo and c in the cfg repo; return (A2 C2)."
  (let ((a2 (pbt--commit "a")) (c2 (pbt--commit "c")))
    (pbt--write pbt--module-file (pbt--decl 'a))
    (pbt--write pbt--user-file (pbt--decl 'c))
    (list a2 c2)))

(ert-deftest pbt-commits-only-pin-files-and-pushes-nothing ()
  (pbt--with-env
    (let ((doom-state-dir (concat pbt--root "state/")) (emacs (concat pbt--root "emacs/"))
          (cfg (concat pbt--root "cfg/")))
      (pbt--two-repos)
      (pbt--write (concat emacs "other.txt") "1\n")
      (pbt--prepare pbt--module-file)
      (pbt--prepare pbt--user-file)
      (pbt--write (concat emacs "other.txt") "2\n")
      (let ((cfg-remote (pbt--remote-head cfg)))
        (should (pbt--bump nil t))
        (should (equal (pbt--git emacs "status" "--short") "M other.txt"))
        (should (equal (pbt--git emacs "log" "-1" "--format=%s") "Bump a"))
        (should (string-match-p "\\`- a: 1111111 -> [0-9a-f]\\{7\\}\\'" (pbt--git emacs "log" "-1" "--format=%b")))
        (should-not (equal (pbt--remote-head emacs) (pbt--head emacs)))
        (should (equal (pbt--git cfg "log" "-1" "--format=%s") "Bump c"))
        (should (equal (pbt--remote-head cfg) cfg-remote))
        (should-not (equal (pbt--head cfg) cfg-remote))
        (should (string-match-p "not pushed yet" (pbt--output)))
        (should-not (string-match-p "push failed" (pbt--output)))
        (let ((commits (plist-get (doom-packages--rollback-read) :commits)))
          (should (= 2 (length commits)))
          (dolist (c commits)
            (should-not (plist-get c :pushed)))
          (should-not (plist-get (doom-packages--rollback-read) :files)))))))

(ert-deftest pbt-describe-commits-has-no-push-status ()
  (should (equal (doom-packages--describe-commits
                  (list (list :dir "/tmp/x/" :sha "abc1234def0" :pushed nil)
                        (list :dir doom-emacs-dir :sha "1234567abc0" :pushed t)))
                 (format "abc1234 in /tmp/x/, 1234567 in %s" (abbreviate-file-name doom-emacs-dir)))))

(ert-deftest pbt-multi-package-subject ()
  (pbt--with-env
    (let ((doom-state-dir (concat pbt--root "state/")))
      (pbt--commit "a") (pbt--commit "b")
      (pbt--write pbt--module-file (concat (pbt--decl 'a) (pbt--decl 'b)))
      (pbt--bump nil t)
      (should (equal (pbt--git (concat pbt--root "emacs/") "log" "-1" "--format=%s") "Bump 2 packages"))
      (should (= 2 (length (split-string (pbt--git (concat pbt--root "emacs/") "log" "-1" "--format=%b") "\n" t)))))))

(ert-deftest pbt-dirty-pin-file-refuses ()
  (pbt--with-env
    (let ((doom-state-dir (concat pbt--root "state/")))
      (pbt--two-repos)
      (pbt--prepare pbt--module-file)
      (pbt--prepare pbt--user-file)
      (pbt--write pbt--user-file (concat (pbt--slurp pbt--user-file) ";; wip\n"))
      (let ((module (pbt--slurp pbt--module-file)) (user (pbt--slurp pbt--user-file)))
        (should-error (pbt--bump nil t) :type 'user-error)
        (should (equal (pbt--slurp pbt--module-file) module))
        (should (equal (pbt--slurp pbt--user-file) user))
        (should-not (file-exists-p (doom-packages--rollback-file)))))))

(defun pbt--bump-a ()
  "Bump package a in the emacs repo and return the emacs dir."
  (let ((emacs (concat pbt--root "emacs/")))
    (pbt--commit "a")
    (pbt--write pbt--module-file (pbt--decl 'a))
    (should (pbt--bump nil t))
    emacs))

(defun pbt--pushed-flags ()
  (mapcar (lambda (c) (plist-get c :pushed)) (plist-get (doom-packages--rollback-read) :commits)))

(ert-deftest pbt-push-bump-pushes-and-marks-pushed ()
  (pbt--with-env
    (let* ((doom-state-dir (concat pbt--root "state/")) (emacs (pbt--bump-a)))
      (should-not (equal (pbt--remote-head emacs) (pbt--head emacs)))
      (should (doom-packages-push-bump))
      (should (equal (pbt--remote-head emacs) (pbt--head emacs)))
      (should (equal (pbt--pushed-flags) '(t)))
      (should (string-match-p "Pushed" (pbt--output))))))

(ert-deftest pbt-push-bump-skips-other-checkouts ()
  (pbt--with-env
    (let ((doom-state-dir (concat pbt--root "state/")) (cfg (concat pbt--root "cfg/")))
      (pbt--commit "c")
      (pbt--write pbt--user-file (pbt--decl 'c))
      (should (pbt--bump nil t))
      (let ((remote (pbt--remote-head cfg)))
        (should-not (doom-packages-push-bump))
        (should (equal (pbt--remote-head cfg) remote))))))

(ert-deftest pbt-push-bump-nothing-pending ()
  (pbt--with-env
    (let ((doom-state-dir (concat pbt--root "state/")))
      (should-not (doom-packages-push-bump))
      (should (string-match-p "No unpushed" (pbt--output)))
      (pbt--bump-a)
      (should (doom-packages-push-bump))
      (should-not (doom-packages-push-bump))
      (doom-packages-record-up (concat pbt--root "emacs/") "a" "b")
      (should-not (doom-packages-push-bump)))))

(ert-deftest pbt-push-bump-failure-warns-and-keeps-unpushed ()
  (pbt--with-env
    (let* ((doom-state-dir (concat pbt--root "state/")) (emacs (pbt--bump-a)))
      (pbt--git emacs "remote" "set-url" "origin" (concat pbt--root "missing.git"))
      (should-error (doom-packages-push-bump) :type 'user-error)
      (should (equal (pbt--git emacs "log" "-1" "--format=%s") "Bump a"))
      (should (string-match-p "git push failed" (pbt--output)))
      (should (string-match-p "run git push" (pbt--output)))
      (should (equal (pbt--pushed-flags) '(nil))))))

(ert-deftest pbt-canary-rewrites-only-in-tree-pins-without-committing ()
  (pbt--with-env
    (let ((doom-state-dir (concat pbt--root "state/")) (emacs (concat pbt--root "emacs/"))
          (cfg (concat pbt--root "cfg/")) (prompted nil))
      (pcase-let ((`(,a2 ,_c2) (pbt--two-repos)))
        (pbt--prepare pbt--module-file)
        (pbt--prepare pbt--user-file)
        (let ((emacs-head (pbt--head emacs)) (cfg-head (pbt--head cfg))
              (user-before (pbt--slurp pbt--user-file)))
          (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) (setq prompted t))))
            (should (doom-packages-bump-canary)))
          (should-not prompted)
          (should (equal (pbt--pin 'a) a2))
          (should (equal (pbt--pin 'c) pbt-old))
          (should (equal (pbt--slurp pbt--user-file) user-before))
          (should (string-match-p "skipped (pinned outside doom-lite): c" (pbt--output)))
          (should (string-match-p "1 of 2 repos have updates" (pbt--output)))
          (should (string-match-p "github.com/o/a/compare/" (pbt--output)))
          (should (equal (pbt--head emacs) emacs-head))
          (should (equal (pbt--head cfg) cfg-head))
          (should (string-match-p (regexp-quote a2) (pbt--git emacs "diff")))
          (should-not (doom-packages--rollback-read))
          (should-not (file-exists-p (doom-packages--rollback-file))))))))

(ert-deftest pbt-canary-with-only-outside-pins-is-current ()
  (pbt--with-env
    (pbt--commit "c")
    (pbt--write pbt--user-file (pbt--decl 'c))
    (pbt--prepare pbt--user-file)
    (should-not (doom-packages-bump-canary))
    (should (string-match-p "skipped (pinned outside doom-lite): c" (pbt--output)))
    (should (string-match-p pbt-up-to-date (pbt--output)))))

(defun pbt--canary-result-file () (concat pbt--root "canary-result"))

(ert-deftest pbt-canary-writes-result-when-pins-moved ()
  (pbt--with-env
    (let ((doom-state-dir (concat pbt--root "state/"))
          (process-environment (cons (concat "DOOM_CANARY_RESULT=" (pbt--canary-result-file)) process-environment)))
      (pcase-let ((`(,a2 ,_c2) (pbt--two-repos)))
        (pbt--prepare pbt--module-file)
        (pbt--prepare pbt--user-file)
        (should (doom-packages-bump-canary))
        (should (string-match-p (format "\\`updated=1\ntotal=2\npin=[^ \n]+ %s %s\n\\'" pbt-old a2)
                                (pbt--slurp (pbt--canary-result-file))))))))

(ert-deftest pbt-canary-writes-result-when-nothing-moved ()
  (pbt--with-env
    (let ((doom-state-dir (concat pbt--root "state/"))
          (process-environment (cons (concat "DOOM_CANARY_RESULT=" (pbt--canary-result-file)) process-environment)))
      (let ((a2 (pbt--commit "a")) (c2 (pbt--commit "c")))
        (pbt--write pbt--module-file (pbt--decl 'a a2))
        (pbt--write pbt--user-file (pbt--decl 'c c2))
        (pbt--prepare pbt--module-file)
        (pbt--prepare pbt--user-file)
        (should-not (doom-packages-bump-canary))
        (should (equal (pbt--slurp (pbt--canary-result-file)) "updated=0\ntotal=2\n"))))))

(ert-deftest pbt-canary-no-result-on-unresolved-repo ()
  (pbt--with-env
    (let ((doom-state-dir (concat pbt--root "state/"))
          (process-environment (cons (concat "DOOM_CANARY_RESULT=" (pbt--canary-result-file)) process-environment)))
      (pbt--commit "a")
      (pbt--write pbt--module-file (concat (pbt--decl 'a pbt-old) (pbt--decl 'gone pbt-old)))
      (pbt--prepare pbt--module-file)
      (should-error (doom-packages-bump-canary) :type 'user-error)
      (should-not (file-exists-p (pbt--canary-result-file))))))

(ert-deftest pbt-canary-no-result-without-env ()
  (pbt--with-env
    (let ((doom-state-dir (concat pbt--root "state/"))
          (process-environment (cl-remove-if (lambda (e) (string-prefix-p "DOOM_CANARY_RESULT=" e))
                                             process-environment)))
      (pbt--two-repos)
      (pbt--prepare pbt--module-file)
      (pbt--prepare pbt--user-file)
      (should (doom-packages-bump-canary))
      (should-not (cl-remove-if-not (lambda (f) (string-match-p "result" (file-name-nondirectory f)))
                                    (directory-files-recursively pbt--root ""))))))

(ert-deftest pbt-non-canary-bump-writes-no-result ()
  (pbt--with-env
    (let ((doom-state-dir (concat pbt--root "state/"))
          (process-environment (cons (concat "DOOM_CANARY_RESULT=" (pbt--canary-result-file)) process-environment)))
      (pbt--two-repos)
      (should (pbt--bump nil t))
      (should-not (file-exists-p (pbt--canary-result-file))))))

(ert-deftest pbt-canary-result-readable-by-shell-reader ()
  (pbt--with-env
    (let ((file (pbt--canary-result-file))
          (updates (list (list :repo "REPO1" :old "OLD1" :new "NEW1")
                         (list :repo "REPO2" :old "OLD2" :new "NEW2")))
          (default-directory (file-name-as-directory pbt-root)))
      (doom-packages--write-canary-result file updates 5)
      (with-temp-buffer
        (should (zerop (call-process "bash" nil t nil "-c"
                                     "source tests/canary-result.sh; canary_result_get \"$1\" updated; canary_result_get \"$1\" total; canary_result_pins \"$1\""
                                     "_" file)))
        (should (equal (buffer-string) "2\n5\nREPO1 OLD1 NEW1\nREPO2 OLD2 NEW2\n"))))))

(defun pbt--load-shell-command ()
  "Define `doom-bump--shell-command' from bin/doom-bump, a doomscript that can't be loaded."
  (with-temp-buffer
    (insert-file-contents (expand-file-name "bin/doom-bump" pbt-root))
    (goto-char (point-min))
    (unless (search-forward "(defun doom-bump--shell-command" nil t)
      (error "bin/doom-bump has no `doom-bump--shell-command' defun"))
    (goto-char (match-beginning 0))
    (eval (read (current-buffer)) t)))

(ert-deftest pbt-shell-command-orders-sync-smoke-push ()
  (pbt--load-shell-command)
  (let ((doom-emacs-dir "/opt/my dir/emacs/") (doom-user-dir "/home/u/my cfg/"))
    (let ((cmd (doom-bump--shell-command)))
      (should (string-match-p "\\`doom sync && DOOM_LITE_CONFIG=/home/u/my\\\\ cfg /opt/my\\\\ dir/emacs/tests/smoke.sh && doom bump --push-pending || " cmd))
      (should (string-match-p "NOT.+pushed" cmd)))
    (let ((cmd (doom-bump--shell-command t)))
      (should-not (string-match-p "smoke\\.sh" cmd))
      (should (string-match-p "\\`doom sync && doom bump --push-pending ||" cmd)))))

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

(ert-deftest pbt-push-bump-after-rebase-pushes-and-updates-sha ()
  (pbt--with-env
    (let* ((doom-state-dir (concat pbt--root "state/")) (emacs (pbt--bump-a))
           (old (pbt--first-bump-sha)))
      (pbt--rebase-onto-upstream-move emacs)
      (should (doom-packages-push-bump))
      (let ((new (pbt--head emacs)))
        (should-not (equal new old))
        (should (equal (pbt--remote-head emacs) new))
        (should (equal (pbt--first-bump-sha) new))
        (should (equal (pbt--pushed-flags) '(t)))
        (should (string-match-p (format "Bump commit %s was rebased as %s"
                                        (substring old 0 7) (substring new 0 7))
                                (pbt--output)))
        (should (string-match-p (format "Pushed %s" (substring new 0 7)) (pbt--output)))
        (should-not (string-match-p (format "Pushed %s" (substring old 0 7)) (pbt--output)))))))

(ert-deftest pbt-push-bump-refuses-dropped-commit ()
  (pbt--with-env
    (let* ((doom-state-dir (concat pbt--root "state/")) (emacs (pbt--bump-a)))
      (pbt--git emacs "reset" "--hard" "--quiet" "HEAD~1")
      (let ((remote (pbt--remote-head emacs)))
        (should-error (doom-packages-push-bump) :type 'user-error)
        (should (equal (pbt--remote-head emacs) remote))
        (should (string-match-p "no longer in" (pbt--output)))
        (should (equal (pbt--pushed-flags) '(nil)))))))

(ert-deftest pbt-relocate-picks-newest-identical-patch ()
  (pbt--with-env
    (let ((emacs (concat pbt--root "emacs/")))
      (pbt--write pbt--module-file (pbt--decl 'a))
      (pbt--prepare pbt--module-file)
      (cl-flet ((set-x (value msg)
                  (pbt--write (concat emacs "x.txt") (concat value "\n"))
                  (pbt--git emacs "add" "-A")
                  (pbt--git emacs "commit" "--quiet" "-m" msg)
                  (pbt--head emacs)))
        (set-x "v0" "x0")
        (let* ((old (set-x "v1" "change"))
               (_ (pbt--git emacs "reset" "--hard" "--quiet" "HEAD~1"))
               (_ (set-x "v1" "change again"))
               (_ (set-x "v0" "revert change"))
               (newest (set-x "v1" "change once more"))
               (record (list :type 'bump
                             :commits (list (list :dir emacs :sha old :pushed nil :files nil)))))
          (should (doom-packages--relocate-bump-commits record))
          (should (equal (plist-get (car (plist-get record :commits)) :sha) newest)))))))

(ert-deftest pbt-relocate-is-noop-when-nothing-rebased ()
  (pbt--with-env
    (let* ((doom-state-dir (concat pbt--root "state/")) (emacs (pbt--bump-a))
           (record (doom-packages--rollback-read))
           (old (pbt--first-bump-sha)))
      (should-not (doom-packages--relocate-bump-commits record))
      (should (equal (pbt--first-bump-sha) old))
      (should (equal old (pbt--head emacs)))
      (should-not (string-match-p "rebased" (pbt--output))))))

(ert-deftest pbt-relocate-skips-commit-whose-dir-is-gone ()
  (pbt--with-env
    (let ((record (list :type 'bump
                        :commits (list (list :dir (concat pbt--root "gone/") :sha pbt-old
                                             :pushed nil :files nil)))))
      (should-not (doom-packages--relocate-bump-commits record))
      (should (equal (plist-get (car (plist-get record :commits)) :sha) pbt-old))
      (should (equal (pbt--output) "")))))


;;; Canary, prompts and output

(ert-deftest pbt-canary-fails-when-repo-unresolvable ()
  (pbt--with-env
    (let ((doom-state-dir (concat pbt--root "state/")))
      (pbt--commit "a")
      (pbt--write pbt--module-file (concat (pbt--decl 'a pbt-old) (pbt--decl 'gone pbt-old)))
      (pbt--prepare pbt--module-file)
      (let* ((before (pbt--slurp pbt--module-file))
             (err (should-error (doom-packages-bump-canary) :type 'user-error)))
        (should (string-match-p "Could not resolve 1 repo" (cadr err)))
        (should (equal (pbt--slurp pbt--module-file) before))))))

(ert-deftest pbt-canary-prints-undo-hint ()
  (pbt--with-env
    (let ((doom-state-dir (concat pbt--root "state/")))
      (pbt--commit "a")
      (pbt--write pbt--module-file (pbt--decl 'a))
      (pbt--prepare pbt--module-file)
      (should (doom-packages-bump-canary))
      (should (string-match-p "Undo with: git checkout" (pbt--output))))))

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

(ert-deftest pbt-bump-has-no-canary-argument ()
  (should (equal (func-arity #'doom-packages-bump) '(0 . 2))))

(ert-deftest pbt-lisp-does-not-reference-tests-dir ()
  (let (offenders)
    (dolist (file (directory-files-recursively (expand-file-name "lisp/" pbt-root) ""))
      (when (file-regular-p file)
        (with-temp-buffer
          (insert-file-contents file)
          (when (string-search "tests/" (buffer-string))
            (push (file-relative-name file pbt-root) offenders)))))
    (when offenders
      (ert-fail (format "lisp/ files mention \"tests/\": %s" (string-join offenders ", "))))))

(ert-deftest pbt-canary-never-prompts ()
  (pbt--with-env
    (let ((doom-state-dir (concat pbt--root "state/")))
      (pbt--two-repos)
      (pbt--prepare pbt--module-file)
      (pbt--prepare pbt--user-file)
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) (error "Canary prompted")))
                ((symbol-function 'yes-or-no-p) (lambda (&rest _) (error "Canary prompted"))))
        (should (doom-packages-bump-canary)))
      (should (string-match-p "Canary: rewrote" (pbt--output))))))

(ert-deftest pbt-canary-records-no-rollback ()
  (pbt--with-env
    (let ((doom-state-dir (concat pbt--root "state/")))
      (doom-packages--rollback-save (list :type 'bump :time "earlier" :repos nil :commits nil))
      (let ((before (pbt--slurp (doom-packages--rollback-file))))
        (pbt--two-repos)
        (pbt--prepare pbt--module-file)
        (pbt--prepare pbt--user-file)
        (should (doom-packages-bump-canary))
        (should (equal (pbt--slurp (doom-packages--rollback-file)) before))))))

(ert-deftest pbt-regular-and-canary-print-same-plan ()
  (let ((regular (pbt--plan-fixture (lambda () (doom-packages-bump nil t))))
        (canary (pbt--plan-fixture (lambda () (doom-packages-bump-canary)))))
    (should (member "2 of 3 repos have updates" regular))
    (should (equal regular canary))))

(ert-deftest pbt-bump-prompt-mentions-push ()
  (pbt--with-env
    (let ((doom-state-dir (concat pbt--root "state/")) prompt)
      (pbt--commit "a")
      (pbt--write pbt--module-file (pbt--decl 'a))
      (pbt--prepare pbt--module-file)
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (p &rest _) (setq prompt p) nil)))
        (doom-packages-bump nil))
      (should prompt)
      (should (string-match-p "push" prompt)))))

(ert-deftest pbt-restart-hint-only-after-push ()
  (pbt--with-env
    (let ((doom-state-dir (concat pbt--root "state/")))
      (pbt--bump-a)
      (should-not (string-match-p "Restart Emacs" (pbt--output)))
      (should (doom-packages-push-bump))
      (should (string-match-p "Restart Emacs" (pbt--output))))))

(ert-deftest pbt-ls-remote-has-low-speed-limit ()
  (pbt--with-env
    (let ((doom-state-dir (concat pbt--root "state/"))
          (orig (symbol-function 'make-process))
          commands)
      (pbt--commit "a")
      (pbt--write pbt--module-file (pbt--decl 'a))
      (cl-letf (((symbol-function 'make-process)
                 (lambda (&rest args) (push (plist-get args :command) commands) (apply orig args))))
        (pbt--bump nil nil))
      (let ((cmd (cl-find-if (lambda (c) (member "ls-remote" c)) commands)))
        (should cmd)
        (should (member "http.lowSpeedTime=30" cmd))
        (should (< (cl-position "http.lowSpeedTime=30" cmd :test #'equal)
                   (cl-position "ls-remote" cmd :test #'equal)))))))

(ert-deftest pbt-user-error-message-with-percent-is-kept ()
  (let ((file (make-temp-file "pbt-pct")))
    (unwind-protect
        (progn
          (with-temp-file file (insert ";; -*- lexical-binding: t; -*-\n(signal 'user-error (list \"Pin is 100%\"))\n"))
          (let ((err (should-error (doom-packages--read file) :type 'user-error)))
            (should (equal (cadr err) "Pin is 100%"))))
      (delete-file file))))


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

(ert-deftest active-install-p/xdg-dir-matches ()
  (pbt--with-home
    (let* ((cfg (concat pbt--home "cfg/"))
           (active (concat cfg "emacs/"))
           (process-environment (pbt--xdg-env cfg))
           (doom-emacs-dir active))
      (make-directory active t)
      (should (doom-packages-active-install-p)))))

(ert-deftest active-install-p/symlinked-xdg-dir-matches ()
  (pbt--with-home
    (let* ((cfg (concat pbt--home "cfg/"))
           (checkout (concat pbt--home "checkout/"))
           (process-environment (pbt--xdg-env cfg))
           (doom-emacs-dir checkout))
      (make-directory cfg t)
      (make-directory checkout t)
      (make-symbolic-link (directory-file-name checkout) (concat cfg "emacs"))
      (should (doom-packages-active-install-p)))))

(ert-deftest active-install-p/other-checkout-is-not-active ()
  (pbt--with-home
    (let* ((cfg (concat pbt--home "cfg/"))
           (checkout (concat pbt--home "checkout/"))
           (scratch (concat pbt--home "scratch/"))
           (process-environment (pbt--xdg-env cfg))
           (doom-emacs-dir scratch))
      (make-directory cfg t)
      (make-directory checkout t)
      (make-directory scratch t)
      (make-symbolic-link (directory-file-name checkout) (concat cfg "emacs"))
      (should-not (doom-packages-active-install-p)))))

(ert-deftest active-install-p/legacy-emacs-d-wins ()
  (pbt--with-home
    (let* ((cfg (concat pbt--home "cfg/"))
           (xdg (concat cfg "emacs/"))
           (legacy (concat pbt--home ".emacs.d/"))
           (process-environment (pbt--xdg-env cfg)))
      (make-directory xdg t)
      (make-directory legacy t)
      (let ((doom-emacs-dir xdg))
        (should-not (doom-packages-active-install-p)))
      (let ((doom-emacs-dir legacy))
        (should (doom-packages-active-install-p))))))

(ert-deftest active-install-p/missing-active-dir ()
  (pbt--with-home
    (let* ((cfg (concat pbt--home "cfg/"))
           (process-environment (pbt--xdg-env cfg))
           (doom-emacs-dir (concat cfg "emacs/")))
      (should-not (doom-packages-active-install-p)))))

(ert-deftest active-install-p/xdg-unset-defaults-to-dot-config ()
  (pbt--with-home
    (let ((active (concat pbt--home ".config/emacs/"))
          (doom-emacs-dir (concat pbt--home ".config/emacs/")))
      (make-directory active t)
      (should (doom-packages-active-install-p)))))

;;; packages-bump-tests.el ends here
