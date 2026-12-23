;;; packages-bump-tests.el --- `doom-packages-bump' -*- lexical-binding: t; -*-

;; Runs against temp `file://' git repos and temp packages.el files; no network.

(load (expand-file-name "../packages-harness.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)

(defvar doom-state-dir)
(defvar doom-user-dir)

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

(ert-deftest pbt-shell-command-orders-sync-smoke-push ()
  (pbt--load-shell-command)
  (let ((doom-emacs-dir "/opt/my dir/emacs/") (doom-user-dir "/home/u/my cfg/"))
    (let ((cmd (doom-bump--shell-command)))
      (should (string-match-p "\\`doom sync && DOOM_LITE_CONFIG=/home/u/my\\\\ cfg /opt/my\\\\ dir/emacs/tests/smoke.sh && doom bump --push-pending || " cmd))
      (should (string-match-p "NOT.+pushed" cmd)))
    (let ((cmd (doom-bump--shell-command t)))
      (should-not (string-match-p "smoke\\.sh" cmd))
      (should (string-match-p "\\`doom sync && doom bump --push-pending ||" cmd)))))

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
                 (lambda (&rest args)
                   (when (member "ls-remote" (plist-get args :command))
                     (push process-environment commands))
                   (apply orig args))))
        (pbt--bump nil nil))
      (should commands)
      (should (member "GIT_HTTP_LOW_SPEED_LIMIT=1" (car commands)))
      (should (member "GIT_HTTP_LOW_SPEED_TIME=30" (car commands))))))

