;;; cli-context-tests.el --- restoring the CLI context across a restart -*- lexical-binding: t; -*-

(require 'ert)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(defconst clct-root th-root)

(defvar doom-local-dir (file-name-as-directory (make-temp-file "clct-local" t)))
(add-hook 'kill-emacs-hook (lambda () (delete-directory doom-local-dir t)))

(load (expand-file-name "lisp/doom.el" clct-root) nil t)
(th-load-core)
(load (expand-file-name "lisp/doom-cli.el" clct-root) nil t)

(defun clct--write (obj)
  (let ((file (make-temp-file "clct-context")))
    (with-temp-file file (prin1 obj (current-buffer)))
    file))

(defun clct--context (prefix)
  (let ((c (make-doom-cli-context)))
    (setf (doom-cli-context-prefix c) prefix)
    c))

(defun clct--saved (prefix state)
  "A context as `exit!' writes it: buffers replaced by their text."
  (let ((c (clct--context prefix)))
    (setf (doom-cli-context-state c) state
          (doom-cli-context-stdin c) ""
          (doom-cli-context-stdout c) ""
          (doom-cli-context-stderr c) "")
    c))

(defun clct--restore-quietly (file)
  (let ((inhibit-message t))
    (doom-cli-context-restore file (clct--context "doom"))))

(ert-deftest cli-context/restores-same-layout ()
  (let* ((file (clct--write (clct--saved "doom" '((:suppress-prompts? . t)))))
         (new (clct--restore-quietly file)))
    (should (alist-get :suppress-prompts? (doom-cli-context-state new)))
    (should-not (file-exists-p file))))

(ert-deftest cli-context/ignores-different-layout ()
  ;; Saved by older code whose struct had one more slot, as `doom up' leaves behind.
  (let* ((old (clct--saved "doom" '((:suppress-prompts? . t))))
         (stale (apply #'record 'doom-cli-context
                       (append (cl-loop for i from 1 below (length old) collect (aref old i))
                               '(extra))))
         (file (clct--write stale))
         (new (clct--restore-quietly file)))
    (should (equal (doom-cli-context-prefix new) "doom"))
    (should-not (doom-cli-context-state new))
    (should-not (file-exists-p file))))

(ert-deftest cli-context/still-rejects-wrong-prefix ()
  (let ((file (clct--write (clct--saved "other" nil))))
    (unwind-protect
        (should-error (clct--restore-quietly file) :type 'doom-cli-error)
      (delete-file file))))

(ert-deftest cli-context/unhandled-error-type-prints-instead-of-crashing ()
  (should (equal (let ((inhibit-message t))
                   (doom-cli-handle-error nil 'doom-cli-error '(wrong-context-prefix nil)))
                 2)))

;;; cli-context-tests.el ends here

(defvar doom-debug-mode)
(defvar doom-log-level)

(ert-deftest cli-context/restart-script-glues-cleanup-and-run-lines ()
  (let* ((temporary-file-directory (file-name-as-directory (make-temp-file "clct-restart" t)))
         (doom-debug-mode nil)
         (c (make-doom-cli-context :pid 4242 :step 0))
         (script (expand-file-name "doom.4242.0.sh" temporary-file-directory))
         (context (expand-file-name "doom.4242.0.context" temporary-file-directory)))
    (setf (doom-cli-context-stdin c) (generate-new-buffer " *clct*")
          (doom-cli-context-stdout c) (generate-new-buffer " *clct*")
          (doom-cli-context-stderr c) (generate-new-buffer " *clct*"))
    (unwind-protect
        (progn
          (cl-letf (((symbol-function 'doom-cli--exit) #'ignore))
            (let ((inhibit-message t))
              (doom-cli--restart '("doom" "sync" "a b") c)))
          (let ((text (with-temp-buffer (insert-file-contents script) (buffer-string))))
            (should (string-match-p
                     (concat "^  rm -f " (regexp-quote script) " " (regexp-quote context) "$")
                     text))
            (should (string-match-p "^_doomrun() {\n  doom sync \"a b\"\n}\n" text))
            (should (string-suffix-p "_doomrun \"$@\"\n" text))
            (should-not (string-match-p "\n\n" text))
            (should (zerop (call-process "sh" nil nil nil "-n" script)))))
      (delete-directory temporary-file-directory t))))

;;; --flag=VALUE parsing, handler exit codes, and run! propagation

(defcli! (clct opts) ((opt ("--opt" "NAME") "Takes one value.")
                      (pair ("--pair" "A" "B") "Takes two values.")
                      (flag ("--flag") "Takes none.")
                      &multiple
                      (rules ("-a" "--allow" "REGEXP") "Repeatable."))
  "Options for the tests."
  nil)

(defcli! (clct fail) ()
  "Always fails with a user error."
  (user-error "Boom"))

(defun clct--parse (&rest args)
  (doom-cli-context-parse (cons "clct" args) (clct--context "clct")))

(defun clct--option (context key)
  (doom-cli-context-get context key))

(defun clct--positionals (context)
  (alist-get t (doom-cli-context-arguments context)))

(ert-deftest cli-context/equals-value-supplies-first-argument ()
  (let ((c (clct--parse "opts" "--opt=FOO" "rest")))
    (should (equal (clct--option c "--opt") "FOO"))
    (should (equal (clct--positionals c) '("rest")))))

(ert-deftest cli-context/space-separated-value-is-unchanged ()
  (let ((c (clct--parse "opts" "--opt" "FOO")))
    (should (equal (clct--option c "--opt") "FOO"))
    (should-not (clct--positionals c))))

(ert-deftest cli-context/equals-value-with-two-arguments ()
  (let ((c (clct--parse "opts" "--pair=A" "B" "rest")))
    (should (equal (clct--option c "--pair") '("A" "B")))
    (should (equal (clct--positionals c) '("rest")))))

(ert-deftest cli-context/equals-values-collected-for-multiple-option ()
  (let ((c (clct--parse "opts" "--allow=X" "--allow=Y")))
    (should (equal (clct--option c "-a") '(("--allow" . "X") ("--allow" . "Y"))))))

(ert-deftest cli-context/equals-value-on-zero-arity-flag-is-rejected ()
  (should-error (clct--parse "opts" "--flag=x")
                :type 'doom-cli-wrong-number-of-arguments-error))

(defun clct--handle (type data)
  (cl-letf (((symbol-function 'doom-cli-call) #'ignore))
    (let ((inhibit-message t))
      (doom-cli-handle-error (clct--context "clct") type data))))

(ert-deftest cli-context/handler-returns-exit-code-per-error-type ()
  (should (eql (clct--handle 'user-error '("Boom")) 1))
  (should (eql (clct--handle 'doom-cli-wrong-number-of-arguments-error
                             '(("clct" "opts") "--opt" ("a" "b") 1 1))
               6))
  (should (eql (clct--handle 'doom-cli-unrecognized-option-error '("--nope")) 6))
  (should (eql (clct--handle 'doom-cli-invalid-option-error
                             (list nil (car (doom-cli-options (doom-cli-get '("clct" "opts") t)))
                                   "bad" '("must be a number")))
               6))
  (should (eql (clct--handle 'doom-cli-command-not-found-error '("clct" "nope")) 5))
  (should (eql (clct--handle 'doom-cli-invalid-prefix-error '("nope")) 2))
  (should (eql (clct--handle 'clct-unknown-error '(x)) 2)))

(defun clct--run (&rest args)
  (let ((doom-cli--context (make-doom-cli-context :prefix "@"))
        code)
    (cl-letf (((symbol-function 'doom-cli--exit) (lambda (c _ctx) (setq code c)))
              ((symbol-function 'doom-cli-call) #'ignore))
      (let ((inhibit-message t))
        (apply #'run! "clct" args)))
    code))

(ert-deftest cli-context/run-returns-handler-exit-code ()
  (should (eql (clct--run "fail") 1))
  (should (eql (clct--run "opts" "--nope") 6)))

(ert-deftest cli-context/pager-passes-exit-code-without-spawning-pager ()
  (let ((doom-cli-pager "")
        (doom-cli-pager-exit-code 1)
        code)
    (cl-letf (((symbol-function 'doom-cli--exit) (lambda (c _ctx) (setq code c))))
      (doom-cli--exit-pager nil (clct--context "doom")))
    (should (eql code 1))))

(ert-deftest cli-context/pager-maybe-passes-exit-code-for-short-output ()
  (let ((doom-cli-pager-exit-code 1)
        (c (clct--context "doom"))
        code)
    (setf (doom-cli-context-stdout c) (generate-new-buffer " *clct*"))
    (unwind-protect
        (cl-letf (((symbol-function 'doom-cli--exit) (lambda (x _ctx) (setq code x))))
          (doom-cli--exit-pager-maybe nil c))
      (kill-buffer (doom-cli-context-stdout c)))
    (should (eql code 1))))

;;; Debugger output for package errors

(defvar doom-packages--last-failure)
(defvar doom-print-stream)
(load (expand-file-name "lisp/lib/debug.el" clct-root) nil t)

(defun clct--debugger-output (data context)
  "Run `doom-cli-debugger' on DATA and return what it printed to stdout."
  (with-temp-buffer
    (let ((doom-print-stream (current-buffer))
          (inhibit-message t))
      (cl-letf (((symbol-function 'exit!) #'ignore))
        (doom-cli-debugger 'error data context)))
    (buffer-string)))

(ert-deftest cli-debugger/package-error-shows-log-tail ()
  (let* ((dir (file-name-as-directory (make-temp-file "clct-debugger" t)))
         (doom-cli-log-file-format (expand-file-name "cli.%s.%s.%s" dir))
         (log (mapconcat (lambda (n) (format "log line %02d" n)) (number-sequence 1 30) "\n"))
         (doom-packages--last-failure log)
         (context (clct--context "doom")))
    (unwind-protect
        (let ((out (clct--debugger-output '(doom-package-error "magit" "git fetch failed")
                                          context)))
          (should (string-search "log line 30" out))
          (should (string-search "log line 15" out))
          (should-not (string-search "log line 14" out))
          (should-not (string-search "log line 01" out))
          (should (file-exists-p (doom-cli--output-file 'error context)))
          (should (equal (with-temp-buffer
                           (insert-file-contents (doom-cli--output-file 'error context))
                           (buffer-string))
                         log)))
      (delete-directory dir t))))

(ert-deftest cli-debugger/non-package-error-has-no-log-tail ()
  (let* ((dir (file-name-as-directory (make-temp-file "clct-debugger" t)))
         (doom-cli-log-file-format (expand-file-name "cli.%s.%s.%s" dir))
         (doom-packages--last-failure "log line 01\nlog line 30")
         (out (unwind-protect
                  (clct--debugger-output '(error "boom") (clct--context "doom"))
                (delete-directory dir t))))
    (should (string-search "boom" out))
    (should-not (string-search "threw an error" out))
    (should-not (string-search "failing command's output" out))
    (should-not (string-search "log line 30" out))))


;;; doom-cli--exit-restart: which arguments survive a restart

(defconst clct--omit '("--doomdir=" "-D" "--debug"))

(defun clct--restart (args &optional omit)
  "Arguments `doom-cli--exit-restart' passes to `doom-cli--exit' for ARGS and OMIT."
  (let (passed)
    (cl-letf (((symbol-function 'doom-cli--exit) (lambda (a _ctx) (setq passed a))))
      (doom-cli--exit-restart (list :omit (or omit clct--omit))
                              (make-doom-cli-context :whole args)))
    passed))

(ert-deftest cli-context/restart-omits-equals-value-option ()
  (should (equal (clct--restart '("--doomdir=/x" "sync")) '("$1" "sync"))))

(ert-deftest cli-context/restart-omits-space-separated-value-option ()
  (should (equal (clct--restart '("--doomdir" "/x" "sync")) '("$1" "sync"))))

(ert-deftest cli-context/restart-keeps-remaining-flags-of-a-cluster ()
  (should (equal (clct--restart '("-Dv" "sync")) '("$1" "-v" "sync"))))

(ert-deftest cli-context/restart-omits-short-flag ()
  (should (equal (clct--restart '("-D" "sync")) '("$1" "sync"))))

(ert-deftest cli-context/restart-drops-cluster-of-omitted-short-flags ()
  (should (equal (clct--restart '("-DD" "sync")) '("$1" "sync"))))

(ert-deftest cli-context/restart-omits-long-flag-keeps-following-arguments ()
  (should (equal (clct--restart '("--debug" "sync" "-b")) '("$1" "sync" "-b"))))

(ert-deftest cli-context/restart-keeps-unlisted-equals-option ()
  (should (equal (clct--restart '("--other=/x" "sync")) '("$1" "--other=/x" "sync"))))

(ert-deftest cli-context/restart-keeps-everything-after-double-dash ()
  (should (equal (clct--restart '("sync" "--" "-D" "--doomdir=/x"))
                 '("$1" "sync" "--" "-D" "--doomdir=/x"))))

(ert-deftest cli-context/restart-omits-count-of-following-arguments ()
  (should (equal (clct--restart '("--foo" "a" "b" "sync") '("--foo=2")) '("$1" "sync"))))

(ert-deftest cli-context/restart-omits-all-following-arguments-with-star ()
  (should (equal (clct--restart '("sync" "--foo" "a" "b") '("--foo=*")) '("$1" "sync"))))

;;; doom-cli--parse-docs

(ert-deftest cli-context/parse-docs-keeps-lowercase-lines-in-main ()
  (let* ((docs (doom-cli--parse-docs
                "Summary line.\n\nText. Run\nthis whenever you:\n\n  1. Foo"))
         (main (alist-get "MAIN" docs nil nil #'equal)))
    (should (string-search "this whenever you:" main))
    (should (string-search "1. Foo" main))
    (should (equal (mapcar #'car docs) '("SUMMARY" "MAIN")))))

(ert-deftest cli-context/parse-docs-splits-out-arguments-section ()
  (let* ((docs (doom-cli--parse-docs
                "Summary.\n\nMain text.\n\nARGUMENTS:\n  --foo  The foo.\n  --bar  The bar."))
         (main (alist-get "MAIN" docs nil nil #'equal)))
    (should (equal (alist-get "ARGUMENTS" docs nil nil #'equal)
                   "--foo  The foo.\n--bar  The bar."))
    (should-not (string-search "--foo" main))
    (should (string-search "Main text." main))))
