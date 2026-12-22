;;; packages-backend-tests.el --- the clone-at-pin package backend -*- lexical-binding: t; -*-

;; Everything runs against temp `file://' git repos created here; no network, no sync.

(require 'ert)
(require 'cl-lib)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(defconst pb-test-root th-root)

(defvar doom-emacs-dir (file-name-as-directory pb-test-root))
(defvar doom-core-dir (expand-file-name "lisp/" pb-test-root))
(defvar doom-user-dir (file-name-as-directory (make-temp-file "pb-user" t)))
(defvar doom-data-dir (file-name-as-directory (make-temp-file "pb-data" t)))
(defvar doom-local-dir (file-name-as-directory (make-temp-file "pb-local" t)))
(defvar doom-module-load-path nil)

(add-hook 'kill-emacs-hook
          (lambda ()
            (delete-directory doom-user-dir t)
            (delete-directory doom-data-dir t)
            (delete-directory doom-local-dir t)))

;; The CLI's output macros are not loaded here.
(unless (fboundp 'print!)
  (defmacro print! (&rest _) nil)
  (defmacro print-group! (&rest body) (macroexp-progn body)))

(th-load-core)
(load (expand-file-name "lisp/lib/files.el" pb-test-root) nil t)
(load (expand-file-name "lisp/lib/process.el" pb-test-root) nil t)
(load (expand-file-name "lisp/doom-modules.el" pb-test-root) nil t)
(load (expand-file-name "lisp/doom-packages.el" pb-test-root) nil t)
(load (expand-file-name "lisp/doom-packages-bump.el" pb-test-root) nil t)
(defun doom-version () "0")
(load (expand-file-name "lisp/doom-profiles.el" pb-test-root) nil t)

(defconst pb-test-packages-file "/fake/modules/packages.el")
(defconst pb-test-git-env
  '("GIT_CONFIG_GLOBAL=/dev/null" "GIT_CONFIG_NOSYSTEM=1"
    "GIT_AUTHOR_NAME=t" "GIT_AUTHOR_EMAIL=t@example.com"
    "GIT_COMMITTER_NAME=t" "GIT_COMMITTER_EMAIL=t@example.com"))
(defconst pb-test-pin-1 "1111111111111111111111111111111111111111")
(defconst pb-test-pin-2 "2222222222222222222222222222222222222222")
(defconst pb-test-version "1.0")
(defconst pb-test-head "HEAD")
(defconst pb-test-foo-main "foo.el")
(defconst pb-test-pin-error "full 40-character :pin")
(defconst pb-test-data-file "data/b.txt")
(defconst pb-test-shadowed-library "tabulated-list")

(defvar pb-test--root nil "The temp dir of the running test, with a trailing slash.")


;;; Fixtures

(defun pb-test--git (dir &rest args)
  (let ((default-directory (file-name-as-directory dir))
        (process-environment (append pb-test-git-env process-environment)))
    (with-temp-buffer
      (unless (zerop (apply #'call-process "git" nil t nil args))
        (error "git %S failed: %s" args (buffer-string)))
      (string-trim (buffer-string)))))

(defmacro pb-test--with-env (&rest body)
  "Run BODY with the package dir and the remotes redirected into a temp dir."
  (declare (indent 0))
  `(let* ((pb-test--root (file-name-as-directory (make-temp-file "pb-test" t)))
          (doom-packages-dir (concat pb-test--root "pk/"))
          (doom-packages-host-urls
           (list (cons 'github (format "file://%sup/%%s.git" pb-test--root))
                 (cons 'codeberg (format "file://%sup/%%s.git" pb-test--root))))
          (doom-packages nil)
          (doom-disabled-packages nil)
          (doom-packages--full-fetches nil)
          (doom-packages--last-build-order nil))
     (unwind-protect (progn ,@body)
       (delete-directory pb-test--root t))))

(defun pb-test--upstream-dir (repo)
  (concat pb-test--root "up/" repo ".git/"))

(defun pb-test--commit (repo files)
  "Commit FILES ((PATH . TEXT) ...) to the upstream REPO and return the new HEAD."
  (let ((dir (pb-test--upstream-dir repo)))
    (unless (file-directory-p (concat dir ".git"))
      (make-directory dir t)
      (pb-test--git dir "init" "--quiet"))
    (pcase-dolist (`(,path . ,text) files)
      (let ((file (expand-file-name path dir)))
        (make-directory (file-name-directory file) t)
        (with-temp-file file (insert text))))
    (pb-test--git dir "add" "-A")
    (pb-test--git dir "commit" "--quiet" "-m" "x")
    (pb-test--git dir "rev-parse" pb-test-head)))

(defun pb-test--lib (name &optional requires body)
  "FILES for a repo whose main file is NAME.el, requiring REQUIRES ((DEP \"V\") ...)."
  (list (cons (format "%s.el" name)
              (format ";;; %1$s.el --- test -*- lexical-binding: t -*-\n;; Package-Requires: %2$s\n;;; Code:\n;;;###autoload\n(defun %1$s-hello () 1)\n%3$s(provide '%1$s)\n"
                      name (prin1-to-string (cons '(emacs "28.1")
                                                                (mapcar (lambda (r) (if (consp r) r (list r pb-test-version)))
                                                                        requires))) (or body "")))))

(defun pb-test--decl (name pin &optional recipe plist)
  "A `doom-packages' entry for NAME at PIN; RECIPE and PLIST add to the defaults."
  `(,name :pin ,pin
          :recipe ,(append recipe (list :host 'github :repo (format "o/%s" name)))
          :declared-in ,pb-test-packages-file
          ,@plist))

(defun pb-test--package (name &optional requires recipe)
  "Create upstream o/NAME and return its declaration."
  (pb-test--decl name (pb-test--commit (format "o/%s" name) (pb-test--lib name requires)) recipe))

(defun pb-test--head (repo)
  (pb-test--git (doom-packages--repos-dir repo) "rev-parse" pb-test-head))

(defun pb-test--error (thunk)
  "Call THUNK, which must signal a `doom-package-error', and return its message."
  (error-message-string (should-error (funcall thunk) :type 'doom-package-error)))

(defun pb-test--listing (package)
  "Files in PACKAGE's build dir, relative to it, without byte-code or autoloads."
  (let ((dir (doom-packages--build-dir package)))
    (sort (cl-loop for file in (directory-files-recursively dir "")
                   for rel = (file-relative-name file dir)
                   unless (string-match-p "\\.elc\\'\\|-autoloads\\.el\\'" rel)
                   collect rel)
          #'string<)))


;;; Checkout, pins and incremental rebuilds

(ert-deftest pb-test-checkout-at-pin-and-incremental-rebuild ()
  (pb-test--with-env
    (let* ((c (pb-test--package 'c))
           (b (pb-test--package 'b '(a)))
           (a (pb-test--package 'a)))
      (setq doom-packages (list c b a))
      (should-not (doom-packages-ensure))
      (dolist (decl (list a b c))
        (should (equal (pb-test--head (symbol-name (car decl))) (plist-get (cdr decl) :pin))))
      (should-not doom-packages--full-fetches)
      (should (= 1 (string-to-number (pb-test--git (doom-packages--repos-dir "a") "rev-list" "--count" pb-test-head))))
      (should (file-exists-p (expand-file-name "a.elc" (doom-packages--build-dir 'a))))
      (should (equal (sort (copy-sequence doom-packages--last-build-order) #'string<) '(a b c)))
      ;; Nothing changed: nothing is rebuilt.
      (doom-packages-ensure)
      (should-not doom-packages--last-build-order)
      ;; Moving a's pin moves its checkout and rebuilds a and b, but not c.
      (let ((new (pb-test--commit "o/a" '(("a.el" . ";;; a.el --- new -*- lexical-binding: t -*-\n;; Package-Requires: ((emacs \"28.1\"))\n;;; Code:\n(provide 'a)\n")))))
        (setf (plist-get (cdr (assq 'a doom-packages)) :pin) new)
        (doom-packages-ensure)
        (should (equal (pb-test--head "a") new))
        (should (equal doom-packages--last-build-order '(a b)))))))

(ert-deftest pb-test-falls-back-to-a-full-fetch ()
  (pb-test--with-env
    (let ((a (pb-test--package 'a))
          (git-async (symbol-function 'doom-packages--git-async)))
      (setq doom-packages (list a))
      (cl-letf (((symbol-function 'doom-packages--git-async)
                 (lambda (dir args callback)
                   (if (member "--depth" args)
                       (funcall callback (cons 128 "shallow fetch refused"))
                     (funcall git-async dir args callback)))))
        (doom-packages-ensure))
      (should (equal doom-packages--full-fetches '("a")))
      (should (equal (pb-test--head "a") (plist-get (cdr a) :pin))))))


(ert-deftest pb-test-fetch-runs-with-low-speed-limit-in-env ()
  (pb-test--with-env
    (let* ((pin (pb-test--commit "o/a" (pb-test--lib 'a)))
           (orig (symbol-function 'make-process))
           envs)
      (setq doom-packages (list (pb-test--decl 'a pin)))
      (cl-letf (((symbol-function 'make-process)
                 (lambda (&rest args)
                   (when (member "fetch" (plist-get args :command))
                     (push process-environment envs))
                   (apply orig args))))
        (doom-packages-ensure))
      (should envs)
      (should (member "GIT_HTTP_LOW_SPEED_LIMIT=1" (car envs)))
      (should (member "GIT_HTTP_LOW_SPEED_TIME=30" (car envs))))))


;;; Job pool and parallel checkout

(defun pb-test--spawn (finish seconds value)
  "Start a process that sleeps SECONDS under the pool; FINISH gets VALUE when it exits."
  (let ((proc (make-process
               :name "pb-test-job" :noquery t :connection-type 'pipe
               :command (list "sh" "-c" (format "sleep %s" seconds))
               :sentinel (lambda (p _event)
                           (unless (process-live-p p)
                             (funcall finish value))))))
    (push proc doom-packages--pool-procs)
    proc))

(defun pb-test--signal-message (thunk)
  "The message of the error THUNK signals."
  (error-message-string (should-error (funcall thunk) :type 'error)))

(ert-deftest pb-test-pool-results-in-job-order ()
  (let (finished)
    (should (equal (doom-packages--run-pool
                    '(0 1 2 3 4)
                    (lambda (i finish)
                      (pb-test--spawn (lambda (v) (push v finished) (funcall finish v))
                                      (* 0.05 (- 5 i)) (* 10 i))))
                   '((0 . 0) (1 . 10) (2 . 20) (3 . 30) (4 . 40))))
    ;; The slowest job is first in the input, so it finishes last.
    (should (equal (reverse finished) '(40 30 20 10 0)))))

(ert-deftest pb-test-pool-respects-limit ()
  (let ((active 0) (peak 0))
    (let ((results (doom-packages--run-pool
                    '(1 2 3 4 5 6)
                    (lambda (job finish)
                      (cl-incf active)
                      (setq peak (max peak active))
                      (pb-test--spawn (lambda (v) (cl-decf active) (funcall finish v)) 0.05 job))
                    :limit 2)))
      (should (= 6 (length results)))
      (should (= 2 peak)))))

(ert-deftest pb-test-pool-ready-gate ()
  (let ((events nil) (a-done nil))
    (doom-packages--run-pool
     '(a b c)
     (lambda (job finish)
       (push (cons 'start job) events)
       (pb-test--spawn finish (if (eq job 'a) 0.2 0.01) job))
     :ready (lambda (job) (or (not (eq job 'c)) a-done))
     :on-done (lambda (job result)
                (push (cons 'done job) events)
                (when (eq job 'a) (setq a-done t))
                result))
    (let ((ordered (reverse events)))
      (should (member '(start . c) ordered))
      (should (< (cl-position '(done . a) ordered :test #'equal)
                 (cl-position '(start . c) ordered :test #'equal))))))

(ert-deftest pb-test-pool-stop-skips-later-jobs ()
  (let (started)
    (should (equal (doom-packages--run-pool
                    '(1 2 3 4 5)
                    (lambda (job finish)
                      (push job started)
                      (pb-test--spawn finish 0.02 (* 10 job)))
                    :limit 1
                    :stop (lambda (result) (= result 20)))
                   '((1 . 10) (2 . 20))))
    (should (equal (reverse started) '(1 2)))))

(ert-deftest pb-test-pool-error-waits-for-running-jobs ()
  (let (started slow slow-done live-at-signal)
    (let ((msg (condition-case err
                   (progn
                     (doom-packages--run-pool
                      '(1 2 3)
                      (lambda (job finish)
                        (push job started)
                        (if (= job 2)
                            (setq slow (pb-test--spawn (lambda (v)
                                                         (setq slow-done t)
                                                         (funcall finish v))
                                                       0.3 job))
                          (pb-test--spawn finish 0.02 job)))
                      :limit 2
                      :on-done (lambda (job result)
                                 (when (= job 1) (error "boom"))
                                 result))
                     nil)
                 (error (setq live-at-signal (and slow (process-live-p slow)))
                        (error-message-string err)))))
      (should (equal msg "boom"))
      (should slow-done)
      (should-not live-at-signal)
      (should (equal (reverse started) '(1 2))))))

(ert-deftest pb-test-pool-watchdog-lost-job ()
  (let ((start (float-time)))
    (should (string-match-p "lost a job"
                            (pb-test--signal-message
                             (lambda () (doom-packages--run-pool '(1) (lambda (_job _finish) nil))))))
    (should (< (- (float-time) start) 5))))

(ert-deftest pb-test-pool-unmet-dependencies ()
  (should (string-match-p "unmet dependencies"
                          (pb-test--signal-message
                           (lambda ()
                             (doom-packages--run-pool
                              '(1)
                              (lambda (_job _finish) (error "started"))
                              :ready (lambda (_job) nil)))))))

(ert-deftest pb-test-checkout-continuation-error-fails-cleanly ()
  (pb-test--with-env
    (let ((x (pb-test--package 'x))
          (calls 0)
          (head (symbol-function 'doom-packages--head)))
      (setq doom-packages (list x))
      (cl-letf (((symbol-function 'doom-packages--head)
                 (lambda (dir)
                   (cl-incf calls)
                   ;; The first call precedes the clone; a later call with a .git is the post-checkout verify.
                   (when (and (> calls 1) (file-directory-p (expand-file-name ".git" dir)))
                     (error "verify exploded"))
                   (funcall head dir))))
        (should (string-match-p
                 "verify exploded"
                 (pb-test--signal-message
                  (lambda () (with-timeout (60 (error "hung")) (doom-packages-update)))))))
      (should (> calls 1))
      (should-not (file-exists-p (doom-packages--repos-dir "x"))))))

(ert-deftest pb-test-update-reports-first-failure-in-repo-order ()
  (pb-test--with-env
    (setq doom-packages
          (list (pb-test--decl 'a "3333333333333333333333333333333333333333")
                (pb-test--decl 'b "4444444444444444444444444444444444444444")))
    (pb-test--commit "o/a" (pb-test--lib 'a))
    (pb-test--commit "o/b" (pb-test--lib 'b))
    (let ((msg (pb-test--signal-message #'doom-packages-update)))
      (should (string-match-p "\\ba\\b" msg)))
    (should (string-match-p "3333" doom-packages--last-failure))
    (should-not (string-match-p "4444" doom-packages--last-failure))))


;;; Stage 1: before any network access

(defun pb-test--stage-1 (bad regexp)
  "The declaration BAD must fail with a message matching REGEXP before anything is fetched."
  (pb-test--with-env
    (let ((good (pb-test--package 'good)))
      (setq doom-packages (list good bad))
      (let ((msg (pb-test--error #'doom-packages-ensure)))
        (should (string-match-p (regexp-quote (symbol-name (car bad))) msg))
        (should (string-match-p (regexp-quote pb-test-packages-file) msg))
        (should (string-match-p regexp msg)))
      (should-not (file-exists-p (doom-packages--repos-dir))))))

(ert-deftest pb-test-unpinned-package-fails-before-fetch ()
  (pb-test--stage-1 (pb-test--decl 'bad nil) pb-test-pin-error))

(ert-deftest pb-test-short-pin-fails-before-fetch ()
  (pb-test--stage-1 (pb-test--decl 'bad "abc1234") pb-test-pin-error))

(ert-deftest pb-test-non-hex-pin-fails-before-fetch ()
  (pb-test--stage-1 (pb-test--decl 'bad (make-string 40 ?g)) pb-test-pin-error))

(ert-deftest pb-test-unknown-recipe-key-fails-before-fetch ()
  (pb-test--stage-1 (pb-test--decl 'bad pb-test-pin-1 '(:build (:not compile))) "unknown recipe key :build"))

(ert-deftest pb-test-missing-repo-fails-before-fetch ()
  (pb-test--stage-1 `(bad :pin ,pb-test-pin-1 :recipe (:host github) :declared-in ,pb-test-packages-file)
                    ":repo must be"))

(ert-deftest pb-test-shared-repo-with-different-pins-fails-before-fetch ()
  (pb-test--stage-1 (pb-test--decl 'bad pb-test-pin-2 '(:repo "o/good")) "different commit"))


(ert-deftest pb-test-host-unknown-host-fails-before-fetch ()
  (pb-test--stage-1 `(bad :pin ,pb-test-pin-1 :recipe (:host gitlab :repo "o/a")
                          :declared-in ,pb-test-packages-file)
                    "unknown recipe :host"))


;;; Recipe hosts and their urls

(defconst pb-test-host-repo "o/a")

(defun pb-test--homepage (name host repo)
  "NAME's `doom-package-homepage' for a recipe on HOST at REPO, with a fresh cache."
  (let ((doom-packages (list (list name :pin pb-test-pin-1 :declared-in pb-test-packages-file
                                   :recipe (list :host host :repo repo)))))
    (put name 'homepage nil)
    (cl-letf (((symbol-function 'doom-initialize-packages) #'ignore))
      (doom-package-homepage name))))

(ert-deftest pb-test-host-recipe-host-defaults-to-github ()
  (should (eq (doom-packages--recipe-host `(:repo ,pb-test-host-repo)) 'github))
  (should (eq (doom-packages--recipe-host `(:host codeberg :repo ,pb-test-host-repo)) 'codeberg)))

(ert-deftest pb-test-host-known-host-falls-back-to-github ()
  (should (eq (doom-packages--known-host nil) 'github))
  (should (eq (doom-packages--known-host 'github) 'github))
  (should (eq (doom-packages--known-host 'codeberg) 'codeberg))
  (should (eq (doom-packages--known-host 'gitlab) 'github)))

(ert-deftest pb-test-host-urls-per-kind ()
  (let ((doom-packages-host-urls nil))
    (should (equal (doom-packages--host-url 'github :web pb-test-host-repo) "https://github.com/o/a"))
    (should (equal (doom-packages--host-url 'github :clone pb-test-host-repo) "https://github.com/o/a.git"))
    (should (equal (doom-packages--host-url 'github :compare pb-test-host-repo "aaa" "bbb")
                   "https://github.com/o/a/compare/aaa...bbb"))
    (should (equal (doom-packages--host-url 'codeberg :web pb-test-host-repo) "https://codeberg.org/o/a"))
    (should (equal (doom-packages--host-url 'codeberg :clone pb-test-host-repo) "https://codeberg.org/o/a.git"))
    (should (equal (doom-packages--host-url 'codeberg :compare pb-test-host-repo "aaa" "bbb")
                   "https://codeberg.org/o/a/compare/aaa...bbb"))))

(ert-deftest pb-test-host-unknown-host-url-is-an-error ()
  (should (string-match-p "unknown recipe :host gitlab"
                          (error-message-string
                           (should-error (doom-packages--host-url 'gitlab :web pb-test-host-repo)
                                         :type 'error)))))

(ert-deftest pb-test-host-urls-override-clone-only ()
  (let ((doom-packages-host-urls '((github . "file:///x/%s.git"))))
    (should (equal (doom-packages--host-url 'github :clone pb-test-host-repo) "file:///x/o/a.git"))
    (should (equal (doom-packages--host-url 'github :web pb-test-host-repo) "https://github.com/o/a"))))

(ert-deftest pb-test-host-homepage-uses-host-table ()
  (should (equal (pb-test--homepage 'pb-test-hp-codeberg 'codeberg "owner/name")
                 "https://codeberg.org/owner/name"))
  (should (equal (pb-test--homepage 'pb-test-hp-github 'github "owner/name")
                 "https://github.com/owner/name")))


;;; Stage 2: after checkout, before any build

(defun pb-test--stage-2 (requires extra-decls regexp)
  "A package `x' requiring REQUIRES must fail with REGEXP once checked out, before any build."
  (pb-test--with-env
    (let ((x (pb-test--package 'x requires)))
      (setq doom-packages (cons x extra-decls))
      (let ((msg (pb-test--error #'doom-packages-ensure)))
        (should (string-match-p "\\bx\\b" msg))
        (should (string-match-p (regexp-quote pb-test-packages-file) msg))
        (should (string-match-p regexp msg)))
      (should (file-directory-p (doom-packages--repos-dir "x")))
      (should-not (file-exists-p (doom-packages-build-root))))))

(ert-deftest pb-test-undeclared-dependency-fails-after-checkout ()
  (pb-test--stage-2 '(ghost) nil "ghost, which is not declared"))

(ert-deftest pb-test-disabled-dependency-fails-after-checkout ()
  (pb-test--stage-2 '(ghost) `((ghost :disable t :declared-in ,pb-test-packages-file))
                    "ghost, which is disabled"))

(ert-deftest pb-test-old-built-in-fails-after-checkout ()
  (pb-test--stage-2 '((transient "99.0"))
                    `((transient :built-in t :ignore t :declared-in ,pb-test-packages-file))
                    "needs transient 99.0 but Emacs provides"))

(ert-deftest pb-test-emacs-libraries-and-built-ins-satisfy-dependencies ()
  (pb-test--with-env
    (let ((x (pb-test--package 'x '((cl-lib "0.5") (nadvice "0.3") (transient "0.1")))))
      (setq doom-packages (list x `(transient :built-in t :ignore t :declared-in ,pb-test-packages-file)))
      (should-not (doom-packages-ensure))
      (should (file-directory-p (doom-packages--build-dir 'x))))))


(ert-deftest pb-test-needs-newer-emacs-fails-after-checkout ()
  (pb-test--with-env
    (let ((x (pb-test--decl 'x (pb-test--commit "o/x" (list (cons "x.el" ";;; x.el --- t -*- lexical-binding: t -*-\n;; Package-Requires: ((emacs \"99.1\"))\n;;; Code:\n(provide 'x)\n"))))))
      (setq doom-packages (list x))
      (should (string-match-p "needs Emacs 99.1" (pb-test--error #'doom-packages-ensure)))
      (should-not (file-exists-p (doom-packages-build-root))))))

(ert-deftest pb-test-ignored-dependency-missing-from-emacs-fails-after-checkout ()
  (pb-test--stage-2 '(ghost) `((ghost :ignore t :declared-in ,pb-test-packages-file))
                    "ghost, which is ignored and not part of Emacs"))

(ert-deftest pb-test-checkout-head-off-pin-fails ()
  (pb-test--with-env
    (let ((pin (pb-test--commit "o/x" (pb-test--lib 'x)))
          (other (make-string 40 ?3)))
      (setq doom-packages (list (pb-test--decl 'x pin)))
      (cl-letf (((symbol-function 'doom-packages--head)
                 (lambda (dir) (and (file-directory-p (file-name-concat dir ".git")) other))))
        (should (string-match-p "not its pin" (pb-test--error #'doom-packages-ensure)))))))


;;; Build order

(ert-deftest pb-test-dependencies-are-built-before-dependents ()
  (pb-test--with-env
    (let* ((c (pb-test--package 'c '(b)))
           (b (pb-test--package 'b '(a)))
           (a (pb-test--package 'a)))
      (setq doom-packages (list c b a))
      (doom-packages-ensure)
      (should (equal doom-packages--last-build-order '(a b c))))))

(ert-deftest pb-test-dependency-cycle-is-an-error ()
  (pb-test--with-env
    (setq doom-packages (list (pb-test--package 'a '(b)) (pb-test--package 'b '(a))))
    (should (string-match-p "dependency cycle: a -> b -> a" (pb-test--error #'doom-packages-ensure)))
    (should-not (file-exists-p (doom-packages-build-root)))))

(ert-deftest pb-test-compile-failure-is-reported-and-retried ()
  (pb-test--with-env
    (let ((x (pb-test--decl 'x (pb-test--commit "o/x" (pb-test--lib 'x nil "(eval-when-compile (error \"boom\"))\n")))))
      (setq doom-packages (list x))
      (should (equal (doom-packages-ensure) '(x)))
      ;; A failed build is not recorded, so the next sync tries it again.
      (doom-packages-ensure)
      (should (equal doom-packages--last-build-order '(x))))))


;;; Build dir layout

(defconst pb-test-files-repo
  `((,pb-test-foo-main . ";;; foo.el --- x -*- lexical-binding: t -*-\n;;; Code:\n(provide 'foo)\n")
    ("foo-test.el" . "(provide 'foo-test)\n")
    ("foo-pkg.el" . "(define-package \"foo\" \"1\" \"x\")\n")
    ("lisp/extra.el" . ";;; extra.el --- x -*- lexical-binding: t -*-\n(provide 'extra)\n")
    ("extensions/foo-ext.el" . ";;; foo-ext.el --- x -*- lexical-binding: t -*-\n(provide 'foo-ext)\n")
    (,pb-test-data-file . "b")
    ("data/icons/a.txt" . "a")
    ("README.md" . "x")))

(defun pb-test--build-foo (recipe)
  "Build package foo from `pb-test-files-repo' with RECIPE and return its sorted listing."
  (let ((pin (pb-test--commit "o/foo" pb-test-files-repo)))
    (setq doom-packages (list (pb-test--decl 'foo pin recipe)))
    (should-not (doom-packages-ensure))
    (pb-test--listing 'foo)))

(ert-deftest pb-test-default-files-drop-tests-and-pkg-files ()
  (pb-test--with-env
    (should (equal (pb-test--build-foo nil) (list "extra.el" pb-test-foo-main)))
    (should (file-exists-p (expand-file-name "foo.elc" (doom-packages--build-dir 'foo))))))

(ert-deftest pb-test-files-globs-defaults-excludes-and-directories ()
  (pb-test--with-env
    (should (equal (pb-test--build-foo
                    '(:files (:defaults "extensions/foo-*.el" "data" (:exclude "lisp/extra.el"))))
                   (list pb-test-data-file "data/icons/a.txt" "foo-ext.el" pb-test-foo-main)))
    (let ((dir (doom-packages--build-dir 'foo)))
      ;; A directory entry is a real directory of file symlinks, so byte-code never lands in the checkout.
      (should-not (file-symlink-p (expand-file-name "data" dir)))
      (should (file-symlink-p (expand-file-name pb-test-data-file dir)))
      (should (file-symlink-p (expand-file-name pb-test-foo-main dir))))
    (should-not (cl-remove-if-not (lambda (f) (string-suffix-p ".elc" f))
                                  (directory-files-recursively (doom-packages--repos-dir "foo") "")))))

(ert-deftest pb-test-explicit-files-select-only-those ()
  (pb-test--with-env
    (should (equal (pb-test--build-foo (list :files (list pb-test-foo-main))) (list pb-test-foo-main)))))

(ert-deftest pb-test-compile-nil-leaves-no-byte-code ()
  (pb-test--with-env
    (pb-test--build-foo '(:compile nil))
    (should-not (directory-files-recursively (doom-packages--build-dir 'foo) "\\.elc\\'"))
    (should (file-exists-p (expand-file-name pb-test-foo-main (doom-packages--build-dir 'foo))))))

(ert-deftest pb-test-extension-files-get-autoloads ()
  (pb-test--with-env
    (let ((pin (pb-test--commit
                "o/vx" `(,@(pb-test--lib 'vx)
                         ("extensions/vx-directory.el" .
                          ";;; vx-directory.el --- x -*- lexical-binding: t -*-\n;;;###autoload\n(defun vx-directory-enter () (interactive) nil)\n(provide 'vx-directory)\n")))))
      (setq doom-packages (list (pb-test--decl 'vx pin '(:files (:defaults "extensions/vx-*.el")))))
      (doom-packages-ensure)
      (with-temp-buffer
        (insert-file-contents (doom-packages--autoloads-file 'vx))
        (should (search-forward "(autoload 'vx-directory-enter \"vx-directory\"" nil t))
        (goto-char (point-min))
        (should (search-forward "(autoload 'vx-hello \"vx\"" nil t))))))


(defun pb-test--state-entry (package)
  (assq package (doom-packages--read-state)))

(ert-deftest pb-test-interrupted-forced-build-forgets-its-state ()
  (pb-test--with-env
    (setq doom-packages (list (pb-test--package 'foo) (pb-test--package 'bar)))
    (doom-packages-ensure)
    (should (pb-test--state-entry 'foo))
    (should (pb-test--state-entry 'bar))
    (let ((orig (symbol-function 'doom-packages--build-start)) (calls 0))
      (cl-letf (((symbol-function 'doom-packages--build-start)
                 (lambda (&rest args)
                   (if (= 1 (cl-incf calls)) (signal 'quit nil) (apply orig args)))))
        (condition-case nil (doom-packages-ensure t) (quit nil))))
    (should-not (pb-test--state-entry 'foo))
    (should-not (pb-test--state-entry 'bar))
    (doom-packages-ensure)
    (should (equal (sort (copy-sequence doom-packages--last-build-order) #'string<) '(bar foo)))))

(ert-deftest pb-test-interrupted-rebuild-keeps-untouched-state ()
  (pb-test--with-env
    (setq doom-packages (list (pb-test--package 'foo) (pb-test--package 'bar)))
    (doom-packages-ensure)
    (setf (plist-get (cdr (assq 'bar doom-packages)) :pin)
          (pb-test--commit "o/bar" (pb-test--lib 'bar nil "(defun bar-two () 2)\n")))
    (cl-letf (((symbol-function 'doom-packages--build-start) (lambda (&rest _) (signal 'quit nil))))
      (condition-case nil (doom-packages-ensure) (quit nil)))
    (should (pb-test--state-entry 'foo))
    (should-not (pb-test--state-entry 'bar))))

(ert-deftest pb-test-files-landing-on-one-path-is-an-error ()
  (pb-test--with-env
    (let* ((pin (pb-test--commit "o/x" (list (cons "a/x.el" ";;; x.el --- t\n")
                                             (cons "b/x.el" ";;; x.el --- t\n"))))
           (x (pb-test--decl 'x pin '(:files ("a/x.el" "b/x.el")))))
      (setq doom-packages (list x))
      (should (string-match-p "both land at x.el" (pb-test--error #'doom-packages-ensure))))))

;;; gc

(ert-deftest pb-test-gc-removes-undeclared-repos-and-builds ()
  (pb-test--with-env
    (let ((a (pb-test--package 'a))
          (b (pb-test--package 'b)))
      (setq doom-packages (list a b))
      (doom-packages-ensure)
      (let ((old-build (expand-file-name "build-0.0/old/" (doom-packages--dir))))
        (make-directory old-build t)
        (setq doom-packages (list a))
        (doom-packages-gc)
        (should (file-directory-p (doom-packages--repos-dir "a")))
        (should (file-directory-p (doom-packages--build-dir 'a)))
        (should-not (file-exists-p (doom-packages--repos-dir "b")))
        (should-not (file-exists-p (doom-packages--build-dir 'b)))
        (should-not (file-exists-p (file-name-directory (directory-file-name old-build))))
        (should (file-directory-p (doom-packages-build-root)))
        (should-not (assq 'b (doom-packages--read-state)))
        (should (assq 'a (doom-packages--read-state)))))))


;;; Profile

(defun pb-test--generated-load-path (initial)
  "The `load-path' a session gets from the generated profile, starting from INITIAL."
  (let (forms)
    (cl-letf (((symbol-function 'doom-file-write)
               (lambda (_file contents &rest _) (setq forms contents)))
              ((get 'load-path 'initial-value) initial))
      (doom-profile--generate-init nil))
    (let ((load-path (copy-sequence initial)))
      ;; Only the `load-path' forms; the rest would touch this session's global state.
      (dolist (form (nthcdr 3 (nth 2 forms)))
        (when (and (eq (car-safe form) 'add-to-list) (equal (cadr form) ''load-path))
          (eval form t)))
      load-path)))

(ert-deftest pb-test-build-dir-precedes-emacs-lisp-dir-in-generated-load-path ()
  (pb-test--with-env
    ;; `tabulated-list' ships with Emacs; the pinned package shadows it.
    (let* ((tl (pb-test--package 'tabulated-list))
           (initial (copy-sequence load-path))
           (emacs-lib (file-name-directory (locate-library pb-test-shadowed-library)))
           (build (file-name-as-directory (doom-packages--build-dir 'tabulated-list))))
      (setq doom-packages (list tl))
      (doom-packages-ensure)
      (let* ((load-path (cons (directory-file-name build) initial))
             (generated (pb-test--generated-load-path initial)))
        (should (< (cl-position (directory-file-name build) generated :test #'file-equal-p)
                   (cl-position (directory-file-name emacs-lib) generated :test #'file-equal-p)))
        (should (equal (file-name-sans-extension (locate-library pb-test-shadowed-library nil generated))
                       (concat build pb-test-shadowed-library)))))))

(ert-deftest pb-test-package-autoloads-are-scanned-dependencies-first ()
  (pb-test--with-env
    (let ((c (pb-test--package 'c '(b)))
          (b (pb-test--package 'b '(a)))
          (a (pb-test--package 'a))
          scanned)
      (setq doom-packages (list c b a))
      (doom-packages-ensure)
      (cl-letf (((symbol-function 'doom-file-write) #'ignore)
                ((symbol-function 'doom-loaddefs-scan-literal)
                 (lambda (&rest files) (setq scanned (flatten-list files)) nil)))
        (doom-profile--generate-loaddefs-packages nil))
      (should (equal (mapcar #'file-name-nondirectory scanned)
                     '("a-autoloads.el" "b-autoloads.el" "c-autoloads.el"))))))

(provide 'packages-backend-tests)
;;; packages-backend-tests.el ends here

(ert-deftest pb-test-autoloaded-macro-forms-become-stubs-on-a-cold-load-path ()
  "The build dir is not on the `load-path' on a cold sync, yet an autoloaded transient prefix must still become a stub."
  (let ((dir (doom-packages--build-dir 'pbm)))
    (make-directory dir t)
    (write-region ";;; pbm.el -*- lexical-binding: t; -*-\n(require 'transient)\n\n;;;###autoload\n(transient-define-prefix pbm-hello () [(\"a\" \"A\" ignore)])\n"
                  nil (expand-file-name "pbm.el" dir))
    (doom-packages--generate-autoloads 'pbm)
    (with-temp-buffer
      (insert-file-contents (doom-packages--autoloads-file 'pbm))
      (should (search-forward "(autoload 'pbm-hello" nil t)))))


;;; Form scanner, unreadable forms and the pin locator

(defconst pb-test-unreadable-form "(package! #<x>)"
  "Read syntax the elisp reader rejects locally, so a scan can resume after it.")

(defun pb-test--scan (text &optional skip-unreadable)
  "Run `doom-packages--map-package-forms' over TEXT; return ((FORM . SOURCE) ...)."
  (let (seen)
    (with-temp-buffer
      (insert text)
      (doom-packages--map-package-forms
       (lambda (form beg end)
         (push (cons form (buffer-substring-no-properties beg end)) seen))
       skip-unreadable))
    (nreverse seen)))

(defun pb-test--with-module (text fn)
  "Call FN with a temp packages.el holding TEXT, the only file `doom-packages--package-files' finds."
  (let ((file (make-temp-file "pb-packages" nil ".el")))
    (unwind-protect
        (progn
          (let ((coding-system-for-write 'utf-8-unix))
            (write-region text nil file nil 'silent))
          (cl-letf (((symbol-function 'doom-packages--package-files) (lambda () (list file))))
            (funcall fn file)))
      (delete-file file))))

(defun pb-test--span (file beg end)
  "The text of FILE between BEG and END, read as utf-8-unix."
  (let ((coding-system-for-read 'utf-8-unix))
    (with-temp-buffer
      (insert-file-contents file)
      (buffer-substring-no-properties beg end))))

(ert-deftest pb-test-map-forms-skips-comments-and-strings ()
  (let ((text (concat "(package! a :pin \"1\")\n"
                      ";; (package! b)\n"
                      "(defvar x \"(package! c)\")\n"
                      "(package! d)\n")))
    (should (equal (pb-test--scan text)
                   '(((package! a :pin "1") . "(package! a :pin \"1\")")
                     ((package! d) . "(package! d)"))))))

(ert-deftest pb-test-map-forms-signals-on-unreadable ()
  (with-temp-buffer
    (insert "(package! a)\n(package! b :pin \"x\"\n")
    (let (seen)
      (should-error
       (doom-packages--map-package-forms
        (lambda (form _beg _end) (push (cadr form) seen))))
      (should (equal seen '(a))))))

(ert-deftest pb-test-map-forms-skips-unreadable-when-asked ()
  (let ((text (concat "(package! a)\n" pb-test-unreadable-form "\n(package! c)\n")))
    (should (equal (mapcar (lambda (entry) (cadr (car entry))) (pb-test--scan text t))
                   '(a c)))))

(ert-deftest pb-test-read-errors-on-broken-packages-el ()
  (pb-test--with-module (concat "(package! a)\n" pb-test-unreadable-form "\n")
    (lambda (file)
      (let ((doom-packages nil))
        (should-error (doom-packages--read file) :type 'doom-package-error)))))

(ert-deftest pb-test-pins-in-recovers-like-find-pin-form ()
  (let* ((text (concat "(package! a :pin \"1\")\n"
                       pb-test-unreadable-form "\n"
                       "(package! b :pin \"2\")\n"))
         (pins (doom-packages--pins-in text)))
    (should (equal (cdr (assq 'a pins)) "1"))
    (should (equal (cdr (assq 'b pins)) "2"))))

(ert-deftest pb-test-locate-pin-returns-literal-span ()
  (pb-test--with-module "(package! foo :pin \"ABCdef0\")\n"
    (lambda (file)
      (pcase-let ((`(,found ,beg ,end ,mbeg ,mend) (doom-packages--locate-pin 'foo "abcdef0")))
        (should (equal found file))
        (should (equal (pb-test--span file beg end) "(package! foo :pin \"ABCdef0\")"))
        (should (equal (pb-test--span file mbeg mend) "\"ABCdef0\""))))))

(ert-deftest pb-test-locate-pin-non-ascii-file ()
  (pb-test--with-module ";; café — ✓\n;; ünï\n(package! foo :pin \"abcdef0\")\n"
    (lambda (file)
      (pcase-let ((`(,_ ,_ ,_ ,mbeg ,mend) (doom-packages--locate-pin 'foo "abcdef0")))
        (should (equal (pb-test--span file mbeg mend) "\"abcdef0\""))))))

(ert-deftest pb-test-locate-pin-errors ()
  (pb-test--with-module "(package! bar :pin \"abc\")\n"
    (lambda (_file)
      (should (string-match-p "Cannot find where foo sets its :pin"
                              (error-message-string
                               (should-error (doom-packages--locate-pin 'foo "abc")
                                             :type 'user-error))))))
  (pb-test--with-module "(package! foo :pin my-pin)\n"
    (lambda (_file)
      (should (string-match-p "is not the literal"
                              (error-message-string
                               (should-error (doom-packages--locate-pin 'foo "abc")
                                             :type 'user-error)))))))

(ert-deftest pb-test-check-and-rewrite-agree ()
  (let ((text (concat ";; café — ✓\n"
                      "(package! foo :pin \"abcdef0\" ; v1.2.3\n"
                      "  :recipe (:host github :repo \"o/foo\"))\n"
                      ";; ünï\n"))
        (expected (concat ";; café — ✓\n"
                          "(package! foo :pin \"1234567\"\n"
                          "  :recipe (:host github :repo \"o/foo\"))\n"
                          ";; ünï\n")))
    (pb-test--with-module text
      (lambda (file)
        (should (equal (doom-packages--check-pin-form 'foo "abcdef0") file))
        (should (equal (doom-packages--rewrite-pin 'foo "abcdef0" "1234567") file))
        (should (equal (pb-test--span file 1 (1+ (length expected)))
                       expected))))))


;;; The bump workflow lives in its own file, required only by the release scripts.

(defconst pb-test-bump-file "lisp/doom-packages-bump.el")
(defconst pb-test-bump-bins '("doom-bump" "doom-rollback" "doom-upgrade"))

(defun pb-test--defined-names (file)
  "Names of the `defun' and `defconst' forms in FILE."
  (with-temp-buffer
    (insert-file-contents file)
    (let (names)
      (condition-case nil
          (while t
            (let ((form (read (current-buffer))))
              (when (and (consp form) (memq (car form) '(defun defconst)))
                (push (symbol-name (cadr form)) names))))
        (end-of-file names)))))

(defun pb-test--fresh-emacs (&rest forms)
  "Run the backend bootstrap, then FORMS, in a fresh `emacs --batch -Q'; return its stdout."
  (let ((form `(progn
                 (setq doom-emacs-dir ,doom-emacs-dir
                       doom-core-dir ,doom-core-dir
                       doom-user-dir ,doom-user-dir
                       doom-data-dir ,doom-data-dir
                       doom-local-dir ,doom-local-dir
                       doom-module-load-path nil)
                 (defmacro print! (&rest _) nil)
                 (defmacro print-group! (&rest body) (macroexp-progn body))
                 ,@(mapcar (lambda (file) `(load ,(expand-file-name file pb-test-root) nil t))
                           '("lisp/doom-lib.el" "lisp/lib/files.el" "lisp/lib/process.el"
                             "lisp/doom-modules.el" "lisp/doom-packages.el"))
                 (defun doom-version () "0")
                 (load ,(expand-file-name "lisp/doom-profiles.el" pb-test-root) nil t)
                 ,@forms)))
    (with-temp-buffer
      (should (eql 0 (call-process (expand-file-name invocation-name invocation-directory)
                                   nil t nil "--batch" "-Q" "--eval" (prin1-to-string form))))
      (buffer-string))))

(ert-deftest pb-test-backend-does-not-need-bump-file ()
  (should (equal (pb-test--fresh-emacs
                  `(prin1 (list (list (featurep 'doom-packages-bump)
                                      (fboundp 'doom-packages-bump)
                                      (fboundp 'doom-packages-ensure))
                                (progn
                                  (load ,(expand-file-name pb-test-bump-file pb-test-root) nil t)
                                  (list (featurep 'doom-packages-bump)
                                        (fboundp 'doom-packages-bump))))))
                 "((nil nil t) (t t))")))

(ert-deftest pb-test-bin-scripts-require-bump-file ()
  (let* ((names (pb-test--defined-names (expand-file-name pb-test-bump-file pb-test-root)))
         (bin-dir (expand-file-name "bin" pb-test-root))
         (require-form "(require 'doom-packages-bump)")
         (callers nil))
    (dolist (name (directory-files bin-dir nil "\\`doom-"))
      (let ((text (with-temp-buffer
                    (insert-file-contents (expand-file-name name bin-dir))
                    (buffer-string))))
        (when (or (member name pb-test-bump-bins)
                  (cl-some (lambda (fn) (string-match-p (concat "\\_<" (regexp-quote fn) "\\_>") text))
                           names))
          (push name callers)
          (should (string-match-p (regexp-quote require-form) text)))))
    (message "bin scripts that need doom-packages-bump: %S" (reverse callers))))

;;; Native bytecode and the bin scripts

(ert-deftest pb-test-gc-eln-keeps-current-version-only ()
  (skip-unless (boundp 'comp-native-version-dir))
  (let* ((root (file-name-as-directory (make-temp-file "pb-eln" t)))
         (doom-packages--eln-output-path root))
    (unwind-protect
        (progn
          (make-directory (expand-file-name comp-native-version-dir root) t)
          (make-directory (expand-file-name "old-version-xyz" root) t)
          (should (= 1 (doom-packages-gc-eln)))
          (should-not (file-directory-p (expand-file-name "old-version-xyz" root)))
          (should (file-directory-p (expand-file-name comp-native-version-dir root)))
          (should (= 0 (doom-packages-gc-eln))))
      (delete-directory root t))))

(ert-deftest pb-test-gc-eln-missing-or-empty-path-is-zero ()
  (skip-unless (boundp 'comp-native-version-dir))
  (let ((root (file-name-as-directory (make-temp-file "pb-eln" t))))
    (unwind-protect
        (progn
          (let ((doom-packages--eln-output-path (expand-file-name "missing/" root)))
            (should (= 0 (doom-packages-gc-eln))))
          (let ((doom-packages--eln-output-path root))
            (should (= 0 (doom-packages-gc-eln)))))
      (delete-directory root t))))

(ert-deftest pb-test-bin-scripts-use-only-public-api ()
  (let* ((bin-dir (expand-file-name "bin" pb-test-root))
         (offenders
          (cl-loop for name in (directory-files bin-dir nil "\\`doom-")
                   for text = (with-temp-buffer
                                (insert-file-contents (expand-file-name name bin-dir))
                                (buffer-string))
                   when (string-search "doom-packages--" text) collect name)))
    (should-not offenders)))
