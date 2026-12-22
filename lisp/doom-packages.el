;;; lisp/doom-packages.el -*- lexical-binding: t; -*-
;;; Commentary:
;;
;; Doom's package manager is a small backend of its own: no package.el, no
;; third-party package manager and no recipe repos. Every installed package is declared with
;; `package!', a full-SHA `:pin' and an explicit `:recipe'. 'doom sync' clones
;; each package's repo at its pin under .local/packages/repos/, lays out a build
;; dir per package (symlinks to the files its recipe selects), byte-compiles in
;; dependency order and generates autoloads. The generated profile init puts
;; the build dirs on the `load-path'.
;;
;; Interacting with it is done through Doom's bin/doom script. Highlights:
;;
;; - `doom install': sets up Doom for the first time: it checks out and builds
;;   every package. doom-lite ships no starter config; yours is `doom-user-dir'.
;; - `doom sync': your go-to command for making sure Doom is in optimal
;;   condition. It checks out every package at its pin, rebuilds what changed,
;;   removes what is no longer needed and regenerates the profile.
;;
;; How this works is: the system reads packages.el files located in each
;; activated module, your private config (`doom-user-dir'), and one in
;; `doom-core-dir'. These contain `package!' declarations that tell DOOM what
;; packages to install and where from. To bump packages, run 'doom bump', which
;; follows a recipe's `:branch'; or edit a `:pin' by hand and run 'doom sync'.
;;
;;; Code:

(require 'comp nil t)
(require 'cl-lib)
(require 'doom-modules)


;;
;;; * Variables

;;;###autoload
(defvar doom-packages ()
  "A list of enabled packages. Each element is a sublist, whose CAR is the
package's name as a symbol, and whose CDR is the plist supplied to its
`package!' declaration. Set by `doom-initialize-packages'.")

;;;###autoload
(defvar doom-disabled-packages ()
  "A list of packages that should be ignored by `use-package!' and `after!'.")

(defvar doom-packages-dir nil
  "Where repos and build dirs live. Defaults to packages/ under `doom-local-dir'.")

(defconst doom-packages--default-host 'github "The recipe :host used when a recipe names none.")

(defconst doom-packages-hosts
  '((github   :clone "https://github.com/%s.git"
              :web "https://github.com/%s"
              :compare "https://github.com/%s/compare/%s...%s")
    (codeberg :clone "https://codeberg.org/%s.git"
              :web "https://codeberg.org/%s"
              :compare "https://codeberg.org/%s/compare/%s...%s"))
  "Alist of (HOST :clone FMT :web FMT :compare FMT) for the supported recipe hosts.
FMT takes the repo \"owner/name\"; :compare also takes the old and new revision.")

(defvar doom-packages-host-urls nil
  "Alist of (HOST . FORMAT) overriding the :clone format of `doom-packages-hosts'.")

(defun doom-packages--recipe-host (recipe)
  "The :host symbol of RECIPE, with the default applied."
  (or (plist-get recipe :host) doom-packages--default-host))

(defun doom-packages--known-host (host)
  "HOST if `doom-packages-hosts' lists it, else the default host."
  (if (assq host doom-packages-hosts) host doom-packages--default-host))

(defun doom-packages--host-url (host kind &rest args)
  "Format HOST's url of KIND (:clone, :web or :compare) with ARGS."
  (let ((spec (cdr (assq host doom-packages-hosts))))
    (unless spec (error "unknown recipe :host %S" host))
    (apply #'format
           (or (and (eq kind :clone) (alist-get host doom-packages-host-urls))
               (plist-get spec kind))
           args)))

(defconst doom-packages--default-files
  '("*.el" "lisp/*.el"
    (:exclude ".dir-locals.el" "test.el" "tests.el" "*-test.el" "*-tests.el"
              "*-pkg.el" "*-autoloads.el"))
  "The :files a recipe gets when it has none (the .el files of a package, minus tests and generated files).")

(defconst doom-packages--recipe-keys '(:host :repo :files :compile :branch)
  "The keys a recipe may have. Only `doom bump' reads :branch; the pin decides the checkout.")

(defconst doom-packages--remote "origin")

(defconst doom-packages--quiet "--quiet")

(defconst doom-packages--sha-re "\\`[0-9a-fA-F]\\{40\\}\\'")

(defconst doom-packages--state-file ".state.el"
  "Per-package pin, recipe hash and Emacs version, kept in the build root.")

(defconst doom-packages--failed-marker "DOOM-PACKAGES-FAILED "
  "Prefix of the lines a compile child prints for each file that failed.")

(defvar doom-packages--last-failure nil
  "Output of the git command that last made a sync fail, for the CLI error handler.")

(defvar doom-packages--last-build-order nil
  "The packages the last `doom-packages-ensure' rebuilt, in the order it did so.")

(defvar doom-packages--full-fetches nil
  "Repos that needed a full fetch because fetching their pin shallowly failed.")

(defvar doom-packages--eln-output-path (car (bound-and-true-p native-comp-eln-load-path)))


;;
;;; * Library

(defun doom-packages--dir ()
  (or doom-packages-dir
      (file-name-concat (file-truename doom-local-dir) "packages/")))

(defun doom-packages--repos-dir (&optional repo)
  (file-name-concat (doom-packages--dir) "repos" repo))

;;;###autoload
(defun doom-packages-build-root ()
  "The build root for this Emacs version, with a trailing slash."
  (file-name-concat (doom-packages--dir) (format "build-%s" emacs-version) ""))

(defun doom-packages--build-dir (package)
  (file-name-concat (doom-packages-build-root) (format "%s" package)))

(defun doom-packages--autoloads-file (package)
  (file-name-concat (doom-packages--build-dir package)
                    (format "%s-autoloads.el" package)))

(defun doom-packages--declared-in (package)
  (or (doom-package-get package :declared-in) "an unknown packages.el"))

