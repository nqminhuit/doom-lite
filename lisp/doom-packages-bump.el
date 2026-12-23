;;; lisp/doom-packages-bump.el -*- lexical-binding: t; -*-
;;; Commentary:
;;
;; The release workflow on top of the package backend in doom-packages.el:
;; bumping pins, pushing the bump commits, and rolling back the last change.
;;
;;; Code:

(require 'doom-packages)


;;; ** Bumping pins

(defconst doom-packages--version-comment-re ";+ *v?[0-9]+\\(\\.[0-9]+\\)+"
  "A trailing comment that records a package's version, which a bump makes stale.")

(defun doom-packages--ls-remote-all (jobs)
  "Run (KEY REMOTE REF) JOBS in parallel; return an alist of (KEY SHA . ERROR).
SHA is nil, with ERROR set, if REF could not be resolved."
  (mapcar
   (lambda (entry)
     (pcase-let ((`((,key ,_remote ,ref) . (,status . ,out)) entry))
       (let ((sha (and (eq status 0)
                       (cl-loop for line in (split-string out "\n" t)
                                for (id name) = (split-string line "\t")
                                if (and (equal name ref) (string-match-p doom-packages--sha-re id))
                                return (downcase id)))))
         (cons key (cons sha (unless sha
                               (if (eq status 0)
                                   (format "%s not found" ref)
                                 (string-trim out))))))))
   (doom-packages--run-pool
    jobs
    (lambda (job finish)
      (pcase-let ((`(,_key ,remote ,ref) job))
        (doom-packages--git-async default-directory (list "ls-remote" remote ref) finish))))))