(ert-deftest pbt-user-error-message-with-percent-is-kept ()
  (let ((file (make-temp-file "pbt-pct")))
    (unwind-protect
        (progn
          (with-temp-file file (insert ";; -*- lexical-binding: t; -*-\n(signal 'user-error (list \"Pin is 100%\"))\n"))
          (let ((err (should-error (doom-packages--read file) :type 'user-error)))
            (should (equal (cadr err) "Pin is 100%"))))
      (delete-file file))))

(ert-deftest pbt-package-names-joins-packages ()
  (should (equal (doom-packages--package-names '(:packages (a b))) "a, b"))
  (should (equal (doom-packages--package-names '(:packages (a))) "a")))

(ert-deftest pbt-push-or-warn-pushes-new-commit ()
  (pbt--with-env
    (let ((dir (concat pbt--root "clone/")))
      (pbt--write (concat dir "f.el") "x\n")
      (pbt--prepare (concat dir "f.el"))
      (pbt--write (concat dir "g.txt") "y\n")
      (pbt--git dir "add" "-A")
      (pbt--git dir "commit" "--quiet" "-m" "New")
      (should (doom-packages--push-or-warn dir "commit"))
      (should (equal (pbt--remote-head dir) (pbt--head dir))))))

(ert-deftest pbt-push-or-warn-failure-returns-nil-and-warns ()
  (pbt--with-env
    (let ((dir (concat pbt--root "clone/")))
      (pbt--write (concat dir "f.el") "x\n")
      (pbt--prepare (concat dir "f.el"))
      (pbt--git dir "remote" "set-url" "origin" (concat pbt--root "missing.git"))
      (should-not (doom-packages--push-or-warn dir "revert"))
      (should (string-match-p "git push failed:" (pbt--output)))
      (should (string-match-p "the revert is local, run git push in" (pbt--output))))))

(ert-deftest pbt-bump-plan-codeberg-compare-url ()
  (pbt--with-env
    (let* ((old pbt-old)
           (new (pbt--commit "a")))
      (pbt--write pbt--module-file
                  (concat "(package! a\n  :recipe (:host codeberg :repo \"o/a\")\n  :pin \"" pbt-old "\")\n"))
      (setq doom-packages (pbt--read-files))
      (let ((updates (car (doom-packages--bump-plan nil))))
        (should (equal (plist-get (car updates) :url)
                       (format "https://codeberg.org/o/a/compare/%s...%s" old new)))))))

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

(ert-deftest pbt-unreachable-repo-with-nothing-moved-is-an-error ()
  (pbt--with-env
    (let ((a (pbt--commit "a")))
      (pbt--write pbt--module-file (concat (pbt--decl 'a a) (pbt--decl 'gone pbt-old)))
      (let ((err (should-error (pbt--bump nil t) :type 'user-error)))
        (should (equal (cadr err) "1 of 2 repos could not be checked; the rest are current")))
      (should-not (string-match-p pbt-up-to-date (pbt--output))))))

(ert-deftest pbt-no-repo-reachable-is-an-error ()
  (pbt--with-env
    (pbt--write pbt--module-file (concat (pbt--decl 'gone) (pbt--decl 'gone2)))
    (let ((err (should-error (pbt--bump nil t) :type 'user-error)))
      (should (equal (cadr err) "2 of 2 repos could not be checked")))))

;;; bin/doom-bump refusals

(defun pbt--load-bump-cli ()
  "Return a function of (OPTS &rest PACKAGES) that runs the body of `defcli! bump' in bin/doom-bump.
`get!' reads its key from OPTS, the plist of flag values."
  (with-temp-buffer
    (insert-file-contents (expand-file-name "bin/doom-bump" pbt-root))
    (goto-char (point-min))
    (unless (search-forward "(defcli! bump" nil t)
      (error "bin/doom-bump has no `defcli! bump' form"))
    (goto-char (match-beginning 0))
    (let* ((form (read (current-buffer)))
           (spec (nth 2 form))
           (flags (cl-loop for s in spec until (eq s '&args) collect (car s)))
           (rest-var (cadr (memq '&args spec)))
           (body (nthcdr 4 form)))
      (eval `(cl-macrolet ((get! (key) (list 'plist-get 'pbt--opts key)))
               (lambda (pbt--opts &rest ,rest-var)
                 (let* ,(mapcar (lambda (f) (list f (list 'plist-get 'pbt--opts (intern (format ":%s" f)))))
                                flags)
                   ,@body)))
            t))))

(ert-deftest pbt-bump-cli-refuses-canary-with-push-pending ()
  (let ((bump (pbt--load-bump-cli)) (called nil))
    (cl-letf (((symbol-function 'doom-packages-push-bump) (lambda (&rest _) (setq called t)))
              ((symbol-function 'doom-packages-bump-canary) (lambda (&rest _) (setq called t))))
      (let ((err (should-error (funcall bump '(:push-pending? t :canary? t)) :type 'user-error)))
        (should (string-match-p "cannot be combined with --push-pending" (cadr err))))
      (should-not called))))

(ert-deftest pbt-bump-cli-refuses-canary-in-active-install ()
  (let ((bump (pbt--load-bump-cli)) (called nil) (doom-emacs-dir "/fake/doom-lite/"))
    (cl-letf (((symbol-function 'doom-packages-active-install-p) (lambda () t))
              ((symbol-function 'doom-packages-bump-canary) (lambda (&rest _) (setq called t))))
      (let ((err (should-error (funcall bump '(:canary? t)) :type 'user-error)))
        (should (string-match-p "/fake/doom-lite/" (cadr err))))
      (should-not called))))

(ert-deftest pbt-bump-cli-canary-override-runs-in-active-install ()
  (let ((bump (pbt--load-bump-cli)) (called nil))
    (cl-letf (((symbol-function 'doom-packages-active-install-p) (lambda () t))
              ((symbol-function 'doom-packages-bump-canary) (lambda (&rest _) (setq called t))))
      (should (funcall bump '(:canary? t :suppress-prompts? t)))
      (should called))))

;;; The files a bump rewrites

(ert-deftest pbt-package-files-are-the-enabled-ones-in-load-order ()
  (let* ((root (file-name-as-directory (file-truename (make-temp-file "pbt-mods" t))))
         (doom-modules nil)
         (files (cl-loop for name in '("late" "early" "off")
                         collect (format "%stools/%s/packages.el" root name))))
    (unwind-protect
        (progn
          (dolist (file files) (make-directory (file-name-directory file) t) (pbt--write file ""))
          (make-directory (concat root "tools/bare") t)
          (doom-modules-initialize)
          (cl-loop for (name depth) in '((late 50) (bare 0) (early -50))
                   do (doom-module--put (cons :tools name) :path (format "%stools/%s/" root name)
                                        :depth (cons depth depth)))
          (should (equal (cl-remove-if-not (lambda (file) (string-prefix-p root file))
                                           (doom-packages--package-files))
                         (list (nth 1 files) (nth 0 files)))))
      (delete-directory root t))))

(ert-deftest pbt-config-behind-a-symlink-counts-as-tracked ()
  "A clean packages.el reached through a symlink into its repo can be bumped."
  (let* ((root (file-name-as-directory (file-truename (make-temp-file "pbt-link" t))))
         (doom-modules nil)
         (real (concat root "repo/config/packages.el"))
         (link (concat root "link")))
    (unwind-protect
        (progn
          (pbt--write real "")
          (pbt--git (concat root "repo") "init" "--quiet")
          (pbt--git (concat root "repo") "add" "-A")
          (pbt--git (concat root "repo") "commit" "--quiet" "-m" "base")
          (make-symbolic-link (concat root "repo/config") link)
          (doom-modules-initialize)
          (doom-module--put '(:tools . linked) :path (file-name-as-directory link) :depth '(0 . 0))
          (let ((files (cl-remove-if-not (lambda (file) (string-prefix-p root file))
                                         (doom-packages--package-files))))
            (should (equal files (list real)))
            (should-not (doom-packages--check-clean files))
            (pbt--write real ";; wip\n")
            (should-error (doom-packages--check-clean files) :type 'user-error)))
      (delete-directory root t))))

;;; packages-bump-tests.el ends here
