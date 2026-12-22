;;; packages-rollback-tests.el --- `doom rollback' -*- lexical-binding: t; -*-

;; Reuses the package test harness; adds a state dir and a fake doom-emacs-dir checkout.

(load (expand-file-name "../packages-harness.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)

(defvar doom-user-dir)
(defvar doom-state-dir)

(defconst prt-nothing "Nothing to roll back")

(defmacro prt--with-env (&rest body)
  (declare (indent 0))
  `(pbt--with-env
     (let ((doom-state-dir (concat pbt--root "state/"))
           (doom-user-dir (concat pbt--root "user/")))
       (make-directory doom-user-dir t)
       ,@body)))

(defun prt--rollback (&optional answer)
  (cl-letf (((symbol-function 'y-or-n-p) (lambda (&rest _) answer)))
    (doom-packages-rollback)))

(defun prt--bump-two-files ()
  "Bump package a (module file) and b (user file); return (MOD-BEFORE USER-BEFORE A2 B2)."
  (let ((a2 (pbt--commit "a")) (b2 (pbt--commit "b")))
    (pbt--write pbt--module-file (pbt--decl 'a pbt-old " ; 1.2.3"))
    ;; Non-ASCII bytes must survive the round trip.
    (pbt--write pbt--user-file (concat ";; café ü\n" (pbt--decl 'b pbt-old)))
    (let ((before (list (pbt--slurp pbt--module-file) (pbt--slurp pbt--user-file))))
      (should (pbt--bump nil t))
      (append before (list a2 b2)))))

(ert-deftest prt-bump-then-rollback-restores-bytes ()
  (prt--with-env
    (pcase-let ((`(,mod ,user ,a2 ,_b2) (prt--bump-two-files)))
      (should-not (equal (pbt--slurp pbt--module-file) mod))
      (should (file-exists-p (doom-packages--rollback-file)))
      (setq th-output nil)
      (should (prt--rollback t))
      (should (equal (pbt--slurp pbt--module-file) mod))
      (should (equal (pbt--slurp pbt--user-file) user))
      (should-not (file-exists-p (doom-packages--rollback-file)))
      (should (string-match-p (format "%s -> %s" (substring a2 0 7) (substring pbt-old 0 7))
                              (pbt--output)))
      (should (string-match-p "Drops local commit" (pbt--output)))
      (should (equal (pbt--git (concat pbt--root "emacs/") "log" "-1" "--format=%s") "base")))))

(ert-deftest prt-edited-file-refuses ()
  (prt--with-env
    (prt--bump-two-files)
    (with-temp-file pbt--user-file (insert "edited\n"))
    (let ((module (pbt--slurp pbt--module-file)))
      (let ((err (should-error (prt--rollback t) :type 'user-error)))
        (should (string-match-p "uncommitted changes" (cadr err))))
      (should (equal (pbt--slurp pbt--user-file) "edited\n"))
      (should (equal (pbt--slurp pbt--module-file) module))
      (should (file-exists-p (doom-packages--rollback-file))))))

(ert-deftest prt-answering-no-changes-nothing ()
  (prt--with-env
    (prt--bump-two-files)
    (let ((module (pbt--slurp pbt--module-file)))
      (should-not (prt--rollback nil))
      (should (equal (pbt--slurp pbt--module-file) module))
      (should (file-exists-p (doom-packages--rollback-file))))))

(ert-deftest prt-no-record ()
  (prt--with-env
    (should-not (prt--rollback t))
    (should (string-match-p prt-nothing (pbt--output)))))

(ert-deftest prt-new-bump-replaces-record ()
  (prt--with-env
    (prt--bump-two-files)
    (let ((first (doom-packages--rollback-read)))
      (pbt--commit "a")
      (pbt--bump nil t)
      (should-not (equal (plist-get first :commits)
                         (plist-get (doom-packages--rollback-read) :commits))))))

(ert-deftest prt-rollback-pushes-revert-of-pushed-bump ()
  (prt--with-env
    (let ((emacs (concat pbt--root "emacs/")) (cfg (concat pbt--root "cfg/")))
      (prt--bump-two-files)
      (doom-packages-push-bump)
      (should (prt--rollback t))
      (should (equal (pbt--git emacs "log" "-1" "--format=%s") "Revert \"Bump a\""))
      (should (equal (pbt--remote-head emacs) (pbt--head emacs)))
      ;; cfg was never pushed, so its bump is dropped rather than reverted.
      (should (equal (pbt--git cfg "log" "-1" "--format=%s") "base"))
      (should (equal (pbt--remote-head cfg) (pbt--head cfg))))))

(ert-deftest prt-rollback-drops-unpushed-head-bump ()
  (prt--with-env
    (let ((emacs (concat pbt--root "emacs/")))
      (prt--bump-two-files)
      (let ((remote (pbt--remote-head emacs)))
        (should (prt--rollback t))
        (should (equal (pbt--git emacs "log" "-1" "--format=%s") "base"))
        (should-not (string-match-p "Revert" (pbt--git emacs "log" "--format=%s")))
        (should (equal (pbt--remote-head emacs) remote))))))

(ert-deftest prt-rollback-refuses-when-commit-left-history ()
  (prt--with-env
    (prt--bump-two-files)
    (pbt--git (concat pbt--root "emacs/") "reset" "--hard" "--quiet" "HEAD~1")
    (should-error (prt--rollback t) :type 'user-error)
    (should (file-exists-p (doom-packages--rollback-file)))))

(defun prt--conflict-case (repo)
  "Rollback must abort without leaving reverts when REPO has a later conflicting commit."
  (prt--with-env
    (prt--bump-two-files)
    (let* ((dir (concat pbt--root repo "/"))
           (file (concat dir (if (equal repo "emacs") "mod-packages.el" "user-packages.el")))
           (heads (mapcar (lambda (r) (pbt--head (concat pbt--root r "/"))) '("emacs" "cfg"))))
      (pbt--write file (replace-regexp-in-string "\"[0-9a-f]\\{40\\}\"" (format "\"%s\"" (make-string 40 ?3))
                                                 (pbt--slurp file)))
      (pbt--git dir "commit" "--quiet" "-am" "later")
      (setq heads (mapcar (lambda (r) (pbt--head (concat pbt--root r "/"))) '("emacs" "cfg")))
      (should-error (prt--rollback t) :type 'user-error)
      (should (equal heads (mapcar (lambda (r) (pbt--head (concat pbt--root r "/"))) '("emacs" "cfg"))))
      (dolist (r '("emacs" "cfg"))
        (should (equal (pbt--git (concat pbt--root r "/") "status" "--porcelain") ""))
        (should-not (file-exists-p (concat pbt--root r "/.git/REVERT_HEAD"))))
      (should (file-exists-p (doom-packages--rollback-file))))))

(ert-deftest prt-revert-conflict-in-emacs-repo-aborts-cleanly () (prt--conflict-case "emacs"))
(ert-deftest prt-revert-conflict-in-cfg-repo-aborts-cleanly () (prt--conflict-case "cfg"))

(ert-deftest prt-old-byte-level-record-still-rolls-back ()
  (prt--with-env
    (let ((a2 (pbt--commit "a")))
      (pbt--write pbt--module-file (pbt--decl 'a))
      (let* ((before (pbt--slurp pbt--module-file))
             (originals (list (cons pbt--module-file (doom-packages--file-bytes pbt--module-file)))))
        (doom-packages--rewrite-pin 'a pbt-old a2)
        (doom-packages--record-bump (list (list :repo 'a :packages '(a) :old pbt-old :new a2)) originals)
        (should (prt--rollback t))
        (should (equal (pbt--slurp pbt--module-file) before))))))

;;; doom up

(defun prt--up-setup ()
  "Make a remote and a clone as `doom-emacs-dir'; return the clone's dir."
  (let ((remote (concat pbt--root "remote/")) (clone (concat pbt--root "emacs/")))
    (make-directory remote t)
    (pbt--git remote "init" "--quiet" "-b" "main")
    (make-directory (concat remote "mod") t)
    (pbt--write (concat remote "mod/packages.el") (pbt--decl 'a pbt-old))
    (pbt--git remote "add" "-A")
    (pbt--git remote "commit" "--quiet" "-m" "base")
    (pbt--git pbt--root "clone" "--quiet" remote clone)
    (cons remote clone)))

(defun prt--up-pull (remote clone)
  "Add a pin-changing commit to REMOTE, pull it into CLONE; return (FROM . TO)."
  (pbt--write (concat remote "mod/packages.el") (pbt--decl 'a (make-string 40 ?2)))
  (pbt--git remote "commit" "--quiet" "-am" "Bump a for testing")
  (let ((from (doom-packages--checkout-head clone)))
    (pbt--git clone "pull" "--quiet" "--ff-only")
    (let ((to (doom-packages--checkout-head clone)))
      (doom-packages-record-up clone from to)
      (cons from to))))

(ert-deftest prt-up-rollback-resets-head ()
  (prt--with-env
    (pcase-let* ((`(,remote . ,clone) (prt--up-setup))
                 (`(,from . ,_to) (prt--up-pull remote clone)))
      (should (prt--rollback t))
      (should (equal (doom-packages--checkout-head clone) from))
      (should-not (file-exists-p (doom-packages--rollback-file)))
      (should (string-match-p "Bump a for testing" (pbt--output)))
      (should (string-match-p (format "a: %s -> %s" (substring pbt-old 0 7) "2222222") (pbt--output)))
      (should (string-match-p "pulls these commits again" (pbt--output))))))

(ert-deftest prt-up-rollback-refuses-when-head-moved ()
  (prt--with-env
    (pcase-let* ((`(,remote . ,clone) (prt--up-setup))
                 (`(,_from . ,to) (prt--up-pull remote clone)))
      (pbt--write (concat clone "extra.txt") "x")
      (pbt--git clone "add" "-A")
      (pbt--git clone "commit" "--quiet" "-m" "local")
      (should-error (prt--rollback t) :type 'user-error)
      (should-not (equal (doom-packages--checkout-head clone) to))
      (should (file-exists-p (doom-packages--rollback-file))))))

(ert-deftest prt-up-rollback-refuses-with-uncommitted-changes ()
  (prt--with-env
    (pcase-let* ((`(,remote . ,clone) (prt--up-setup))
                 (`(,_from . ,to) (prt--up-pull remote clone)))
      (pbt--write (concat clone "mod/packages.el") "dirty\n")
      (should-error (prt--rollback t) :type 'user-error)
      (should (equal (doom-packages--checkout-head clone) to))
      (should (file-exists-p (doom-packages--rollback-file))))))

(ert-deftest prt-up-with-nothing-pulled-keeps-existing-record ()
  (prt--with-env
    (pcase-let* ((`(,remote . ,clone) (prt--up-setup))
                 (`(,_from . ,_to) (prt--up-pull remote clone)))
      (let ((before (doom-packages--rollback-read))
            (head (doom-packages--checkout-head clone)))
        (doom-packages-record-up clone head head)
        (should (equal (doom-packages--rollback-read) before))))))

(ert-deftest prt-rollback-after-rebase-drops-relocated-commit ()
  (prt--with-env
    (let ((emacs (concat pbt--root "emacs/")))
      (pbt--commit "a")
      (pbt--write pbt--module-file (pbt--decl 'a))
      (let ((before (pbt--slurp pbt--module-file)))
        (should (pbt--bump nil t))
        (pbt--rebase-onto-upstream-move emacs)
        (should (prt--rollback t))
        (should (equal (pbt--git emacs "log" "-1" "--format=%s") "Unrelated"))
        (should (equal (pbt--slurp pbt--module-file) before))))))

(defun prt--commit-unrelated (dir)
  (pbt--write (concat dir "x.txt") "x\n")
  (pbt--git dir "add" "-A")
  (pbt--git dir "commit" "--quiet" "-m" "Unrelated"))

(ert-deftest prt-pushed-p-without-upstream-uses-stored ()
  (prt--with-env
    (let* ((emacs (pbt--bump-a)) (head (pbt--head emacs)))
      (pbt--git emacs "branch" "--unset-upstream")
      (should (doom-packages--pushed-p emacs head t))
      (should-not (doom-packages--pushed-p emacs head nil)))))

(ert-deftest prt-pushed-p-with-upstream ()
  (prt--with-env
    (let* ((emacs (pbt--bump-a)) (head (pbt--head emacs)))
      (should-not (doom-packages--pushed-p emacs head t))
      (pbt--git emacs "push" "--quiet")
      (should (doom-packages--pushed-p emacs head))
      (prt--commit-unrelated emacs)
      (should-not (doom-packages--pushed-p emacs (pbt--head emacs))))))

(ert-deftest prt-hand-pushed-bump-is-reverted-and-pushed ()
  (prt--with-env
    (let ((emacs (pbt--bump-a)))
      (pbt--git emacs "push" "--quiet")
      (should (prt--rollback t))
      (should (string-match-p "(pushed)" (pbt--output)))
      (should (equal (pbt--git emacs "log" "-1" "--format=%s") "Revert \"Bump a\""))
      (should (equal (pbt--remote-head emacs) (pbt--head emacs))))))

(ert-deftest prt-unpushed-bump-under-later-commit-is-reverted-locally ()
  (prt--with-env
    (let ((emacs (pbt--bump-a)))
      (prt--commit-unrelated emacs)
      (let ((remote (pbt--remote-head emacs)))
        (should (prt--rollback t))
        (should (string-match-p "both local and unpushed" (pbt--output)))
        (should (equal (pbt--git emacs "log" "-1" "--format=%s") "Revert \"Bump a\""))
        (should (equal (pbt--remote-head emacs) remote))))))

(ert-deftest prt-drop-reset-failure-errors ()
  (prt--with-env
    (let* ((emacs (pbt--bump-a))
           (orig (symbol-function 'doom-packages--user-git)))
      (cl-letf (((symbol-function 'doom-packages--user-git)
                 (lambda (dir &rest args)
                   (if (member "reset" args) (cons 1 "boom") (apply orig dir args)))))
        (let ((err (should-error (prt--rollback t) :type 'user-error)))
          (should (string-match-p "git reset failed in" (cadr err)))))
      (should (equal (pbt--git emacs "log" "-1" "--format=%s") "Bump a")))))

(ert-deftest prt-revert-undo-failure-is-reported ()
  (prt--with-env
    (prt--bump-two-files)
    (let ((emacs (concat pbt--root "emacs/")) (cfg (concat pbt--root "cfg/")))
      (prt--commit-unrelated emacs)
      (prt--commit-unrelated cfg)
      (let* ((commits (plist-get (doom-packages--rollback-read) :commits))
             (first-dir (plist-get (car commits) :dir))
             (last-dir (plist-get (car (last commits)) :dir))
             (orig (symbol-function 'doom-packages--user-git)))
        (should-not (equal first-dir last-dir))
        (cl-letf (((symbol-function 'doom-packages--user-git)
                   (lambda (dir &rest args)
                     (cond ((and (equal dir last-dir) (member "--no-edit" args)) (cons 1 "boom"))
                           ((member "reset" args) (cons 1 "boom"))
                           (t (apply orig dir args))))))
          (let ((err (should-error (prt--rollback t) :type 'user-error)))
            (should (string-match-p "could not undo" (cadr err)))))
        (should (string-match-p "^Revert" (pbt--git first-dir "log" "-1" "--format=%s")))))))

;;; Record kinds

(ert-deftest prt-record-kind-classifies-records ()
  (should (eq (doom-packages--record-kind '(:type bump :commits (x))) 'bump))
  (should (eq (doom-packages--record-kind '(:type bump :files ((f)))) 'bump-files))
  (should (eq (doom-packages--record-kind '(:type bump-files)) 'bump-files))
  (should (eq (doom-packages--record-kind '(:type up)) 'up)))

(ert-deftest prt-make-record-stamps-type-and-time ()
  (let ((record (doom-packages--make-record 'up :dir "d")))
    (should (eq (plist-get record :type) 'up))
    (should (equal (plist-get record :dir) "d"))
    (should (string-match-p "\\`[0-9]\\{4\\}-[0-9]\\{2\\}-[0-9]\\{2\\}T[0-9:]\\{8\\}[+-][0-9]\\{4\\}\\'"
                            (plist-get record :time)))))

(ert-deftest prt-record-bump-writes-bump-files ()
  (prt--with-env
    (let ((a2 (pbt--commit "a")))
      (pbt--write pbt--module-file (pbt--decl 'a))
      (let ((originals (list (cons pbt--module-file (doom-packages--file-bytes pbt--module-file)))))
        (doom-packages--rewrite-pin 'a pbt-old a2)
        (doom-packages--record-bump (list (list :repo 'a :packages '(a) :old pbt-old :new a2)) originals)
        (let ((record (doom-packages--rollback-read)))
          (should (eq (plist-get record :type) 'bump-files))
          (should (= 1 (length (plist-get record :files)))))))))

(defun prt--files-only-record-case (type)
  "Roll back a files-only record saved as TYPE, while its file still holds the bump's bytes."
  (prt--with-env
    (pbt--write pbt--module-file (pbt--decl 'a pbt-old))
    (let ((before (pbt--slurp pbt--module-file))
          (before-b64 (doom-packages--file-bytes pbt--module-file)))
      (pbt--write pbt--module-file (pbt--decl 'a (make-string 40 ?2)))
      (doom-packages--rollback-save
       (list :type type :time "2026-01-01T00:00:00+0000" :repos nil
             :files (list (list pbt--module-file :before before-b64
                                :after-hash (doom-packages--bytes-hash (doom-packages--file-bytes pbt--module-file))))))
      (should (prt--rollback t))
      (should (equal (pbt--slurp pbt--module-file) before))
      (should-not (file-exists-p (doom-packages--rollback-file)))
      (should (string-match-p "Pins restored" (pbt--output))))))

(ert-deftest prt-legacy-files-only-record-still-rolls-back ()
  (prt--files-only-record-case 'bump))

(ert-deftest prt-bump-files-record-rolls-back ()
  (prt--files-only-record-case 'bump-files))

(ert-deftest prt-unknown-record-kind-errors-first ()
  (prt--with-env
    (doom-packages--rollback-save (list :type 'bogus :time "t"))
    (let ((err (should-error (prt--rollback t) :type 'user-error)))
      (should (string-match-p "Unknown rollback record type bogus" (cadr err))))
    (should (file-exists-p (doom-packages--rollback-file)))))

;;; Checkout dirtiness

(defun prt--repo-with-file ()
  "A git repo under the test root with one committed file, tracked.txt; return its dir."
  (let ((dir (concat pbt--root "repo/")))
    (make-directory dir t)
    (pbt--git dir "init" "--quiet" "-b" "main")
    (pbt--write (concat dir "tracked.txt") "one\n")
    (pbt--git dir "add" "-A")
    (pbt--git dir "commit" "--quiet" "-m" "base")
    dir))

(ert-deftest prt-clean-checkout-is-not-dirty ()
  (prt--with-env
    (let ((dir (prt--repo-with-file)))
      (should-not (doom-packages--file-dirty-p dir "tracked.txt"))
      (doom-packages--check-checkout-clean dir))))

(ert-deftest prt-modified-tracked-file-is-dirty ()
  (prt--with-env
    (let ((dir (prt--repo-with-file)))
      (pbt--write (concat dir "tracked.txt") "two\n")
      (should (doom-packages--file-dirty-p dir "tracked.txt"))
      (let ((err (should-error (doom-packages--check-checkout-clean dir) :type 'user-error)))
        (should (string-match-p "Uncommitted changes in" (cadr err)))))))

(ert-deftest prt-untracked-file-is-not-dirty ()
  (prt--with-env
    (let ((dir (prt--repo-with-file)))
      (pbt--write (concat dir "new.txt") "x\n")
      (should-not (doom-packages--file-dirty-p dir "new.txt"))
      (doom-packages--check-checkout-clean dir))))

;;; doom up: doom-packages-upgrade

(defun prt--upgrade (dir)
  "Run `doom-packages-upgrade' on DIR with the CLI's output formatters stubbed."
  (cl-letf (((symbol-function 'path) #'identity)
            ((symbol-function 'doom-print--format) (lambda (&rest _) "")))
    (doom-packages-upgrade dir)))

(defun prt--bare-setup ()
  "A bare remote with one commit, a clone of it and the seed repo that pushes to it; return (REMOTE CLONE SEED)."
  (let ((remote (concat pbt--root "remote.git/"))
        (seed (concat pbt--root "seed/"))
        (clone (concat pbt--root "clone/")))
    (pbt--git pbt--root "init" "--quiet" "--bare" "-b" "main" remote)
    (make-directory seed t)
    (pbt--git seed "init" "--quiet" "-b" "main")
    (pbt--write (concat seed "base.txt") "base\n")
    (pbt--git seed "add" "-A")
    (pbt--git seed "commit" "--quiet" "-m" "base")
    (pbt--git seed "remote" "add" "origin" remote)
    (pbt--git seed "push" "--quiet" "origin" "main")
    (pbt--git pbt--root "clone" "--quiet" remote clone)
    (list remote clone seed)))

(defun prt--remote-commit (seed file)
  "Commit FILE in SEED and push it to the bare remote."
  (pbt--write (concat seed file) (concat file "\n"))
  (pbt--git seed "add" "-A")
  (pbt--git seed "commit" "--quiet" "-m" (concat "Add " file))
  (pbt--git seed "push" "--quiet" "origin" "main"))

(ert-deftest prt-upgrade-refuses-a-non-git-dir ()
  (prt--with-env
    (let ((dir (concat pbt--root "plain/")))
      (make-directory dir t)
      (let ((err (should-error (prt--upgrade dir) :type 'user-error)))
        (should (string-match-p "is not a git checkout" (cadr err)))))))

(ert-deftest prt-upgrade-refuses-dirty-tracked-file ()
  (prt--with-env
    (pcase-let ((`(,_remote ,clone ,seed) (prt--bare-setup)))
      (prt--remote-commit seed "new.txt")
      (pbt--write (concat clone "base.txt") "edited\n")
      (let* ((head (pbt--head clone))
             (err (should-error (prt--upgrade clone) :type 'user-error)))
        (should (string-match-p "Uncommitted changes in" (cadr err)))
        (should (equal (pbt--head clone) head))
        (should-not (file-exists-p (doom-packages--rollback-file)))))))

(ert-deftest prt-upgrade-with-nothing-new-returns-nil ()
  (prt--with-env
    (pcase-let ((`(,_remote ,clone ,_seed) (prt--bare-setup)))
      (let ((head (pbt--head clone)))
        (should-not (prt--upgrade clone))
        (should (equal (pbt--head clone) head))
        (should-not (file-exists-p (doom-packages--rollback-file)))
        (should (string-match-p "Nothing new; skipping sync" (pbt--output)))))))

(ert-deftest prt-upgrade-pulls-and-records-up ()
  (prt--with-env
    (pcase-let ((`(,_remote ,clone ,seed) (prt--bare-setup)))
      (let ((from (pbt--head clone)))
        (prt--remote-commit seed "new.txt")
        (let ((to (pbt--head seed)))
          (should (prt--upgrade clone))
          (should (equal (pbt--head clone) to))
          (let ((record (doom-packages--rollback-read)))
            (should (eq (doom-packages--record-kind record) 'up))
            (should (equal (plist-get record :from) from))
            (should (equal (plist-get record :to) to))))))))

(ert-deftest prt-upgrade-diverged-clone-fails-to-pull ()
  (prt--with-env
    (pcase-let ((`(,_remote ,clone ,seed) (prt--bare-setup)))
      (prt--remote-commit seed "remote.txt")
      (pbt--write (concat clone "local.txt") "local\n")
      (pbt--git clone "add" "-A")
      (pbt--git clone "commit" "--quiet" "-m" "local")
      (let* ((head (pbt--head clone))
             (err (should-error (prt--upgrade clone) :type 'user-error)))
        (should (string-match-p "git pull failed" (cadr err)))
        (should (equal (pbt--head clone) head))
        (should-not (file-exists-p (doom-packages--rollback-file)))))))

;;; Preflight: edited files, unfinished operations, staged changes, notes

(ert-deftest prt-bump-files-record-refuses-edited-file ()
  (prt--with-env
    (pbt--write pbt--module-file (pbt--decl 'a pbt-old))
    (let ((before-b64 (doom-packages--file-bytes pbt--module-file)))
      (pbt--write pbt--module-file (pbt--decl 'a (make-string 40 ?2)))
      (doom-packages--rollback-save
       (list :type 'bump-files :time "2026-01-01T00:00:00+0000" :repos nil
             :files (list (list pbt--module-file :before before-b64
                                :after-hash (doom-packages--bytes-hash (doom-packages--file-bytes pbt--module-file))))))
      (pbt--write pbt--module-file "edited\n")
      (let ((err (should-error (prt--rollback t) :type 'user-error)))
        (should (string-match-p "changed since the bump" (cadr err))))
      (should (equal (pbt--slurp pbt--module-file) "edited\n"))
      (should (file-exists-p (doom-packages--rollback-file))))))

(defun prt--git-may-fail (dir &rest args)
  "Run git ARGS in DIR and return its exit status; for steps that are meant to conflict."
  (let ((default-directory (file-name-as-directory dir))
        (process-environment (append pbt-git-env process-environment)))
    (with-temp-buffer (apply #'call-process "git" nil t nil args))))

(defun prt--conflict-setup (dir)
  "Commit a base of other.txt in DIR, then two edits to it; return the sha of the first edit."
  (pbt--write (concat dir "other.txt") "base\n")
  (pbt--git dir "add" "-A")
  (pbt--git dir "commit" "--quiet" "-m" "Base other")
  (pbt--write (concat dir "other.txt") "x\n")
  (pbt--git dir "commit" "--quiet" "-am" "Other to x")
  (prog1 (pbt--git dir "rev-parse" "HEAD")
    (pbt--write (concat dir "other.txt") "y\n")
    (pbt--git dir "commit" "--quiet" "-am" "Other to y")))

(defun prt--start-merge (dir base)
  "Start a conflicting merge in DIR of a branch that edits other.txt from BASE."
  (pbt--git dir "checkout" "--quiet" "-b" "side" base)
  (pbt--write (concat dir "other.txt") "z\n")
  (pbt--git dir "commit" "--quiet" "-am" "Other to z")
  (pbt--git dir "checkout" "--quiet" "main")
  (prt--git-may-fail dir "merge" "--no-edit" "side"))

(defun prt--unfinished-case (op ref)
  "Rollback refuses while the conflicting OP is unfinished, leaving its state alone."
  (prt--with-env
    (let* ((emacs (pbt--bump-a))
           (x (prt--conflict-setup emacs)))
      (pcase op
        ("revert" (prt--git-may-fail emacs "revert" "--no-edit" x))
        ("cherry-pick" (prt--git-may-fail emacs "cherry-pick" x))
        ("merge" (prt--start-merge emacs (concat x "^"))))
      (pbt--write (concat emacs "other.txt") "resolved\n")
      (should (file-exists-p (concat emacs ".git/" ref)))
      (let ((head (pbt--head emacs))
            (status (pbt--git emacs "status" "--porcelain")))
        (let ((err (should-error (prt--rollback t) :type 'user-error)))
          (should (string-match-p (format "unfinished %s" op) (cadr err))))
        (should (equal (pbt--slurp (concat emacs "other.txt")) "resolved\n"))
        (should (equal (pbt--git emacs "status" "--porcelain") status))
        (should (equal (pbt--head emacs) head))
        (should (file-exists-p (concat emacs ".git/" ref)))))))

(ert-deftest prt-unfinished-revert-refuses ()
  (prt--unfinished-case "revert" "REVERT_HEAD"))

(ert-deftest prt-unfinished-cherry-pick-refuses ()
  (prt--unfinished-case "cherry-pick" "CHERRY_PICK_HEAD"))

(ert-deftest prt-unfinished-merge-refuses ()
  (prt--unfinished-case "merge" "MERGE_HEAD"))

(ert-deftest prt-staged-file-refuses-revert-of-pushed-bump ()
  (prt--with-env
    (let ((emacs (pbt--bump-a)))
      (pbt--git emacs "push" "--quiet" "-u" "origin" "main")
      (pbt--write (concat emacs "staged.txt") "staged\n")
      (pbt--git emacs "add" "staged.txt")
      (let ((head (pbt--head emacs)))
        (let ((err (should-error (prt--rollback t) :type 'user-error)))
          (should (string-match-p "staged changes" (cadr err))))
        (should (equal (pbt--git emacs "diff" "--cached" "--name-only") "staged.txt"))
        (should (equal (pbt--head emacs) head))))))

(ert-deftest prt-staged-file-survives-drop-of-unpushed-head-bump ()
  (prt--with-env
    (let ((emacs (pbt--bump-a)))
      (pbt--write (concat emacs "staged.txt") "staged\n")
      (pbt--git emacs "add" "staged.txt")
      (should (prt--rollback t))
      (should (equal (pbt--git emacs "log" "-1" "--format=%s") "base"))
      (should (equal (pbt--slurp (concat emacs "staged.txt")) "staged\n")))))

(ert-deftest prt-operation-begun-while-prompt-is-open-is-left-alone ()
  (prt--with-env
    (let ((emacs (pbt--bump-a)))
      (pbt--git emacs "push" "--quiet" "-u" "origin" "main")
      (let* ((x (prt--conflict-setup emacs))
             (head (pbt--head emacs)))
        (cl-letf (((symbol-function 'y-or-n-p)
                   (lambda (&rest _)
                     (prt--git-may-fail emacs "revert" "--no-edit" x)
                     t)))
          (should-error (doom-packages-rollback) :type 'user-error))
        (should (file-exists-p (concat emacs ".git/REVERT_HEAD")))
        (should (equal (pbt--head emacs) head))
        (should (string-match-p "other.txt" (pbt--git emacs "status" "--porcelain")))))))

(defun prt--up-notes-case (untrack)
  "Roll back a doom up pull whose undo would bring back notes.txt, which the clone has untracked.
UNTRACK is called with the remote's dir to change notes.txt in the pulled commit."
  (prt--with-env
    (pcase-let ((`(,remote . ,clone) (prt--up-setup)))
      (pbt--write (concat remote "notes.txt") "tracked\n")
      (pbt--git remote "add" "-A")
      (pbt--git remote "commit" "--quiet" "-m" "Track notes")
      (pbt--git clone "pull" "--quiet" "--ff-only")
      (let ((from (doom-packages--checkout-head clone)))
        (funcall untrack remote)
        (pbt--git remote "add" "-A")
        (pbt--git remote "commit" "--quiet" "-m" "Untrack notes")
        (pbt--git clone "pull" "--quiet" "--ff-only")
        (doom-packages-record-up clone from (doom-packages--checkout-head clone)))
      (pbt--write (concat clone "notes.txt") "mine\n")
      (let ((head (doom-packages--checkout-head clone)))
        (let ((err (should-error (prt--rollback t) :type 'user-error)))
          (should (string-match-p "would overwrite untracked files" (cadr err)))
          (should (string-match-p "notes.txt" (cadr err))))
        (should (equal (pbt--slurp (concat clone "notes.txt")) "mine\n"))
        (should (equal (doom-packages--checkout-head clone) head))))))

(ert-deftest prt-up-rollback-refuses-to-overwrite-ignored-notes ()
  (prt--up-notes-case
   (lambda (remote)
     (pbt--git remote "rm" "--quiet" "notes.txt")
     (pbt--write (concat remote ".gitignore") "notes.txt\n"))))

(ert-deftest prt-up-rollback-refuses-to-overwrite-renamed-notes ()
  (prt--up-notes-case
   (lambda (remote) (pbt--git remote "mv" "notes.txt" "renamed.txt"))))

(ert-deftest prt-up-rollback-keeps-unrelated-untracked-file ()
  (prt--with-env
    (pcase-let* ((`(,remote . ,clone) (prt--up-setup))
                 (`(,_from . ,_to) (prt--up-pull remote clone)))
      (pbt--write (concat clone "scratch.txt") "x\n")
      (should (prt--rollback t))
      (should (equal (pbt--slurp (concat clone "scratch.txt")) "x\n")))))

(ert-deftest prt-commit-action-is-drop-in-linked-worktree ()
  (prt--with-env
    (let* ((emacs (pbt--bump-a))
           (head (pbt--head emacs))
           (wt (concat pbt--root "wt")))
      (pbt--git emacs "worktree" "add" "--quiet" "-b" "wt" wt head)
      (should (eq (doom-packages--commit-action (list :dir wt :sha head :pushed nil)) 'drop)))))