(defun doom-packages--package-files ()
  "The packages.el files `doom-package-list' reads, in load order.
Real paths: git rejects one through a symlinked `doom-user-dir' as outside its repo."
  (cl-loop for key in (doom-module-list)
           for file = (or (doom-module-expand-path key doom-module-packages-file)
                          (doom-module-locate-path key doom-module-packages-file))
           if (and file (file-exists-p file)) collect (file-truename file)))

(defun doom-packages--find-pin-form (package)
  "Return (FILE BEG END) of the last `package!' form of PACKAGE that sets :pin."
  (let ((coding-system-for-read 'utf-8-unix) ; positions must match `--locate-pin'
        found)
    (dolist (file (doom-packages--package-files))
      (with-temp-buffer
        (insert-file-contents file)
        (doom-packages--map-package-forms
         (lambda (form beg end)
           (when (and (consp form)
                      (eq (car-safe (cdr form)) package)
                      (plist-member (cddr form) :pin))
             (setq found (list file beg end))))
         t)))
    found))

(defun doom-packages--locate-pin (package old)
  "Return (FILE BEG END MATCH-BEG MATCH-END) for the quoted OLD pin of PACKAGE.
BEG..END is the `package!' form, MATCH-BEG..MATCH-END the literal inside it.
Reads FILE as utf-8-unix, so positions agree with `doom-packages--rewrite-pin'."
  (pcase-let ((`(,file ,beg ,end) (or (doom-packages--find-pin-form package)
                                      (user-error "Cannot find where %s sets its :pin" package))))
    (let ((coding-system-for-read 'utf-8-unix)
          (case-fold-search t))
      (with-temp-buffer
        (insert-file-contents file)
        (with-syntax-table emacs-lisp-mode-syntax-table
          (goto-char beg)
          (unless (search-forward (format "\"%s\"" old) end t)
            (user-error "%s's :pin in %s is not the literal %s" package file old))
          (list file beg end (match-beginning 0) (match-end 0)))))))

(defun doom-packages--rewrite-pin (package old new)
  "Replace PACKAGE's pin OLD with NEW in the file that sets it; return that file.
Also drops a trailing version comment on the pin's line, which would go stale."
  (pcase-let ((`(,file ,_ ,_ ,mbeg ,mend) (doom-packages--locate-pin package old)))
    (let ((coding-system-for-read 'utf-8-unix)
          (coding-system-for-write 'utf-8-unix))
      (with-temp-buffer
        (insert-file-contents file)
        (with-syntax-table emacs-lisp-mode-syntax-table
          (goto-char mbeg)
          (delete-region mbeg mend)
          (insert (format "\"%s\"" new))
          (when (re-search-forward (concat "[ \t]*\\(" doom-packages--version-comment-re "\\)")
                                   (line-end-position) t)
            (when (nth 4 (syntax-ppss (1+ (match-beginning 1))))
              (delete-region (match-beginning 0) (line-end-position)))))
        (write-region nil nil file nil 'silent)))
    file))

(defun doom-packages--check-pin-form (package old)
  "Return the file setting PACKAGE's pin, or signal a `user-error' if OLD can't be rewritten there."
  (car (doom-packages--locate-pin package old)))

(defun doom-packages--bump-plan (names)
  "Resolve upstream commits for the repos of NAMES (all installed if nil).
Returns (UPDATES TOTAL FAILED). UPDATES is a list of plists with :repo, :packages,
:old, :new, :files and :url; FAILED is an alist of (REPO . MESSAGE)."
  (let* ((installed (doom-packages--installed))
         (names (progn (dolist (name names)
                         (unless (memq name installed)
                           (user-error "%s is not an installed package" name)))
                       names))
         (repos (cl-remove-if-not
                 (lambda (repo) (or (null names)
                                    (cl-intersection names (plist-get (cdr repo) :packages))))
                 (doom-packages--repos)))
         (info (mapcar
                (lambda (repo)
                  (let* ((plist (cdr repo))
                         (recipes (mapcar (lambda (p) (doom-package-get p :recipe)) (plist-get plist :packages)))
                         (branch (cl-some (lambda (r) (plist-get r :branch)) recipes)))
                    (list (car repo) (plist-get plist :remote)
                          (if branch (format "refs/heads/%s" branch) "HEAD"))))
                repos))
         (resolved (doom-packages--ls-remote-all info))
         updates failed files)
    (dolist (repo repos)
      (pcase-let* ((plist (cdr repo))
                   (`(,sha . ,err) (cdr (assoc (car repo) resolved)))
                   (first (car (plist-get plist :packages)))
                   (recipe (doom-package-recipe first)))
        (cond ((null sha) (push (cons (car repo) err) failed))
              ((equal sha (plist-get plist :pin)))
              ((condition-case e
                   (progn (setq files (mapcar (lambda (p) (doom-packages--check-pin-form p (plist-get plist :pin)))
                                              (plist-get plist :packages)))
                          nil)
                 (user-error (push (cons (car repo) (cadr e)) failed) t)))
              (t
               (push (list :repo (car repo)
                           :packages (plist-get plist :packages)
                           :old (plist-get plist :pin) :new sha
                           :files (delete-dups files)
                           :url (doom-packages--host-url
                                  (doom-packages--known-host (plist-get recipe :host))
                                  :compare (plist-get recipe :repo) (plist-get plist :pin) sha))
                     updates)))))
    (list (nreverse updates) (length repos) (nreverse failed))))

;; Commits and pushes need the user's identity and credentials, so unlike
;; `doom-packages--git' this keeps the normal git config.
(defun doom-packages--user-git (dir &rest args)
  "Run git ARGS in DIR with the user's own git config. Returns (STATUS . OUTPUT)."
  (let ((default-directory (file-name-as-directory dir)))
    (with-temp-buffer
      (let ((status (apply #'call-process "git" nil t nil args)))
        (doom-log "packages:git: git %s -> %s" (string-join args " ") status)
        (cons status (string-trim-right (buffer-string)))))))

(defun doom-packages--toplevel (file)
  "The work tree root containing FILE, or nil if it is not in a git work tree."
  (let ((result (doom-packages--git (file-name-directory file) "rev-parse" "--show-toplevel")))
    (and (zerop (car result)) (file-name-as-directory (cdr result)))))

(defun doom-packages--own-checkout-p (dir)
  "Non-nil if DIR is the doom-lite checkout, the only repo bump and rollback push."
  (file-equal-p dir doom-emacs-dir))

(defconst doom-packages--dirty-checkout-format
  "Uncommitted changes in %s; commit or stash them first")

(defun doom-packages--file-dirty-p (dir file)
  "Non-nil if FILE differs from HEAD in the checkout DIR."
  (not (zerop (car (doom-packages--git dir "diff" "--quiet" "HEAD" "--" file)))))

(defun doom-packages--check-checkout-clean (dir)
  "Signal a `user-error' if tracked files in the checkout DIR have changes."
  (unless (zerop (car (doom-packages--git dir "diff" "--quiet" "HEAD")))
    (user-error doom-packages--dirty-checkout-format (abbreviate-file-name dir))))

(defun doom-packages--ref-p (dir ref)
  "Non-nil if REF resolves in the checkout DIR."
  (zerop (car (doom-packages--git dir "rev-parse" "--verify" "--quiet" ref))))

(defun doom-packages--index-dirty-p (dir)
  "Non-nil if the index of the checkout DIR differs from HEAD."
  (not (zerop (car (doom-packages--git dir "diff" "--cached" "--quiet")))))

(defun doom-packages--unfinished-operation (dir)
  "The name of the git operation left unfinished in the checkout DIR, or nil."
  (or (cl-loop for (ref . name) in '(("MERGE_HEAD" . "merge")
                                     ("CHERRY_PICK_HEAD" . "cherry-pick")
                                     ("REVERT_HEAD" . "revert"))
               if (doom-packages--ref-p dir ref) return name)
      (cl-loop for (state . name) in '(("rebase-merge" . "rebase")
                                       ("rebase-apply" . "rebase or am")
                                       ("sequencer" . "cherry-pick or revert"))
               for path = (cdr (doom-packages--git dir "rev-parse" "--git-path" state))
               if (file-exists-p (expand-file-name path (file-name-as-directory dir))) return name)))

(defun doom-packages--check-clean (files)
  "Signal a `user-error' unless every file of FILES is tracked and unmodified in git."
  (let ((bad (cl-remove-if
              (lambda (file)
                (when-let* ((top (doom-packages--toplevel file)))
                  (and (zerop (car (doom-packages--git top "ls-files" "--error-unmatch" "--" file)))
                       (not (doom-packages--file-dirty-p top file)))))
              files)))
    (when bad
      (user-error "Not in git or has uncommitted changes: %s; commit or stash them first"
                  (mapconcat #'doom-packages--short-path bad ", ")))))

(defun doom-packages--commit-message (updates)
  "The commit message for UPDATES, which all touch the same repo."
  (let ((names (delete-dups (apply #'append (mapcar (lambda (up) (copy-sequence (plist-get up :packages))) updates)))))
    (concat (if (cdr names)
                (format "Bump %d packages" (length names))
              (format "Bump %s" (car names)))
            "\n\n"
            (mapconcat (lambda (up)
                         (format "- %s: %s -> %s"
                                 (doom-packages--package-names up)
                                 (doom-packages--abbrev (plist-get up :old))
                                 (doom-packages--abbrev (plist-get up :new))))
                       updates "\n"))))

(defun doom-packages--commit-bump (updates)
  "Commit the pins UPDATES wrote, one commit per repo; nothing is pushed here.
Returns a list of (:dir :sha :pushed :files) plists, which is recorded for rollback.
Pushing waits for `doom-packages-push-bump', after the bump passed the smoke test."
  (let ((files (doom-packages--bump-files updates))
        groups commits)
    (dolist (file files)
      (let ((top (or (doom-packages--toplevel file) (user-error "%s is not in a git work tree" file))))
        (setf (alist-get top groups nil nil #'equal)
              (append (alist-get top groups nil nil #'equal) (list file)))))
    (pcase-dolist (`(,top . ,group) groups)
      (let* ((ups (cl-remove-if-not (lambda (up) (cl-intersection group (plist-get up :files) :test #'equal))
                                    updates))
             (result (apply #'doom-packages--user-git top "commit" "-m" (doom-packages--commit-message ups)
                            "--" group)))
        (unless (zerop (car result))
          (user-error "git commit failed in %s: %s" (abbreviate-file-name top) (cdr result)))
        (push (list :dir top :sha (doom-packages--checkout-head top) :pushed nil :files group)
              commits)))
    (nreverse commits)))

(defun doom-packages--in-head-p (dir sha)
  "Non-nil if commit SHA is an ancestor of HEAD in DIR."
  (zerop (car (doom-packages--git dir "merge-base" "--is-ancestor" sha "HEAD"))))

(defun doom-packages--patch-ids (dir &rest args)
  "Pipe the output of git ARGS in DIR through `git patch-id --stable'.
Returns (PATCH-ID . COMMIT) pairs in output order, or nil if either git fails."
  (let ((default-directory (file-name-as-directory dir))
        (coding-system-for-read 'no-conversion)
        (coding-system-for-write 'no-conversion))
    (doom-packages--with-git-env
      (with-temp-buffer
        (when (and (zerop (apply #'call-process "git" nil t nil args))
                   (zerop (call-process-region (point-min) (point-max) "git" t t nil
                                               "patch-id" "--stable")))
          (mapcar (lambda (line) (let ((parts (split-string line))) (cons (car parts) (cadr parts))))
                  (split-string (buffer-string) "\n" t)))))))

(defun doom-packages--relocate-bump-commits (record)
  "Re-point the bump commits of RECORD that a rebase rewrote at their new SHAs.
Updates RECORD in place and returns non-nil if any commit changed."
  (let (changed)
    (when (eq (doom-packages--record-kind record) 'bump)
      (dolist (c (plist-get record :commits))
        (let ((dir (plist-get c :dir))
              (sha (plist-get c :sha)))
          (when (and (file-directory-p dir) (not (doom-packages--in-head-p dir sha)))
            (let* ((fork (doom-packages--git dir "merge-base" sha "HEAD"))
                   (old-id (and (zerop (car fork))
                                (caar (doom-packages--patch-ids dir "show" sha))))
                   ;; Newest match wins: a bump/revert/re-bump history repeats patches.
                   (new (and old-id
                             (cdr (assoc old-id (doom-packages--patch-ids
                                                 dir "log" "-p" (format "%s..HEAD" (cdr fork))))))))
              (when new
                (print! "Bump commit %s was rebased as %s in %s"
                        (doom-packages--abbrev sha) (doom-packages--abbrev new)
                        (abbreviate-file-name dir))
                (plist-put c :sha new)
                (setq changed t)))))))
    changed))

;;;###autoload
(defun doom-packages-push-bump ()
  "Push the doom-lite commit of the last bump, if it is still unpushed.
Returns non-nil if something was pushed; signals a `user-error' (after warning) if a push failed."
  (let* ((record (doom-packages--rollback-read))
         (relocated (doom-packages--relocate-bump-commits record))
         (commits (and (eq (doom-packages--record-kind record) 'bump) (plist-get record :commits)))
         (pending (cl-remove-if-not
                   (lambda (c) (and (not (plist-get c :pushed)) (doom-packages--own-checkout-p (plist-get c :dir))))
                   commits))
         pushed failed)
    (when relocated (doom-packages--rollback-save record))
    (if (null pending)
        (print! "No unpushed bump commit to push")
      (dolist (c pending)
        (let ((dir (plist-get c :dir)))
          (if (not (doom-packages--in-head-p dir (plist-get c :sha)))
              (progn (setq failed t)
                     (print! (warn "Bump commit %s is no longer in %s's history; not pushing. Run git push there yourself if that's intended")
                             (doom-packages--abbrev (plist-get c :sha)) (abbreviate-file-name dir)))
            (if (doom-packages--push-or-warn dir "commit")
                (progn (plist-put c :pushed t)
                       (setq pushed t)
                       (print! (success "Pushed %s in %s") (doom-packages--abbrev (plist-get c :sha))
                               (abbreviate-file-name dir))
                       (print! "Restart Emacs and test. If something broke: doom rollback."))
              (setq failed t)))))
      (when pushed (doom-packages--rollback-save record))
      (when failed (user-error "The bump commit is not pushed")))
    pushed))

(defun doom-packages--describe-commits (commits)
  "A short summary such as \"abc1234 in ~/dir\" for COMMITS."
  (mapconcat (lambda (c)
               (format "%s in %s" (doom-packages--abbrev (plist-get c :sha))
                       (abbreviate-file-name (plist-get c :dir))))
             commits ", "))

(defun doom-packages--short-path (file)
  (if (file-in-directory-p file doom-emacs-dir)
      (file-relative-name file doom-emacs-dir)
    (abbreviate-file-name file)))

(defun doom-packages--split-in-tree (updates)
  "Split UPDATES into (IN-TREE . OUTSIDE): OUTSIDE ones touch a file outside `doom-emacs-dir'."
  (cl-loop for up in updates
           if (cl-every (lambda (f) (file-in-directory-p f doom-emacs-dir)) (plist-get up :files))
           collect up into in
           else collect up into out
           finally return (cons in out)))

(defconst doom-packages--canary-result-env "DOOM_CANARY_RESULT"
  "Environment variable naming the file `doom-packages-bump-canary' writes its canary result to.")
(defconst doom-packages--canary-key-updated "updated")
(defconst doom-packages--canary-key-total "total")
(defconst doom-packages--canary-key-pin "pin")

(defun doom-packages--write-canary-result (file updates total)
  "Write the canary result of a bump to FILE atomically; UPDATES and TOTAL as in `doom-packages--bump-plan'.
The format is one `key=value' line each: `updated=N' (repos moved), `total=M'
(repos checked) and one `pin=REPO OLD NEW' per moved repo, with full SHAs.
The canary driver reads it."
  (let ((tmp (make-temp-file (concat file ".")))
        (coding-system-for-write 'utf-8-unix))
    (with-temp-file tmp
      (insert (format "%s=%d\n%s=%d\n" doom-packages--canary-key-updated (length updates)
                      doom-packages--canary-key-total total))
      (dolist (up updates)
        (insert (format "%s=%s %s %s\n" doom-packages--canary-key-pin (plist-get up :repo)
                        (plist-get up :old) (plist-get up :new)))))
    (rename-file tmp file t)))

(defun doom-packages--maybe-write-canary-result (updates total)
  "Write the canary result file named by $DOOM_CANARY_RESULT, if set."
  (when-let* ((file (getenv doom-packages--canary-result-env))
              ((not (string-empty-p file))))
    (doom-packages--write-canary-result file updates total)))

(defun doom-packages--package-names (plist)
  "PLIST's :packages as a comma-separated string."
  (mapconcat #'symbol-name (plist-get plist :packages) ", "))

(defun doom-packages--push-or-warn (dir what)
  "Run git push in DIR; return non-nil on success, else warn that WHAT is only local."
  (let ((push (doom-packages--user-git dir "push")))
    (or (zerop (car push))
        (progn (print! (warn "git push failed: %s; the %s is local, run git push in %s")
                       (cdr push) what (abbreviate-file-name dir))
               nil))))

(defun doom-packages--bump-files (updates)
  "The packages.el files UPDATES will rewrite."
  (delete-dups (apply #'append (mapcar (lambda (up) (plist-get up :files)) updates))))

(defun doom-packages--report-unresolved (failed)
  "Warn about each (REPO . MSG) of FAILED that could not be resolved."
  (pcase-dolist (`(,repo . ,msg) failed)
    (print! (warn "Could not resolve %s, skipping: %s") repo msg)))

(defun doom-packages--print-bump-plan (updates total)
  "List the UPDATES out of TOTAL repos."
  (dolist (up updates)
    (print! (item "%s: %s -> %s (%s)")
            (doom-packages--package-names up)
            (doom-packages--abbrev (plist-get up :old))
            (doom-packages--abbrev (plist-get up :new))
            (mapconcat #'doom-packages--short-path (plist-get up :files) ", "))
    (print-group! (print! "%s" (plist-get up :url))))
  (print! "%d of %d repos have updates" (length updates) total))

(defun doom-packages--apply-bump (updates)
  "Rewrite the pins of UPDATES, re-read the packages and verify every pin moved."
  (dolist (up updates)
    (dolist (name (plist-get up :packages))
      (doom-packages--rewrite-pin name (plist-get up :old) (plist-get up :new))))
  (doom-initialize-packages t)
  (dolist (up updates)
    (dolist (name (plist-get up :packages))
      (unless (equal (downcase (or (doom-package-get name :pin) "")) (plist-get up :new))
        (user-error "%s's :pin did not change to %s after rewriting; check its declaration"
                    name (plist-get up :new))))))

;;;###autoload
(defun doom-packages-bump (&optional names yes?)
  "Move the pins of NAMES (default: all installed packages) to upstream HEAD.
Shows what would change and asks first, unless YES? is non-nil.
Commits the pins it writes but does not push; see `doom-packages-push-bump'.
Returns non-nil if it wrote pins. Does not sync."
  (doom-packages--require-git)
  (doom-initialize-packages)
  (pcase-let ((`(,updates ,total ,failed) (doom-packages--bump-plan names)))
    (doom-packages--report-unresolved failed)
    (if (null updates)
        (progn (when failed
                 (user-error "%d of %d repos could not be checked%s" (length failed) total
                             (if (< (length failed) total) "; the rest are current" "")))
               (print! (success "All pins are current"))
               nil)
      (doom-packages--check-clean (doom-packages--bump-files updates))
      (doom-packages--print-bump-plan updates total)
      (when (or yes? (y-or-n-p (format! "  %s" "Commit these pins, then sync and push?")))
        (let ((originals nil))
          (dolist (file (doom-packages--bump-files updates))
            (push (cons file (doom-packages--file-bytes file)) originals))
          ;; Record even if a later rewrite fails: some files may already be written.
          (unwind-protect
              (doom-packages--apply-bump updates)
            (doom-packages--record-bump updates originals)))
        (let ((commits (doom-packages--commit-bump updates)))
          (doom-packages--rollback-save
           (doom-packages--make-record
           'bump
           :repos (doom-packages--record-repos updates)
           :commits commits))
          (print! (success "Bumped %d repos, committed %s, not pushed yet; syncing...")
                  (length updates) (doom-packages--describe-commits commits)))
        t))))

;;;###autoload
(defun doom-packages-bump-canary (&optional names)
  "Rewrite the pins of NAMES (default: all) inside `doom-emacs-dir' to upstream HEAD.
Never asks, leaves no commit or rollback record, only the rewritten pins in the
working tree, and writes the result file named by $DOOM_CANARY_RESULT once the
pins are verified. Pins declared outside `doom-emacs-dir' are skipped.
Returns non-nil if it wrote pins. Does not sync."
  (doom-packages--require-git)
  (doom-initialize-packages)
  (pcase-let ((`(,updates ,total ,failed) (doom-packages--bump-plan names)))
    (doom-packages--report-unresolved failed)
    (when failed
      (user-error "Could not resolve %d repo(s); a fresh install would fail" (length failed)))
    (pcase-let ((`(,in . ,out) (doom-packages--split-in-tree updates)))
      (dolist (up out)
        (print! (item "skipped (pinned outside doom-lite): %s")
                (doom-packages--package-names up)))
      (setq updates in))
    (if (null updates)
        (progn
          (doom-packages--maybe-write-canary-result nil total)
          (print! (success "All pins are current"))
          nil)
      (doom-packages--check-clean (doom-packages--bump-files updates))
      (doom-packages--print-bump-plan updates total)
      (doom-packages--apply-bump updates)
      (doom-packages--maybe-write-canary-result updates total)
      (print! (success "Canary: rewrote the pins of %d repos in the working tree, nothing committed")
              (length updates))
      (print! "Undo with: git checkout -- '*packages.el' && doom sync")
      t)))

;;; ** Rollback

(defconst doom-packages--rollback-header "Last change: doom %s at %s")

(defun doom-packages--rollback-file ()
  (expand-file-name "rollback.eld" doom-state-dir))

(defun doom-packages--file-bytes (file)
  "FILE's raw contents, base64-encoded so they survive printing byte for byte."
  (with-temp-buffer
    (set-buffer-multibyte nil)
    (insert-file-contents-literally file)
    (base64-encode-string (buffer-string) t)))

(defun doom-packages--bytes-hash (b64)
  (secure-hash 'sha1 (base64-decode-string b64)))

;; Kinds: `bump' (has :commits), `bump-files' (pins only, the fallback if the
;; commit step fails) and `up'.
(defun doom-packages--make-record (type &rest props)
  "A rollback record of TYPE, stamped with the current time, plus PROPS."
  (append (list :type type :time (format-time-string "%FT%T%z")) props))

(defun doom-packages--record-kind (record)
  "The kind of RECORD; a legacy `bump' record without :commits is `bump-files'."
  (let ((type (plist-get record :type)))
    (if (and (eq type 'bump) (not (plist-get record :commits)))
        'bump-files
      type)))

(defun doom-packages--rollback-save (record)
  "Replace the undo record with RECORD (written to a temp file, then renamed)."
  (let ((file (doom-packages--rollback-file))
        (print-length nil) (print-level nil) (print-circle nil)
        (coding-system-for-write 'utf-8-unix))
    (make-directory (file-name-directory file) t)
    (let ((tmp (make-temp-file (concat file "."))))
      (with-temp-file tmp (prin1 record (current-buffer)))
      (rename-file tmp file t))))

(defun doom-packages--rollback-read ()
  "The undo record, or nil if there is none."
  (let ((file (doom-packages--rollback-file)))
    (when (file-exists-p file)
      (let ((coding-system-for-read 'utf-8-unix))
        (with-temp-buffer
          (insert-file-contents file)
          (read (current-buffer)))))))

(defun doom-packages--record-repos (updates)
  (mapcar (lambda (up)
            (list (plist-get up :repo)
                  :packages (plist-get up :packages)
                  :old (plist-get up :old) :new (plist-get up :new)))
          updates))

(defun doom-packages--record-bump (updates originals)
  "Save an undo record for UPDATES; ORIGINALS maps files to their pre-bump bytes."
  (let (files)
    (pcase-dolist (`(,file . ,before) originals)
      (let ((after (doom-packages--file-bytes file)))
        (unless (equal before after)
          (push (list file :before before :after-hash (doom-packages--bytes-hash after)) files))))
    (when files
      (doom-packages--rollback-save
       (doom-packages--make-record
        'bump-files
        :repos (doom-packages--record-repos updates)
        :files (nreverse files))))))

(defun doom-packages--checkout-head (dir)
  "The commit HEAD points at in the checkout DIR."
  (let ((result (doom-packages--git dir "rev-parse" "HEAD")))
    (unless (zerop (car result))
      (user-error "Cannot read HEAD of %s" (abbreviate-file-name dir)))
    (cdr result)))

;;;###autoload
(defun doom-packages-upgrade (dir)
  "Fast-forward the doom-lite checkout DIR from its remote and record the pull.
Returns non-nil if HEAD moved, i.e. the caller should sync."
  (let ((default-directory (file-name-as-directory dir)))
    (unless (file-exists-p ".git")
      (user-error "%s is not a git checkout" (abbreviate-file-name dir)))
    (doom-packages--check-checkout-clean dir)
    (print! (start "Pulling %s...") (path dir))
    (let ((from (doom-packages--checkout-head dir)))
      (print-group!
        (unless (sh! git pull --ff-only)
          (user-error "git pull failed in %s; resolve it (e.g. a diverged branch), then rerun doom up"
                      (abbreviate-file-name dir))))
      (let ((to (doom-packages--checkout-head dir)))
        (if (equal from to)
            (progn (print! (success "Nothing new; skipping sync"))
                   nil)
          ;; Lets 'doom rollback' undo the pull.
          (doom-packages-record-up dir from to)
          t)))))

;;;###autoload
(defun doom-packages-record-up (dir from to)
  "Save an undo record for a pull in DIR that moved HEAD from FROM to TO.
Does nothing if HEAD did not move, so an earlier record stays."
  (unless (equal from to)
    (doom-packages--rollback-save
     (doom-packages--make-record 'up :dir dir :from from :to to))))

(defun doom-packages--bump-preflight (record)
  (dolist (c (plist-get record :commits))
    (let ((dir (plist-get c :dir)))
      (unless (and (file-directory-p dir) (doom-packages--in-head-p dir (plist-get c :sha)))
        (user-error "Commit %s is no longer in %s's history"
                    (doom-packages--abbrev (plist-get c :sha)) (abbreviate-file-name dir)))
      (when-let* ((operation (doom-packages--unfinished-operation dir)))
        (user-error "%s has an unfinished %s; finish or abort it first"
                    (abbreviate-file-name dir) operation))
      (when-let* ((dirty (cl-remove-if
                          (lambda (f) (not (doom-packages--file-dirty-p dir f)))
                          (plist-get c :files))))
        (user-error "%s has uncommitted changes; commit or stash them first"
                    (mapconcat #'doom-packages--short-path dirty ", ")))
      ;; A revert commits the index, so git refuses to start one over staged changes.
      (when (and (not (eq (doom-packages--commit-action c) 'drop))
                 (doom-packages--index-dirty-p dir))
        (user-error "%s has staged changes; commit or unstage them first"
                    (abbreviate-file-name dir))))))

(defun doom-packages--bump-files-preflight (record)
  (let ((edited (cl-remove-if
                 (lambda (entry)
                   (and (file-exists-p (car entry))
                        (equal (doom-packages--bytes-hash (doom-packages--file-bytes (car entry)))
                               (plist-get (cdr entry) :after-hash))))
                 (plist-get record :files))))
    (when edited
      (user-error "%s changed since the bump; rolling back would overwrite those edits"
                  (mapconcat (lambda (e) (doom-packages--short-path (car e))) edited ", ")))))

(defun doom-packages--up-preflight (record)
  (let ((dir (plist-get record :dir)))
    (unless (file-directory-p dir)
      (user-error "%s no longer exists" (abbreviate-file-name dir)))
    (let ((head (doom-packages--checkout-head dir)))
      (unless (equal head (plist-get record :to))
        (user-error "%s is at %s, not %s where doom up left it; roll back by hand"
                    (abbreviate-file-name dir)
                    (doom-packages--abbrev head) (doom-packages--abbrev (plist-get record :to)))))
    (doom-packages--check-checkout-clean dir)
    (doom-packages--check-overwrites dir (plist-get record :from) (plist-get record :to))))

(defun doom-packages--check-overwrites (dir from to)
  "Signal a `user-error' if resetting DIR from TO to FROM would overwrite untracked files."
  ;; --no-renames: a renamed file's old path must count as added too.
  (let ((result (doom-packages--git dir "diff" "--name-only" "-z" "--no-renames" "--diff-filter=A" to from)))
    (unless (zerop (car result))
      (user-error "git diff failed in %s: %s" (abbreviate-file-name dir) (cdr result)))
    (when-let* ((existing (cl-remove-if-not
                           (lambda (path)
                             (let ((file (expand-file-name path (file-name-as-directory dir))))
                               (or (file-exists-p file) (file-symlink-p file))))
                           (split-string (cdr result) "\0" t))))
      (user-error "rolling back would overwrite untracked files: %s; move them away first"
                  (string-join existing ", ")))))

(defun doom-packages--pins-in (text)
  "Alist of (PACKAGE . PIN) for the `package!' forms of TEXT that set a literal :pin."
  (let (pins)
    (with-temp-buffer
      (insert text)
      (doom-packages--map-package-forms
       (lambda (form _beg _end)
         (when (consp form)
           (let ((pin (plist-get (cddr form) :pin)))
             (when (and (symbolp (cadr form)) (stringp pin))
               (setf (alist-get (cadr form) pins) pin))))) t))
    pins))

(defun doom-packages--pin-changes (dir from to)
  "Lines like \"NAME: OLD7 -> NEW7\" for pins that differ between FROM and TO in DIR."
  (let ((names (cdr (doom-packages--git dir "diff" "--name-only" from to "--" "*packages.el")))
        lines)
    (dolist (path (split-string names "\n" t))
      (let ((old (doom-packages--pins-in (cdr (doom-packages--git dir "show" (format "%s:%s" from path)))))
            (new (doom-packages--pins-in (cdr (doom-packages--git dir "show" (format "%s:%s" to path))))))
        (pcase-dolist (`(,name . ,pin) new)
          (let ((was (cdr (assq name old))))
            (unless (equal was pin)
              (push (format "%s: %s -> %s" name
                            (if was (doom-packages--abbrev was) "(none)")
                            (doom-packages--abbrev pin))
                    lines))))))
    (nreverse lines)))

(defun doom-packages--print-bump-repos (record)
  (pcase-dolist (`(,_repo . ,plist) (plist-get record :repos))
    (print! (item "%s: %s -> %s")
            (doom-packages--package-names plist)
            (doom-packages--abbrev (plist-get plist :new))
            (doom-packages--abbrev (plist-get plist :old)))))

(defun doom-packages--bump-describe (record)
  (doom-packages--print-bump-repos record)
  (let ((commits (plist-get record :commits)))
    (dolist (c commits)
      (let ((sha (doom-packages--abbrev (plist-get c :sha)))
            (dir (abbreviate-file-name (plist-get c :dir))))
        (pcase (doom-packages--commit-action c)
          ('drop (print! "Drops local commit %s in %s" sha dir))
          ('revert-pushed (print! "Reverts %s in %s (pushed)" sha dir))
          (_ (print! "Reverts %s in %s (local)" sha dir)))))
    (when (cl-some (lambda (c) (eq (doom-packages--commit-action c) 'revert-pushed)) commits)
      (print! "The revert of a pushed commit will be pushed too."))))

(defun doom-packages--bump-files-describe (record)
  (doom-packages--print-bump-repos record)
  (let ((files (mapcar #'car (plist-get record :files))))
    (print! "Files restored: %s" (mapconcat #'doom-packages--short-path files ", "))
    (when-let* ((outside (cl-remove-if (lambda (f) (file-in-directory-p f doom-emacs-dir)) files)))
      (print! (warn "%s is outside %s") (mapconcat #'doom-packages--short-path outside ", ")
              (doom-packages--short-path doom-emacs-dir)))))

(defun doom-packages--up-describe (record)
  (let ((dir (plist-get record :dir))
        (from (plist-get record :from))
        (to (plist-get record :to)))
    (print! "doom-lite goes back from %s to %s" (doom-packages--abbrev to) (doom-packages--abbrev from))
    (print! "Commits undone:")
    (print-group!
      (dolist (line (split-string (cdr (doom-packages--git dir "log" "--oneline" (format "%s..%s" from to))) "\n" t))
        (print! "%s" line)))
    (when-let* ((pins (doom-packages--pin-changes dir from to)))
      (print! "Pin changes undone:")
      (print-group!
        (dolist (line pins) (print! "%s" line))))
    (print! "The next doom up pulls these commits again until they're reverted on master.")))

(defun doom-packages--revert-commits (commits)
  "Revert each of COMMITS, or undo the reverts already made and signal a `user-error'."
  (let (done)
    (dolist (c commits)
      (let* ((dir (plist-get c :dir))
             ;; Begun after the preflight, e.g. while the prompt was open: not ours to undo.
             (busy (or (doom-packages--unfinished-operation dir) (doom-packages--index-dirty-p dir)))
             (result (if busy
                         '(1 . "it has an unfinished git operation or staged changes")
                       (doom-packages--user-git dir "revert" "--no-edit" (plist-get c :sha)))))
        (if (zerop (car result))
            (push dir done)
          ;; Undo only what this revert left behind: its conflict, or changes it could not commit.
          (let* ((undo (cond (busy nil)
                             ((doom-packages--ref-p dir "REVERT_HEAD") '("revert" "--abort"))
                             ((doom-packages--index-dirty-p dir) '("reset" "--merge"))))
                 (stuck (and undo
                             (not (zerop (car (apply #'doom-packages--user-git dir undo))))
                             (list dir))))
            ;; --keep, not --hard: other uncommitted work in the repo must survive.
            (dolist (d done)
              (unless (zerop (car (doom-packages--user-git d "reset" "--keep" "HEAD~1")))
                (push d stuck)))
            (if (null stuck)
                (user-error "git revert of %s failed in %s, nothing was changed: %s"
                            (doom-packages--abbrev (plist-get c :sha)) (abbreviate-file-name dir) (cdr result))
              (user-error "git revert of %s failed in %s: %s; could not undo: %s — reset by hand"
                          (doom-packages--abbrev (plist-get c :sha)) (abbreviate-file-name dir) (cdr result)
                          (mapconcat #'abbreviate-file-name (nreverse stuck) ", ")))))))))

(defun doom-packages--pushed-p (dir sha &optional stored)
  "Non-nil if SHA is on DIR's upstream; without an upstream, fall back to STORED."
  (if (zerop (car (doom-packages--git dir "rev-parse" "--verify" "--quiet" "@{u}")))
      (zerop (car (doom-packages--git dir "merge-base" "--is-ancestor" sha "@{u}")))
    stored))

(defun doom-packages--commit-action (c)
  "How rollback undoes bump commit C: `revert-pushed', `drop' (unpushed HEAD) or `revert-local'."
  (let ((dir (plist-get c :dir))
        (sha (plist-get c :sha)))
    (cond ((doom-packages--pushed-p dir sha (plist-get c :pushed)) 'revert-pushed)
          ((equal (doom-packages--checkout-head dir) sha) 'drop)
          (t 'revert-local))))

(defun doom-packages--bump-apply (record)
  (let* ((actions (mapcar (lambda (c) (cons c (doom-packages--commit-action c)))
                          (plist-get record :commits)))
         (drops (cl-loop for (c . a) in actions if (eq a 'drop) collect c))
         (reverts (cl-loop for (c . a) in actions unless (eq a 'drop) collect c)))
    (doom-packages--revert-commits reverts)
    (pcase-dolist (`(,c . ,action) actions)
      (let ((dir (plist-get c :dir)))
        (when (eq action 'revert-local)
          (print! (warn "The bump and its revert are both local and unpushed in %s")
                  (abbreviate-file-name dir)))
        (when (and (eq action 'revert-pushed) (doom-packages--own-checkout-p dir))
          (doom-packages--push-or-warn dir "revert"))))
    (dolist (c drops)
      (let* ((dir (plist-get c :dir))
             (result (doom-packages--user-git dir "reset" "--keep" (concat (plist-get c :sha) "^"))))
        (unless (zerop (car result))
          (user-error "git reset failed in %s: %s" (abbreviate-file-name dir) (cdr result)))))))

(defun doom-packages--bump-files-apply (record)
  (pcase-dolist (`(,file . ,plist) (plist-get record :files))
    (let ((coding-system-for-write 'no-conversion))
      (with-temp-buffer
        (set-buffer-multibyte nil)
        (insert (base64-decode-string (plist-get plist :before)))
        (write-region nil nil file nil 'silent)))))

(defun doom-packages--up-apply (record)
  (let ((result (doom-packages--git (plist-get record :dir) "reset" "--hard" (plist-get record :from))))
    (unless (zerop (car result))
      (user-error "git reset failed: %s" (cdr result)))))

(defconst doom-packages--rollback-handlers
  '((bump :preflight doom-packages--bump-preflight
          :describe doom-packages--bump-describe
          :apply doom-packages--bump-apply)
    (bump-files :preflight doom-packages--bump-files-preflight
                :describe doom-packages--bump-files-describe
                :apply doom-packages--bump-files-apply)
    (up :preflight doom-packages--up-preflight
        :describe doom-packages--up-describe
        :apply doom-packages--up-apply))
  "Alist of (KIND :preflight FN :describe FN :apply FN), each FN taking a record.")

(defun doom-packages--rollback-call (op record)
  "Run OP (:preflight, :describe or :apply) of RECORD's kind on RECORD."
  (let* ((kind (doom-packages--record-kind record))
         (handler (alist-get kind doom-packages--rollback-handlers)))
    (unless handler
      (user-error "Unknown rollback record type %S" kind))
    (funcall (plist-get handler op) record)))

(defun doom-packages--rollback-preflight (record)
  "Signal a `user-error' unless RECORD can still be undone safely."
  (doom-packages--rollback-call :preflight record))

(defun doom-packages--rollback-describe (record)
  "Print what undoing RECORD will do."
  (print! "%s" (format doom-packages--rollback-header
                       (if (eq (doom-packages--record-kind record) 'up) "up" "bump")
                       (plist-get record :time)))
  (doom-packages--rollback-call :describe record))

(defun doom-packages--rollback-apply (record)
  (doom-packages--rollback-call :apply record))

;;;###autoload
(defun doom-packages-rollback (&optional yes?)
  "Undo the last `doom bump' or `doom up' after showing it and asking, unless YES?.
Returns non-nil if it rolled back (the caller then syncs)."
  (doom-packages--require-git)
  (let ((record (doom-packages--rollback-read)))
    (if (null record)
        (progn (print! "Nothing to roll back") nil)
      (when (doom-packages--relocate-bump-commits record)
        (doom-packages--rollback-save record))
      (doom-packages--rollback-preflight record)
      (doom-packages--rollback-describe record)
      (when (or yes? (y-or-n-p (format! "  %s" "Roll back?")))
        (doom-packages--rollback-apply record)
        (delete-file (doom-packages--rollback-file))
        (print! (success "Rolled back; syncing..."))
        (when (eq (doom-packages--record-kind record) 'bump-files)
          (print! "Pins restored; if you had committed the bump, the restored files now show as changes."))
        t))))

(provide 'doom-packages-bump)
;;; doom-packages-bump.el ends here