(defun doom-packages--error (package fmt &rest args)
  "Signal a `doom-package-error' naming PACKAGE and the packages.el declaring it."
  (signal 'doom-package-error
          (list (format "%s" package)
                (format "%s (declared in %s)" (apply #'format fmt args)
                        (doom-packages--declared-in package)))))

(defun doom-packages--installed ()
  "Names of the declared packages Doom installs, in declaration order."
  (cl-loop for (name . plist) in doom-packages
           unless (or (plist-get plist :ignore) (plist-get plist :disable))
           collect name))

;;;###autoload
(defun doom-packages-check-built ()
  (dolist (name (doom-packages--installed))
    (unless (file-directory-p (doom-packages--build-dir name))
      (user-error "Package state is incomplete. Run 'doom sync' first"))))


;;; ** Recipes and stage-1 rules

(defun doom-packages--normalize-recipe (recipe)
  (list :host (doom-packages--recipe-host recipe)
        :repo (plist-get recipe :repo)
        :files (if (plist-member recipe :files)
                   (plist-get recipe :files)
                 doom-packages--default-files)
        :compile (if (plist-member recipe :compile) (plist-get recipe :compile) t)))

(defun doom-packages--check-files (package files)
  (unless (proper-list-p files)
    (doom-packages--error package "recipe :files must be a list"))
  (dolist (item files)
    (unless (or (stringp item) (eq item :defaults)
                (and (eq (car-safe item) :exclude)
                     (proper-list-p item)
                     (cl-every #'stringp (cdr item))))
      (doom-packages--error package "invalid recipe :files entry %S" item))))

(defun doom-packages--check-recipe (package recipe)
  (unless (and recipe (proper-list-p recipe) (cl-evenp (length recipe)))
    (doom-packages--error package "needs a :recipe with at least :repo"))
  (cl-loop for (key _) on recipe by #'cddr
           unless (memq key doom-packages--recipe-keys)
           do (doom-packages--error package "unknown recipe key %S" key))
  (let ((host (doom-packages--recipe-host recipe))
        (repo (plist-get recipe :repo)))
    (unless (assq host doom-packages-hosts)
      (doom-packages--error package "unknown recipe :host %S" host))
    (unless (and (stringp repo) (string-match-p "\\`[^/ ]+/[^/ ]+\\'" repo))
      (doom-packages--error package "recipe :repo must be \"owner/name\", got %S" repo)))
  (doom-packages--check-files package (plist-get (doom-packages--normalize-recipe recipe) :files)))

(defun doom-packages--check-declarations ()
  "Stage 1: check every installed package's pin and recipe. Touches no network."
  (let (repos)
    (dolist (name (doom-packages--installed))
      (let ((pin (doom-package-get name :pin))
            (recipe (doom-package-get name :recipe)))
        (unless (and (stringp pin) (string-match-p doom-packages--sha-re pin))
          (doom-packages--error name "needs a full 40-character :pin, got %S" pin))
        (doom-packages--check-recipe name recipe)
        (let* ((repo (plist-get recipe :repo))
               (key (file-name-nondirectory repo))
               (seen (cdr (assoc key repos)))
               (id (format "%s:%s" (doom-packages--recipe-host recipe) repo)))
          (cond ((null seen) (push (list key id (downcase pin) name) repos))
                ((not (equal (car seen) id))
                 (doom-packages--error
                  name "repo %s clashes with %s's (both are cloned into repos/%s)"
                  id (nth 2 seen) key))
                ((not (equal (cadr seen) (downcase pin)))
                 (doom-packages--error
                  name "shares repo %s with %s but pins a different commit" repo (nth 2 seen)))))))))

(defun doom-packages--repos ()
  "Alist of (REPO-NAME . PLIST) for the repos the installed packages need.
PLIST has :remote, :pin and :packages."
  (let (repos)
    (dolist (name (doom-packages--installed))
      (let* ((recipe (doom-package-recipe name))
             (key (file-name-nondirectory (plist-get recipe :repo)))
             (entry (or (assoc key repos)
                        (car (push (cons key
                                         (list :remote (doom-packages--host-url
                                                       (doom-packages--recipe-host recipe)
                                                       :clone (plist-get recipe :repo))
                                               :pin (downcase (doom-package-get name :pin))))
                                   repos)))))
        (setcdr entry (plist-put (cdr entry) :packages
                                 (append (plist-get (cdr entry) :packages) (list name))))))
    (nreverse repos)))


;;; ** Git

(defmacro doom-packages--with-git-env (&rest body)
  "Run BODY with user and system git config ignored and git prompts disabled."
  (declare (indent 0))
  `(with-environment-variables
       (("GIT_CONFIG" nil)
        ("GIT_CONFIG_NOSYSTEM" "1")
        ("GIT_CONFIG_GLOBAL" (or (getenv "DOOMGITCONFIG") "/dev/null"))
        ("GIT_TERMINAL_PROMPT" "0")
        ;; A stalled connection must fail rather than hang.
        ("GIT_HTTP_LOW_SPEED_LIMIT" "1")
        ("GIT_HTTP_LOW_SPEED_TIME" "30"))
     ,@body))

(defun doom-packages--git (dir &rest args)
  "Run git ARGS in DIR with user and system git config ignored.
Returns (STATUS . OUTPUT)."
  (let ((default-directory (file-name-as-directory dir)))
    (doom-packages--with-git-env
      (with-temp-buffer
        (let ((status (apply #'call-process "git" nil t nil args)))
          (doom-log "packages:git: git %s -> %s" (string-join args " ") status)
          (cons status (string-trim-right (buffer-string))))))))

(defun doom-packages--head (dir)
  (when (file-directory-p (file-name-concat dir ".git"))
    (let ((result (doom-packages--git dir "rev-parse" "HEAD")))
      (and (zerop (car result)) (downcase (cdr result))))))

(defconst doom-packages--pool-jobs 8
  "How many child processes `doom-packages--run-pool' runs at once by default.")

(defconst doom-packages--pool-grace 0.5
  "Seconds the pool waits with no live process before deciding a job was lost.")

(defvar doom-packages--pool-procs nil
  "Processes started under `doom-packages--run-pool', killed if the pool is aborted.")

(defun doom-packages--run-pool (jobs start &rest keys)
  "Run JOBS through a bounded pool; return ((JOB . RESULT) ...) in JOBS order.
START is called as (START JOB FINISH) and must call FINISH once with the job's
result, usually from a process sentinel; sentinels must stay thin, because
continuations (:on-done, later starts) only run from this wait loop. Processes
a job starts should be pushed onto `doom-packages--pool-procs'.
KEYS: :limit is the concurrency (default `doom-packages--pool-jobs'); :ready is
\(READY JOB), true once JOB may start (default always); :on-done is
\(ON-DONE JOB RESULT), whose value replaces RESULT; :stop is (STOP RESULT), true
to start no more jobs; :cleanup is (CLEANUP JOB), run for each unfinished job if
the pool is aborted. Jobs that never started are left out of the result. An
error from START or :on-done stops new jobs, lets running ones finish, then is
re-signaled."
  (let* ((limit (or (plist-get keys :limit) doom-packages--pool-jobs))
         (ready (plist-get keys :ready))
         (on-done (plist-get keys :on-done))
         (stop (plist-get keys :stop))
         (cleanup (plist-get keys :cleanup))
         (all (cl-loop for job in jobs for i from 0 collect (cons i job)))
         (pending (copy-sequence all))
         (results (make-hash-table))
         (unfinished nil)
         (doom-packages--pool-procs nil)
         (running 0)
         (ok nil)
         (idle-since nil)
         completed held)
    (unwind-protect
        (progn
          (while (or completed (> running 0) pending)
            (dolist (entry (prog1 (nreverse completed) (setq completed nil)))
              (cl-decf running)
              (setq unfinished (delq (assq (car entry) all) unfinished))
              (condition-case err
                  (let* ((job (cdr (assq (car entry) all)))
                         (result (if on-done (funcall on-done job (cdr entry)) (cdr entry))))
                    (puthash (car entry) result results)
                    (when (and stop (funcall stop result)) (setq pending nil)))
                (error (setq held err pending nil))))
            (while (and pending (not held) (< running limit)
                        (when-let* ((entry (cl-find-if (lambda (e) (or (null ready) (funcall ready (cdr e))))
                                                       pending)))
                          (setq pending (delq entry pending))
                          (cl-incf running)
                          (push entry unfinished)
                          (condition-case err
                              (let ((fired nil))
                                (funcall start (cdr entry)
                                         (lambda (result)
                                           (unless fired
                                             (setq fired t)
                                             (push (cons (car entry) result) completed)))))
                            (error (cl-decf running)
                                   (setq unfinished (delq entry unfinished)
                                         held err pending nil)))
                          t)))
            (cond (completed)
                  ((> running 0)
                   (accept-process-output nil 0.05)
                   ;; No live process and nothing completed: a callback died in a sentinel.
                   (if (or completed (cl-some #'process-live-p doom-packages--pool-procs))
                       (setq idle-since nil)
                     (setq idle-since (or idle-since (float-time)))
                     (when (> (- (float-time) idle-since) doom-packages--pool-grace)
                       (setq held (list 'error "Package job pool lost a job (a callback failed)")
                             pending nil
                             running 0))))
                  (pending (setq held (list 'error "Package job pool is stuck: unmet dependencies")
                                 pending nil))))
          (when held (signal (car held) (cdr held)))
          (setq ok t))
      (unless ok
        (dolist (proc doom-packages--pool-procs)
          (when (process-live-p proc) (delete-process proc)))
        (when cleanup
          (dolist (entry unfinished) (ignore-errors (funcall cleanup (cdr entry)))))))
    (cl-loop for (i . job) in all
             for r = (gethash i results 'none)
             unless (eq r 'none) collect (cons job r))))

(defun doom-packages--git-async (dir args callback)
  "Run git ARGS in DIR like `doom-packages--git', without blocking.
Calls CALLBACK with (STATUS . OUTPUT) from the sentinel; keep it thin."
  (let ((default-directory (file-name-as-directory dir))
        (buf (generate-new-buffer " *doom-git*")))
    (doom-packages--with-git-env
      (push (make-process
             :name "doom-git" :buffer buf :noquery t :connection-type 'pipe
             :command (cons "git" args)
             :sentinel (lambda (proc _event)
                         (unless (process-live-p proc)
                           (let ((status (process-exit-status proc))
                                 (output (with-current-buffer buf (string-trim-right (buffer-string)))))
                             (kill-buffer buf)
                             (doom-log "packages:git: git %s -> %s" (string-join args " ") status)
                             (funcall callback (cons status output))))))
            doom-packages--pool-procs))))

(defun doom-packages--error-data (package fmt &rest args)
  "The error data `doom-packages--error' would signal, as (SYMBOL . DATA)."
  (condition-case err (apply #'doom-packages--error package fmt args) (error err)))

(defun doom-packages--checkout (repo plist finish)
  "Start bringing REPO's checkout to its pin; the steps run as async git jobs.
Calls FINISH with (ok OLD FULL-FETCH-P), OLD being the old HEAD, t if newly
cloned or nil if unchanged, or with (error ERR . LAST-FAILURE)."
  (let* ((dir (doom-packages--repos-dir repo))
         (pin (plist-get plist :pin))
         (package (car (plist-get plist :packages)))
         (remote (plist-get plist :remote))
         (head (doom-packages--head dir))
         full)
    (cl-labels
        ((ok (value) (funcall finish (list 'ok value full)))
         (fail (err &optional output)
           ;; Never leave a half-made clone behind; later syncs would trust it.
           (unless head (ignore-errors (delete-directory dir t)))
           (funcall finish (cons 'error (cons err output))))
         ;; Sentinels swallow errors, which would leave the pool waiting forever: route them to FAIL.
         (guarded (fn)
           (lambda (result)
             (condition-case err (funcall fn result) (error (fail err)))))
         (git! (args next)
           (doom-packages--git-async
            dir args
            (guarded
             (lambda (result)
               (if (zerop (car result))
                   (funcall next)
                 (fail (doom-packages--error-data package "git %s failed" (car args))
                       (format "$ git %s\n%s" (string-join args " ") (cdr result))))))))
         (verify ()
           (let ((actual (doom-packages--head dir)))
             (if (equal actual pin)
                 (ok (or head t))
               (fail (doom-packages--error-data
                      package "repos/%s is at %s after checkout, not its pin %s" repo actual pin)))))
         (full-fetch ()
           (setq full t)
           (git! (list "fetch" doom-packages--quiet doom-packages--remote)
                 (lambda ()
                   (git! (list "checkout" doom-packages--quiet "--detach" pin) #'verify))))
         (shallow ()
           (doom-packages--git-async
            dir (list "fetch" doom-packages--quiet "--depth" "1" "--no-tags" doom-packages--remote pin)
            (guarded
             (lambda (fetched)
               (if (not (zerop (car fetched)))
                   (full-fetch)
                 (doom-packages--git-async
                  dir (list "checkout" doom-packages--quiet "--detach" "FETCH_HEAD")
                  (guarded
                   (lambda (checked) (if (zerop (car checked)) (verify) (full-fetch)))))))))))
      (if (equal head pin)
          (ok nil)
        (condition-case err
            (progn
              (unless head
                (when (file-exists-p dir) (delete-directory dir t))
                (make-directory dir t))
              (cond (head (git! (list "remote" "set-url" doom-packages--remote remote) #'shallow))
                    (t (git! (list "init" doom-packages--quiet)
                             (lambda ()
                               (git! (list "remote" "add" doom-packages--remote remote) #'shallow))))))
          (error (fail err)))))))


;;; ** Files, dependencies and build

(defun doom-packages--glob (dir patterns)
  (let ((default-directory (file-name-as-directory dir)))
    (cl-loop for pattern in patterns
             append (cl-remove-if (lambda (f) (string-prefix-p "." (file-name-nondirectory f)))
                                  (file-expand-wildcards pattern)))))

(defun doom-packages--dir-files (dir relative)
  "All files under DIR (but not .git) as (SOURCE . DEST), DEST starting with RELATIVE."
  (cl-loop for file in (directory-files-recursively dir "" nil
                                                    (lambda (d) (not (equal (file-name-nondirectory (directory-file-name d)) ".git"))))
           collect (cons file (file-name-concat relative (file-relative-name file dir)))))

(defun doom-packages--files (package)
  "The files PACKAGE's recipe selects, as ((SOURCE . DEST) ...), DEST relative to its build dir."
  (let* ((recipe (doom-package-recipe package))
         (repo-dir (file-name-as-directory
                    (doom-packages--repos-dir (doom-package-recipe-repo package))))
         includes excludes files)
    (cl-labels ((walk (items)
                  (dolist (item items)
                    (cond ((eq item :defaults) (walk doom-packages--default-files))
                          ((stringp item) (push item includes))
                          ((eq (car-safe item) :exclude)
                           (setq excludes (append excludes (cdr item))))))))
      (walk (plist-get recipe :files)))
    (let ((excluded (doom-packages--glob repo-dir excludes)))
      (dolist (path (cl-remove-duplicates (doom-packages--glob repo-dir (nreverse includes))
                                          :test #'equal))
        (unless (member path excluded)
          (let ((source (expand-file-name path repo-dir))
                (dest (file-name-nondirectory path)))
            (dolist (entry (if (file-directory-p source)
                               (doom-packages--dir-files source dest)
                             (list (cons source dest))))
              (when-let* ((clash (rassoc (cdr entry) files)))
                (unless (equal (car clash) (car entry))
                  (doom-packages--error package "files %s and %s both land at %s"
                                        (file-relative-name (car clash) repo-dir)
                                        (file-relative-name (car entry) repo-dir)
                                        (cdr entry))))
              (push entry files))))))
    (nreverse files)))

(defun doom-packages--main-file (package)
  "PACKAGE's built <package>.el, if it has been built."
  (let ((built (file-name-concat (doom-packages--build-dir package) (format "%s.el" package))))
    (and (file-exists-p built) built)))

(defun doom-packages--main-file-source (package files)
  "The checkout file that becomes PACKAGE's <package>.el, among FILES ((SOURCE . DEST) ...)."
  (car (rassoc (format "%s.el" package) files)))

(defun doom-packages--file-requires (file)
  "The Package-Requires of FILE as ((NAME VERSION-LIST) ...)."
  (require 'lisp-mnt)
  (with-temp-buffer
    (insert-file-contents file)
    (lm-package-requires)))

(defun doom-packages--emacs-library-p (library)
  (locate-library (symbol-name library) nil
                  (seq-remove (lambda (dir) (file-in-directory-p dir (doom-packages--dir)))
                              (or (get 'load-path 'initial-value) load-path))))

(defun doom-packages--builtin-version (package)
  (require 'package)
  (require 'finder-inf nil t)
  (when-let* ((entry (assq package (bound-and-true-p package--builtins))))
    (aref (cdr entry) 0)))

(defun doom-packages--check-requirement (package dep version)
  "Stage 2: check PACKAGE's requirement DEP >= VERSION. Return DEP if it is an installed package."
  (let* ((declared (assq dep doom-packages))
         (version (cond ((stringp version) (version-to-list version))
                        (version)
                        ('(0))))
         (want (mapconcat #'number-to-string version ".")))
    (cond
     ((eq dep 'emacs)
      (when (version-list-< (version-to-list emacs-version) version)
        (doom-packages--error package "needs Emacs %s, this is %s" want emacs-version))
      nil)
     ((and declared (plist-get (cdr declared) :disable))
      (doom-packages--error package "depends on %s, which is disabled" dep))
     ((and declared (not (plist-get (cdr declared) :ignore)))
      dep)
     ((or (and declared (plist-get (cdr declared) :built-in))
          (doom-packages--emacs-library-p dep))
      (let ((have (doom-packages--builtin-version dep)))
        (when (and have (version-list-< have version))
          (doom-packages--error package "needs %s %s but Emacs provides %s"
                                dep want (mapconcat #'number-to-string have "."))))
      nil)
     (declared
      (doom-packages--error package "depends on %s, which is ignored and not part of Emacs" dep))
     (t (doom-packages--error package "depends on %s, which is not declared (add a package! for it)"
                              dep)))))

(defun doom-packages--direct-deps (package)
  "Installed packages that PACKAGE's built main file requires."
  (when-let* ((file (doom-packages--main-file package)))
    (let ((installed (doom-packages--installed)))
      (cl-loop for (dep _) in (doom-packages--file-requires file)
               if (memq dep installed) collect dep))))

(defun doom-packages--toposort (packages deps-fn)
  "Order PACKAGES with dependencies first. DEPS-FN maps a package to its dependencies."
  (let (order done stack)
    (cl-labels ((visit (pkg)
                  (cond ((memq pkg done))
                        ((memq pkg stack)
                         (doom-packages--error
                          pkg "dependency cycle: %s"
                          (mapconcat #'symbol-name (append (memq pkg (reverse stack)) (list pkg)) " -> ")))
                        (t (push pkg stack)
                           (mapc #'visit (funcall deps-fn pkg))
                           (pop stack)
                           (push pkg done)
                           (push pkg order)))))
      (mapc #'visit packages))
    (nreverse order)))

(defun doom-packages--transitive-deps (package graph)
  (let (seen)
    (cl-labels ((walk (pkg)
                  (dolist (dep (alist-get pkg graph))
                    (unless (memq dep seen)
                      (push dep seen)
                      (walk dep)))))
      (walk package))
    (nreverse seen)))

(defun doom-packages--plan ()
  "Stage 2: read each installed package's requirements from its files and check them.
Returns ((PACKAGE :files FILES :deps DEPS) ...) in build order."
  (let (info)
    (dolist (package (doom-packages--installed))
      (let* ((files (doom-packages--files package))
             (main (doom-packages--main-file-source package files)))
        (unless main
          (doom-packages--error package "its recipe selects no %s.el" package))
        (let (deps)
          (dolist (req (doom-packages--file-requires main))
            (when-let* ((dep (doom-packages--check-requirement package (car req) (cadr req))))
              (cl-pushnew dep deps)))
          (push (list package :files files :deps (nreverse deps)) info))))
    (setq info (nreverse info))
    (mapcar (lambda (package) (assq package info))
            (doom-packages--toposort (mapcar #'car info)
                                     (lambda (pkg) (plist-get (cdr (assq pkg info)) :deps))))))

(defun doom-packages--link-files (build-dir files)
  (dolist (file files)
    (let ((dest (expand-file-name (cdr file) build-dir)))
      (make-directory (file-name-directory dest) t)
      (make-symbolic-link (car file) dest))))

(defconst doom-packages--build-jobs (max 1 (min 8 (num-processors)))
  "How many packages `doom-packages-ensure' byte-compiles at once.")

(defun doom-packages--compile-async (package load-dirs finish)
  "Start byte-compiling PACKAGE's build dir in a clean child Emacs.
Calls FINISH with (STATUS . OUTPUT) from the sentinel."
  (let* ((dir (doom-packages--build-dir package))
         (form `(progn
                  (setq load-path (append ',load-dirs load-path)
                        native-comp-jit-compilation nil)
                  (let (failed)
                    (dolist (file (directory-files-recursively ,dir "\\.el\\'"))
                      (unless (condition-case err
                                  (byte-compile-file file)
                                (error (princ (format "Error: %S\n" err)) nil))
                        (push file failed)
                        (princ (format "%s%s\n" ,doom-packages--failed-marker file))))
                    (kill-emacs (if failed 1 0)))))
         (print-length nil)
         (print-level nil)
         (buf (generate-new-buffer " *doom-compile*")))
    (push (make-process
           :name "doom-compile" :buffer buf :noquery t :connection-type 'pipe
           :command (list (expand-file-name invocation-name invocation-directory)
                          "--batch" "-Q" "--eval" (prin1-to-string form))
           :sentinel (lambda (proc _event)
                       (unless (process-live-p proc)
                         (let ((output (with-current-buffer buf (buffer-string))))
                           (kill-buffer buf)
                           (funcall finish (cons (process-exit-status proc) output))))))
          doom-packages--pool-procs)))

(defun doom-packages--compile-failures (package status output)
  "The files a compile child reported as failed (all of PACKAGE if it died silently)."
  (doom-log "packages:compile: %s\n%s" package output)
  (let (failed)
    (dolist (line (split-string output "\n" t))
      (when (string-prefix-p doom-packages--failed-marker line)
        (push (substring line (length doom-packages--failed-marker)) failed)))
    ;; The child died before reporting (e.g. it could not start): count the whole package.
    (when (and (not failed) (not (eql status 0)))
      (push (doom-packages--build-dir package) failed))
    (nreverse failed)))

(defun doom-packages--report-compile (package failed output)
  (let ((dir (doom-packages--build-dir package)))
    (print! (error "%s: failed to byte-compile %d file(s)") package (length failed))
    (print-group!
      (dolist (file failed)
        (print! (item "%s") (file-relative-name file dir)))
      (dolist (line (seq-take (seq-filter (lambda (l) (string-match-p "[Ee]rror" l))
                                          (split-string output "\n" t))
                              8))
        (print! "%s" line)))))

(define-advice loaddefs-generate--parse-file (:around (fn &rest args) inhibit-emacs-lisp-mode)
  "Don't run `emacs-lisp-mode-hook' while scraping files.
Some packages add hooks to it from their autoloads that load their dependencies."
  (let (emacs-lisp-mode-hook)
    (apply fn args)))

(defvar autoload-compute-prefixes)  ; from loaddefs-gen, required lazily

(defun doom-packages--generate-autoloads (package)
  "Write <package>-autoloads.el from the top-level .el files in PACKAGE's build dir."
  (require 'loaddefs-gen)
  ;; loaddefs-gen loads the file to expand autoloaded macros (transient-define-prefix); it needs the build dir on `load-path'
  ;; and readable .el.gz sources (Nix Emacs), else the form is copied verbatim and startup hits a void function.
  (require 'jka-compr)
  (auto-compression-mode 1)
  (let ((autoload-compute-prefixes nil)
        (load-path (cons (directory-file-name (doom-packages--build-dir package)) load-path)))
    (quiet! (loaddefs-generate (doom-packages--build-dir package)
                               (doom-packages--autoloads-file package)))))

(defun doom-packages--build-start (package files load-dirs recipe finish)
  "Recreate PACKAGE's build dir from FILES and start compiling it.
Calls FINISH with (STATUS . OUTPUT), or (0 . \"\") if the recipe has no :compile."
  (let ((dir (doom-packages--build-dir package)))
    (delete-directory dir t)
    (make-directory dir t)
    (doom-packages--link-files dir files)
    (if (plist-get recipe :compile)
        (doom-packages--compile-async package (cons dir load-dirs) finish)
      (funcall finish (cons 0 "")))))

(defun doom-packages--build-finish (package status output)
  "Second half of a build, in the parent: write PACKAGE's autoloads.
Returns (:failed FILES :output OUTPUT :autoloads-error MESSAGE-OR-NIL), FILES being
the files that failed to compile or generate."
  (let ((failed (doom-packages--compile-failures package status output))
        autoloads-error)
    (condition-case-unless-debug err
        (doom-packages--generate-autoloads package)
      (error
       (setq autoloads-error (error-message-string err))
       (push (doom-packages--autoloads-file package) failed)))
    (list :failed failed :output output :autoloads-error autoloads-error)))

(defun doom-packages--report-build (package result)
  "Print what happened while building PACKAGE, from `doom-packages--build-finish'."
  (let* ((failed (plist-get result :failed))
         (compile-failed (if (plist-get result :autoloads-error) (cdr failed) failed)))
    (when compile-failed
      (doom-packages--report-compile package compile-failed (plist-get result :output)))
    (when-let* ((msg (plist-get result :autoloads-error)))
      (print! (error "%s: failed to generate autoloads: %s") package msg))))


;;; ** State

(defun doom-packages--read-state ()
  (ignore-errors
    (with-temp-buffer
      (insert-file-contents (file-name-concat (doom-packages-build-root) doom-packages--state-file))
      (read (current-buffer)))))

(defun doom-packages--write-state (state)
  (make-directory (doom-packages-build-root) t)
  (with-temp-file (file-name-concat (doom-packages-build-root) doom-packages--state-file)
    (let ((print-length nil) (print-level nil))
      (insert ";; -*- lisp-data -*-\n")
      (prin1 state (current-buffer))
      (insert "\n"))))

(defun doom-packages--state-entry (package)
  (list package
        :pin (downcase (doom-package-get package :pin))
        :recipe (secure-hash 'sha1 (prin1-to-string (doom-package-recipe package)))
        :emacs emacs-version))


;;
;;; * Public API

;;;###autoload
(defun doom-initialize-packages (&optional force-p)
  "Process all packages, if they haven't already been.

If FORCE-P is non-nil, do it anyway.

This ensures `doom-packages' is populated and valid, and puts the build dirs of
the installed packages on the `load-path'."
  (when (or force-p (null doom-packages))
    (doom-log "Initializing packages")
    (setq doom-disabled-packages nil
          doom-packages (doom-package-list))
    (doom-packages--check-declarations)
    (dolist (package doom-packages)
      (when (plist-get (cdr package) :disable)
        (cl-pushnew (car package) doom-disabled-packages)))
    (dolist (name (doom-packages--installed))
      (add-to-list 'load-path (directory-file-name (doom-packages--build-dir name))))))

;;;###autoload
(defun doom-package-get (package &optional prop nil-value)
  "Returns PACKAGE's `package!' recipe from `doom-packages'."
  (let ((plist (cdr (assq package doom-packages))))
    (if prop
        (if (plist-member plist prop)
            (plist-get plist prop)
          nil-value)
      plist)))

;;;###autoload
(defun doom-package-set (package prop value)
  "Set PROPERTY in PACKAGE's recipe to VALUE."
  (setf (alist-get package doom-packages)
        (plist-put (alist-get package doom-packages)
                   prop value)))

;;;###autoload
(defun doom-package-recipe (package &optional prop nil-value)
  "Return PACKAGE's recipe with defaults filled in, or nil if it has none."
  (let ((plist (when-let* ((recipe (doom-package-get package :recipe)))
                 (doom-packages--normalize-recipe recipe))))
    (if prop
        (if (plist-member plist prop)
            (plist-get plist prop)
          nil-value)
      plist)))

;;;###autoload
(defun doom-package-recipe-repo (package)
  "Return the name of the repo dir PACKAGE is cloned into."
  (if-let* ((repo (doom-package-recipe package :repo)))
      (file-name-nondirectory repo)
    (symbol-name package)))

;;;###autoload
(defun doom-package-dependencies (package &optional recursive _noerror)
  "Return the installed packages PACKAGE depends on, read from its built files.

If RECURSIVE is `tree', return a tree of dependencies.
If RECURSIVE is t, return all of them, flattened.
If RECURSIVE is nil, only return PACKAGE's immediate dependencies."
  (cl-check-type package symbol)
  (let ((deps (doom-packages--direct-deps package)))
    (pcase recursive
      (`tree (mapcar (lambda (dep) (cons dep (doom-package-dependencies dep 'tree))) deps))
      (`t (delete-dups (cl-loop for dep in deps
                                append (cons dep (doom-package-dependencies dep t)))))
      (_ deps))))

;;; Predicate functions
;;;###autoload
(defun doom-package-built-in-p (package)
  "Return non-nil if PACKAGE (a symbol) was declared `:built-in'."
  (and (doom-package-get package :built-in) t))

;;;###autoload
(defun doom-package-installed-p (package)
  "Return non-nil if PACKAGE (a symbol) is installed (has been built)."
  (and (not (doom-package-get package :ignore))
       (not (doom-package-get package :disable))
       (file-directory-p (doom-packages--build-dir package))))

;;;###autoload
(defun doom-package-backend (package)
  "Return \\='installed, \\='builtin or nil, depending on how PACKAGE is provided."
  (cond ((doom-package-installed-p package) 'installed)
        ((or (doom-package-built-in-p package)
             (assq package (bound-and-true-p package--builtins)))
         'builtin)))

;;; ** Package getters

(defun doom-packages--map-package-forms (fn &optional skip-unreadable)
  "Call FN with (FORM BEG END) for each `package!' form in the current buffer.
Forms in comments and strings are skipped. A form that can't be read signals,
unless SKIP-UNREADABLE, which resumes scanning just after its start."
  (with-syntax-table emacs-lisp-mode-syntax-table
    (goto-char (point-min))
    (while (search-forward "(package!" nil t)
      (let ((ppss (save-excursion (syntax-ppss))))
        (unless (or (nth 3 ppss) (nth 4 ppss))
          (goto-char (match-beginning 0))
          (let* ((beg (point))
                 (form (if skip-unreadable
                           (condition-case nil (read (current-buffer))
                             (error (goto-char (1+ beg)) nil))
                         (read (current-buffer)))))
            (when form (funcall fn form beg (point)))))))))

(defun doom-packages--read (file &optional noeval noerror)
  (condition-case-unless-debug e
      (with-temp-buffer ; prevent buffer-local state from propagating
        (if (not noeval)
            (load file noerror 'nomessage 'nosuffix)
          (when (file-exists-p file)
            (insert-file-contents file)
            ;; Scrape `package!' blocks from FILE for a comprehensive listing of
            ;; packages used by this module. Unreadable forms must error out.
            (doom-packages--map-package-forms
             (lambda (form _beg _end)
               (cl-destructuring-bind (_ name . plist) form
                 (push (cons
                        name (plist-put
                              plist :modules
                              (list (doom-module-context-key doom-module-context))))
                       doom-packages)))))))
    (user-error
     (user-error "%s" (error-message-string e)))
    (error
     (signal 'doom-package-error
             (list (doom-module-context-key doom-module-context)
                   file e)))))

;;;###autoload
(defun doom-package-list (&optional module-list)
  "Retrieve a list of explicitly declared packages from MODULE-LIST.

If MODULE-LIST is omitted, read enabled module list in configdepth order (see
`doom-module-set'). Otherwise, MODULE-LIST may be any symbol (or t) to mean read
all modules, including :doom and :user. MODULE-LIST may also be a list of module
keys."
  (let ((module-list (cond ((null module-list) (doom-module-list))
                           ((symbolp module-list) (doom-module-list 'all))
                           (module-list)))
        doom-disabled-packages
        doom-packages)
    (letf! (defun read-packages (key)
             (with-doom-module key
               (when-let* ((file (or (doom-module-expand-path
                                      key doom-module-packages-file)
                                     (doom-module-locate-path
                                      key doom-module-packages-file))))
                 (doom-packages--read file nil 'noerror))))
      (with-doom-context 'package
        (let ((user? (assq :user module-list)))
          (when user?
            ;; We load the private packages file twice to populate
            ;; `doom-disabled-packages' disabled packages are seen ASAP...
            (let (doom-packages)
              (read-packages (cons :user nil))))
          (mapc #'read-packages module-list)
          ;; ...Then again to ensure privately overriden packages are properly
          ;; overwritten.
          (if user? (read-packages (cons :user nil)))
          (nreverse doom-packages))))))


;;;###autoload
(defun doom-package-homepage (package)
  "Return the url to PACKAGE's homepage (usually a repo)."
  (doom-initialize-packages)
  (or (get package 'homepage)
      (put package 'homepage
           (or (when-let* ((repo (doom-package-recipe package :repo)))
                 (doom-packages--host-url
                  (doom-packages--known-host (doom-package-recipe package :host))
                  :web repo))
               (when-let* ((location (locate-library (symbol-name package))))
                 (with-temp-buffer
                   (if (string-match-p "\\.gz$" location)
                       (jka-compr-insert-file-contents location)
                     (insert-file-contents (concat (file-name-sans-extension location) ".el")
                                           nil 0 4096))
                   (let ((case-fold-search t))
                     (when (re-search-forward " \\(?:url\\|homepage\\|website\\): \\(http[^\n]+\\)\n" nil t)
                       (match-string-no-properties 1)))))
               (user-error "Can't get homepage for %S package" package)))))


;;
;;; * CLI API

(defun doom-packages--require-git ()
  (unless (executable-find "git")
    (user-error "Git isn't present on your system. Cannot proceed.")))

(defun doom-packages--abbrev (commit)
  (substring commit 0 7))

;;;###autoload
(defun doom-packages-active-install-p ()
  "Non-nil if `doom-emacs-dir' is the directory a plain `emacs' loads Doom from.
Mirrors Emacs's startup choice: ~/.emacs.d if it exists, else $XDG_CONFIG_HOME/emacs."
  (let* ((legacy (expand-file-name "~/.emacs.d/"))
         (xdg (expand-file-name "emacs/" (or (getenv "XDG_CONFIG_HOME") "~/.config")))
         (active (if (file-exists-p legacy) legacy xdg)))
    (and (file-exists-p active)
         (file-equal-p doom-emacs-dir active))))

;;;###autoload
(defun doom-packages-update ()
  "Bring every package's repo to its pin, cloning what is missing.
Returns the names of the repos that were cloned or moved."
  (doom-initialize-packages)
  (doom-packages--check-declarations)
  (doom-packages--require-git)
  (let* ((repos (doom-packages--repos))
         (total (length repos))
         moved)
    (setq doom-packages--full-fetches nil
          doom-packages--last-failure nil)
    (if (not (file-directory-p (doom-packages--repos-dir)))
        (print! (start "Cloning %d repos at their pins (this may take a while)...") total)
      (print! (start "Checking %d repos are at their pins..." total)))
    (print-group!
     ;; Jobs run concurrently; results are reported in repo order, so the first
     ;; failure in that order is the one signaled, as with a serial run.
     (let ((results (doom-packages--run-pool
                     repos (lambda (repo finish)
                             (doom-packages--checkout (car repo) (cdr repo) finish))
                     :stop (lambda (result) (eq (car result) 'error))
                     :cleanup (lambda (repo)
                                (let ((dir (doom-packages--repos-dir (car repo))))
                                  (unless (doom-packages--head dir)
                                    (ignore-errors (delete-directory dir t))))))))
       (pcase-dolist (`((,repo . ,plist) . ,result) results)
         (pcase result
           (`(error ,err . ,output)
            (setq doom-packages--last-failure output)
            (signal (car err) (cdr err)))
           (`(ok ,old ,full)
            (when full (cl-pushnew repo doom-packages--full-fetches :test #'equal))
            (when old
              (push repo moved)
              (print! (item "%s: %s%s") repo
                      (if (stringp old) (concat (doom-packages--abbrev old) " -> ") "pinned to ")
                      (doom-packages--abbrev (plist-get plist :pin))))))))
     (when doom-packages--full-fetches
       (print! (warn "%d repo(s) needed a full fetch: %s")
               (length doom-packages--full-fetches)
               (string-join (reverse doom-packages--full-fetches) ", "))))
    (nreverse moved)))

(defun doom-packages--needs-build-p (package state info built force-p)
  (or force-p
      (not (file-directory-p (doom-packages--build-dir package)))
      (not (equal (cdr (assq package state)) (cdr (doom-packages--state-entry package))))
      (cl-some (lambda (dep) (memq dep built)) (plist-get (cdr info) :deps))))

;;;###autoload
(defun doom-packages-ensure (&optional force-p)
  "Check every repo out at its pin, then (re)build the packages that need it.

A package is rebuilt when its pin, recipe or the Emacs version changed, when a
dependency was rebuilt, or when FORCE-P is non-nil. Returns the packages that
failed to byte-compile."
  (doom-packages-update)
  (let* ((plan (doom-packages--plan))
         (graph (mapcar (lambda (info) (cons (car info) (plist-get (cdr info) :deps))) plan))
         (state (doom-packages--read-state))
         ;; Decided up front, in build order: a rebuilt dependency does not depend on how its build went.
         (todo (let (built)
                 (dolist (info plan)
                   (when (doom-packages--needs-build-p (car info) state info built force-p)
                     (push (car info) built)))
                 (nreverse built)))
         ;; No entry until a build finishes, so an interrupted one is redone by the next sync.
         (new-state (seq-filter (lambda (entry)
                                  (and (assq (car entry) graph) (not (memq (car entry) todo))))
                                state))
         (pending (copy-sequence todo))
         outcomes failed)
    (setq doom-packages--last-build-order nil)
    (when todo
      (doom-packages--write-state new-state))
    (unwind-protect
        (doom-packages--run-pool
         (seq-filter (lambda (info) (memq (car info) todo)) plan)
         (lambda (info finish)
           (let ((package (car info)))
             (print! (start "Building %s...") package)
             (doom-packages--build-start
              package (plist-get (cdr info) :files)
              (mapcar #'doom-packages--build-dir
                      (doom-packages--transitive-deps package graph))
              (doom-package-recipe package)
              finish)))
         :limit doom-packages--build-jobs
         ;; A package starts once every dependency that is being rebuilt has finished.
         :ready (lambda (info)
                  (not (cl-some (lambda (dep) (memq dep pending)) (plist-get (cdr info) :deps))))
         ;; Autoloads are written here, in the parent, before dependents are released.
         :on-done (lambda (info done)
                    (let ((result (doom-packages--build-finish (car info) (car done) (cdr done))))
                      (push (cons (car info) result) outcomes)
                      (doom-packages--report-build (car info) result)
                      (setq pending (delq (car info) pending))
                      result)))
      ;; Runs after an error too: record the packages that did finish.
      (dolist (package (seq-filter (lambda (p) (assq p outcomes)) todo))
        (let ((result (cdr (assq package outcomes))))
          (push package doom-packages--last-build-order)
          (if (plist-get result :failed)
              (push package failed)
            (push (doom-packages--state-entry package) new-state))))
      (setq doom-packages--last-build-order (nreverse doom-packages--last-build-order))
      (doom-packages--write-state new-state))
    (if todo
        (print! (success "Built %d package(s)") (length todo))
      (print! (item "No packages need attention")))
    (nreverse failed)))

(defun doom-packages--stale-dirs ()
  "Dirs under `doom-packages--dir' that the declared packages no longer use.
Returns (:repos DIRS :builds DIRS)."
  (let* ((used-repos (mapcar #'car (doom-packages--repos)))
         (used-builds (mapcar #'symbol-name (doom-packages--installed)))
         (root (directory-file-name (doom-packages-build-root)))
         (list-dirs (lambda (dir &optional keep)
                      (when (file-directory-p dir)
                        (seq-filter (lambda (path)
                                      (and (file-directory-p path)
                                           (not (member (file-name-nondirectory path) keep))))
                                    (directory-files dir t "\\`[^.]"))))))
    (list :repos (funcall list-dirs (doom-packages--repos-dir) used-repos)
          :builds (append
                   (funcall list-dirs root used-builds)
                   ;; Byte-code from other Emacs versions is unusable.
                   (seq-remove (lambda (path) (file-equal-p path root))
                               (seq-filter (lambda (path) (string-prefix-p "build-" (file-name-nondirectory path)))
                                           (funcall list-dirs (doom-packages--dir))))))))

;;;###autoload
(defun doom-packages-gc (&optional norepos-p nobuilds-p)
  "Delete the repos and build dirs the declared packages don't use.
Includes build dirs of other Emacs versions. Returns the number of dirs deleted."
  (doom-initialize-packages)
  (let* ((stale (doom-packages--stale-dirs))
         (dirs (append (unless norepos-p (plist-get stale :repos))
                       (unless nobuilds-p (plist-get stale :builds))))
         (base (doom-packages--dir)))
    (dolist (dir dirs)
      (delete-directory dir t)
      (print! (success "Purged %s") (file-relative-name dir base)))
    (when dirs
      (doom-packages--write-state
       (seq-filter (lambda (entry) (file-directory-p (doom-packages--build-dir (car entry))))
                   (doom-packages--read-state))))
    (length dirs)))

;; Unbound in builds without native compilation, such as CI's.
(defvar comp-native-version-dir)

;;;###autoload
(defun doom-packages-gc-eln ()
  "Delete native bytecode directories of other Emacs versions; return how many."
  (if-let* ((dirs
             (cl-delete (expand-file-name comp-native-version-dir doom-packages--eln-output-path)
                        (when (file-directory-p doom-packages--eln-output-path)
                          (directory-files doom-packages--eln-output-path t "^[^.]" t))
                        :test #'file-equal-p)))
      (progn
        (print! (start "Purging old native bytecode..."))
        (print-group!
          (dolist (dir dirs)
            (print! (item "Deleting %S") (relpath dir doom-packages--eln-output-path))
            (delete-directory dir 'recursive))
          (print! (success "Purged %d directory(ies)" (length dirs))))
        (length dirs))
    (print! (item "No ELN directories to purge"))
    0))

;;
;;; * Module DSL

;;;###autoload
(cl-defmacro package!
    (name &rest plist &key built-in recipe _ignore _pin _disable)
  "Declares a package and how to install it (if applicable).

This macro is declarative and does not load nor install packages. It is used to
populate `doom-packages' with metadata about the packages Doom needs to keep
track of.

Only use this macro in a module's packages.el file.

Accepts the following properties:

 :recipe RECIPE
   Where the package comes from and which of its files to build. Every
   installed package needs one. A plist with these keys:
     :host    `github' (the default) or `codeberg'.
     :repo    \"owner/name\". Required.
     :files   Globs, relative to the repo root, that land in the build dir under
              their basename. `:defaults' stands for the default set and
              (:exclude GLOB...) removes files. A directory is linked file by
              file. Defaults to `doom-packages--default-files'.
     :compile nil to skip byte-compiling this package.
     :branch  The branch `doom bump' follows; the pin still decides what is
              checked out.
   Any other key is an error at sync.
 :pin STR
   The full 40-character commit hash to check the package out at. Required for
   every installed package. Packages that share a repo must share a pin.
 :disable BOOL
   Do not install this package AND disable all of its `use-package!' and
   `after!' blocks.
 :ignore FORM
   Do not install this package.
 :built-in BOOL|'prefer
   Same as :ignore if the package is a built-in Emacs package. This is more to
   inform help commands like `doom/describe-package' that this is a built-in
   package. If set to \\='prefer, the package will not be installed if it is
   already provided by Emacs.

Returns t if package is successfully registered, and nil if it was disabled
elsewhere."
  (declare (indent defun))
  (when (and recipe (keywordp (car-safe recipe)))
    (cl-callf plist-put plist :recipe `(quote ,recipe)))
  ;; :built-in t is basically an alias for :ignore (locate-library NAME)
  (cl-remf plist :built-in)
  `(let* ((name ',name)
          (plist (cdr (assq name doom-packages)))
          (dir (dir!))
          (module (doom-module-from-path dir))
          (built-in? ,built-in))
     (unless (doom-context-p 'package)
       (signal 'doom-module-error
               (list module "package! can only be used in packages.el files")))
     (when (eq built-in? 'prefer)
       (setq built-in? (locate-library (symbol-name name) nil (get 'load-path 'initial-value))))
     (when built-in?
       (cl-callf plist-put plist :ignore t)
       (cl-callf plist-put plist :built-in t))
     ;; Record what module this declaration was found in
     (let ((module-list (plist-get plist :modules)))
       (unless (member module module-list)
         (cl-callf plist-put plist :modules
                   (append module-list
                           (list module)
                           (when (file-in-directory-p dir doom-user-dir)
                             '((:user . modules)))
                           nil))))
     (cl-callf plist-put plist :declared-in ,(macroexpand '(file!)))
     ;; Merge given plist with pre-existing one
     (cl-loop for (key value) on (list ,@plist) by 'cddr
              when (or (eq key :pin) value)
              do (cl-callf plist-put plist key value))
     ;; These are the only side-effects of this macro!
     (setf (alist-get name doom-packages) plist)
     (if (plist-get plist :disable)
         (add-to-list 'doom-disabled-packages name)
       (with-no-warnings
         (cons name plist)))))

(provide 'doom-packages)
;;; doom-packages.el ends here
