;;; minh-gis-tests.el --- ERT tests for the gis command layer, prompts and status table -*- lexical-binding: t; -*-

;; Loads the gis files the way minh-modules-tests.el does, and keeps its own helpers.

(require 'ert)
(require 'cl-lib)
(require 'seq)
(require 'crm)

(load (expand-file-name "../config-dir.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)

(defconst minh-gis-tests--modules (expand-file-name "modules/minh/" (tcd-config-dir)))

(load (expand-file-name "utils/autoload.el" minh-gis-tests--modules) nil t)
(load (expand-file-name "gis/autoload/transients.el" minh-gis-tests--modules) nil t)
;; No test may start the real gis; the ones that need a program bind `gis-program'.
(setq gis-program "/nonexistent/gis")

;; The gis status keymap is set up by config.el, which these tests do not load.
(defvar gis-status-vtable-map (make-sparse-keymap))

;; The function requires `consult', which is not on the -Q load-path.
(unless (locate-library "consult") (provide 'consult))

(defconst minh-gis-tests--branch "feat")
(defconst minh-gis-tests--label "fetch")
(defconst minh-gis-tests--api "api")
(defconst minh-gis-tests--web "web")
(defconst minh-gis-tests--lib "lib")

(defconst minh-gis-tests--status-json
  (concat "{\"fetchedAt\":\"2026-12-22T10:00:00\",\"modules\":["
          "{\"module\":\"api\",\"root\":true,\"branch\":{\"name\":\"main\",\"detached\":false,"
          "\"gone\":false,\"upstream\":\"origin/main\",\"ahead\":0,\"behind\":0},\"files\":[]},"
          "{\"module\":\"web\",\"root\":false,\"branch\":{\"name\":\"3f2a1c\",\"detached\":true,"
          "\"gone\":false,\"upstream\":null,\"ahead\":0,\"behind\":0},\"files\":[]},"
          "{\"module\":\"lib\",\"root\":false,\"branch\":{\"name\":\"old\",\"detached\":false,"
          "\"gone\":true,\"upstream\":\"origin/old\",\"ahead\":0,\"behind\":0},\"files\":["
          "{\"indexStatus\":\"M\",\"worktreeStatus\":\" \"},"
          "{\"indexStatus\":\" \",\"worktreeStatus\":\"M\"},"
          "{\"indexStatus\":\"?\",\"worktreeStatus\":\"?\"}]}]}")
  "A status document for the modules api, web and lib.")

(defmacro minh-gis-tests--capture-messages (var &rest body)
  "Run BODY, collecting the formatted `message' calls into VAR, in order.
Byte-compiler warnings are dropped: coverage instrumentation compiles the sentinels mid-run."
  (declare (indent 1))
  `(let ((,var nil))
     (cl-letf (((symbol-function 'message)
                (lambda (fmt &rest args)
                  (let ((text (apply #'format fmt args)))
                    (unless (string-prefix-p " Warning: " text) (push text ,var)))
                  nil)))
       ,@body)
     (setq ,var (nreverse ,var))))

(defmacro minh-gis-tests--with-root (root &rest body)
  "Run BODY with ROOT bound to a fresh temp directory that `gis--get-gis-marker' returns."
  (declare (indent 1))
  `(let ((,root (file-name-as-directory (make-temp-file "minh-gis-root" t))))
     (unwind-protect
         (cl-letf (((symbol-function 'gis--get-gis-marker) (lambda () ,root)))
           ,@body)
       (delete-directory ,root t))))

(defun minh-gis-tests--write-file (file text)
  (with-temp-file file (insert text)))

(defun minh-gis-tests--wait (pred)
  "Pump process output until PRED returns non-nil, or fail after 10 seconds."
  (with-timeout (10 (error "Timed out waiting for the gis command"))
    (while (not (funcall pred))
      (accept-process-output nil 0.05))))

(defun minh-gis-tests--no-leftovers-p ()
  "Non-nil when no gis command buffer or process survives."
  (and (not (seq-some (lambda (buffer) (string-prefix-p " *gis-command-" (buffer-name buffer)))
                      (buffer-list)))
       (not (seq-some (lambda (proc) (string-match-p "gis-command" (process-name proc)))
                      (process-list)))))

(defun minh-gis-tests--run-unwatched (script)
  "Run SCRIPT as the gis program with no status buffer; return the messages it gave."
  (minh-gis-tests--capture-messages messages
    (let ((gis-program "sh"))
      (gis--run-command (list "-c" script) minh-gis-tests--label nil)
      ;; The sentinel reports and kills the buffers; the process can look dead before it has run.
      (minh-gis-tests--wait #'minh-gis-tests--no-leftovers-p))))

(defun minh-gis-tests--run-in (buffer script label &optional background)
  "Run SCRIPT as the gis program in BUFFER as LABEL, and wait for it to end."
  (let ((gis-program "sh"))
    (gis--run-command (list "-c" script) label buffer background))
  (minh-gis-tests--wait (lambda () (null (buffer-local-value 'gis--command-process buffer)))))

(defmacro minh-gis-tests--with-command-buffer (buffer &rest body)
  "Run BODY with BUFFER a fresh gis status buffer on a temp root, refresh stubbed."
  (declare (indent 1))
  `(minh-gis-tests--with-root root
     (let ((gis-auto-fetch-interval nil)
           (,buffer (gis--status-buffer root t)))
       (unwind-protect
           (cl-letf (((symbol-function 'gis--status-refresh) #'ignore))
             ,@body)
         (when (buffer-live-p ,buffer) (kill-buffer ,buffer))))))

;;; Commands without a status panel

(ert-deftest minh-gis-command/failure-quotes-the-error-line ()
  (should (equal (minh-gis-tests--run-unwatched "echo out; echo 'ERROR: api refused' >&2; exit 1")
                 '("gis fetch failed (status 1): ERROR: api refused")))
  (should (minh-gis-tests--no-leftovers-p)))

(ert-deftest minh-gis-command/success-with-a-warning-reports-it ()
  (should (equal (minh-gis-tests--run-unwatched "echo 'WARNING: beta timed out' >&2; exit 0")
                 '("gis fetch finished: WARNING: beta timed out")))
  (should (minh-gis-tests--no-leftovers-p)))

(ert-deftest minh-gis-command/progress-snapshots-are-left-out-of-the-failure ()
  (should (equal (minh-gis-tests--run-unwatched
                  (concat "echo '{\"api\":{\"status\":\"done\"}}' >&2; "
                          "echo 'ERROR: x' >&2; exit 1"))
                 '("gis fetch failed (status 1): ERROR: x")))
  (should (minh-gis-tests--no-leftovers-p)))

(ert-deftest minh-gis-command/failure-after-many-stderr-lines-quotes-the-last ()
  (let ((messages (minh-gis-tests--run-unwatched
                   "i=1; while [ $i -le 200 ]; do echo \"ERROR: line $i\" >&2; i=$((i+1)); done; exit 1")))
    (should (= (length messages) 1))
    (should (string-suffix-p "ERROR: line 200" (car messages))))
  (should (minh-gis-tests--no-leftovers-p)))

;;; Commands with a status panel

(ert-deftest minh-gis-command/background-success-keeps-progress-and-says-nothing ()
  (minh-gis-tests--with-command-buffer buffer
    (with-current-buffer buffer (setq gis--progress '(("api" . "failed"))))
    (should-not (minh-gis-tests--capture-messages _messages
                  (minh-gis-tests--run-in buffer "exit 0" "auto-fetching" t)))
    (should (equal (buffer-local-value 'gis--progress buffer) '(("api" . "failed"))))))

(ert-deftest minh-gis-command/background-failure-reports-the-failure ()
  (minh-gis-tests--with-command-buffer buffer
    (with-current-buffer buffer (setq gis--progress '(("api" . "failed"))))
    (should (equal (minh-gis-tests--capture-messages messages
                     (minh-gis-tests--run-in buffer "echo 'ERROR: api refused' >&2; exit 1"
                                             "auto-fetching" t))
                   '("gis auto-fetching failed (status 1): ERROR: api refused")))))

(ert-deftest minh-gis-command/normal-run-clears-old-progress-when-it-starts ()
  (minh-gis-tests--with-command-buffer buffer
    ;; A "done" entry survives the end-of-run filter, so only clearing at the start drops it.
    (with-current-buffer buffer (setq gis--progress '(("api" . "done"))))
    (minh-gis-tests--capture-messages _messages
      (minh-gis-tests--run-in buffer "exit 0" minh-gis-tests--label))
    (should-not (buffer-local-value 'gis--progress buffer))))

(ert-deftest minh-gis-command/auto-fetch-runs-fetch-in-the-background ()
  (minh-gis-tests--with-command-buffer buffer
    (let (run)
      (cl-letf (((symbol-function 'gis--run-command)
                 (lambda (args label buf &optional background)
                   (setq run (list args label buf background)))))
        (gis--auto-fetch buffer))
      (should (equal (nth 0 run) '("fetch")))
      (should (eq (nth 2 run) buffer))
      (should (eq (nth 3 run) t)))))

;;; Prompts

(ert-deftest minh-gis-prompt/blank-branch-is-refused-before-any-command ()
  (minh-gis-tests--with-root _root
    (let (started)
      (cl-letf (((symbol-function 'gis--branches) (lambda () (list minh-gis-tests--branch)))
                ((symbol-function 'gis--command-buffer) (lambda (_root) nil))
                ((symbol-function 'gis--run-command) (lambda (&rest _) (setq started t))))
        (dolist (blank '("" "  "))
          (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) blank)))
            (dolist (command '(gis/checkout gis/rebase-origin gis/push
                               gis/delete-branch gis/prune-local-merged-branch))
              (should (equal (cadr (should-error (call-interactively command) :type 'user-error))
                             "No branch given"))))))
      (should-not started))))

(ert-deftest minh-gis-prompt/create-branch-refuses-a-blank-name-before-the-module-prompt ()
  (minh-gis-tests--with-root _root
    (let (module-prompt)
      (cl-letf (((symbol-function 'read-string) (lambda (&rest _) ""))
                ((symbol-function 'completing-read-multiple)
                 (lambda (&rest args) (setq module-prompt args) nil)))
        (should (equal (cadr (should-error (gis/create-branch) :type 'user-error))
                       "No branch given")))
      (should-not module-prompt))))

(ert-deftest minh-gis-prompt/force-push-asks-about-the-branch-and-declining-sends-nothing ()
  (minh-gis-tests--with-root _root
    (let (question sent)
      (cl-letf (((symbol-function 'gis--branches) (lambda () (list minh-gis-tests--branch)))
                ((symbol-function 'completing-read) (lambda (&rest _) minh-gis-tests--branch))
                ((symbol-function 'yes-or-no-p) (lambda (prompt) (setq question prompt) nil))
                ((symbol-function 'gis--command-buffer) (lambda (_root) nil))
                ((symbol-function 'gis--run-command) (lambda (args _label _buffer) (push args sent))))
        (should (equal (cadr (should-error (gis/push '("-f ")) :type 'user-error)) "Aborted"))
        (should (string-match-p minh-gis-tests--branch question))
        (should-not sent)))))

(ert-deftest minh-gis-prompt/force-push-accepted-sends-the-flag ()
  (minh-gis-tests--with-root _root
    (let (sent)
      (cl-letf (((symbol-function 'gis--branches) (lambda () (list minh-gis-tests--branch)))
                ((symbol-function 'completing-read) (lambda (&rest _) minh-gis-tests--branch))
                ((symbol-function 'yes-or-no-p) (lambda (_prompt) t))
                ((symbol-function 'gis--command-buffer) (lambda (_root) nil))
                ((symbol-function 'gis--run-command) (lambda (args _label _buffer) (push args sent))))
        (gis/push '("-f "))
        (should (equal sent
                       `(("push" ,minh-gis-tests--branch "--no-interactive" "-f" "--progress"))))))))

(ert-deftest minh-gis-prompt/push-without-force-never-asks ()
  (minh-gis-tests--with-root _root
    (let (sent)
      (cl-letf (((symbol-function 'gis--branches) (lambda () (list minh-gis-tests--branch)))
                ((symbol-function 'completing-read) (lambda (&rest _) minh-gis-tests--branch))
                ((symbol-function 'yes-or-no-p) (lambda (_prompt) (ert-fail "asked to confirm")))
                ((symbol-function 'gis--command-buffer) (lambda (_root) nil))
                ((symbol-function 'gis--run-command) (lambda (args _label _buffer) (push args sent))))
        (gis/push)
        (should (equal sent
                       `(("push" ,minh-gis-tests--branch "--no-interactive" "--progress"))))))))

(ert-deftest minh-gis-prompt/find-modified-files-without-output-errors-before-prompting ()
  (minh-gis-tests--with-root _root
    (let (prompted)
      (cl-letf (((symbol-function 'process-lines) (lambda (&rest _) nil))
                ((symbol-function 'consult--read) (lambda (&rest _) (setq prompted t))))
        (should (equal (cadr (should-error (gis/find-modified-files) :type 'user-error))
                       "No modified files"))
        (should-not prompted)))))

;;; The status table

(defmacro minh-gis-tests--with-status-buffer (root &rest body)
  "Run BODY in a fresh status buffer on the temp ROOT listing api, web and lib."
  (declare (indent 1))
  `(minh-gis-tests--with-root ,root
     (minh-gis-tests--write-file (expand-file-name ".gis-modules" ,root)
                                 "path = api\npath = web\npath = lib\n")
     (let ((gis-auto-fetch-interval nil)
           (gis-config-file (expand-file-name "gis.config" ,root))
           (gis--config-cache nil)
           (status-buffer (gis--status-buffer ,root t)))
       (unwind-protect
           (with-current-buffer status-buffer
             (let ((default-directory ,root))
               ,@body))
         (when (buffer-live-p status-buffer) (kill-buffer status-buffer))))))

(defun minh-gis-tests--render (stdout &optional stderr status module)
  "Render the status document STDOUT into the current buffer, as `gis--render-status' does."
  (minh-gis-tests--capture-messages _messages
    (gis--render-status stdout (or stderr "") (or status 0) module)))

(defun minh-gis-tests--row (name)
  "The text of the table row showing the module NAME."
  (save-excursion
    (goto-char (point-min))
    (re-search-forward (format "^.*%s.*$" name) nil t)
    (match-string-no-properties 0)))

(ert-deftest minh-gis-table/rows-show-each-module-state ()
  (minh-gis-tests--with-status-buffer _root
    (minh-gis-tests--render minh-gis-tests--status-json)
    (should (string-match-p "in sync" (minh-gis-tests--row minh-gis-tests--api)))
    (should (string-match-p "HEAD(detached)" (minh-gis-tests--row minh-gis-tests--web)))
    (should (string-match-p "old⇢gone" (minh-gis-tests--row minh-gis-tests--lib)))
    (should (string-match-p (regexp-quote "1S 1M 1?") (minh-gis-tests--row minh-gis-tests--lib)))
    (should (string-match-p "3 modules | fetched at 2026-12-22 10:00:00" header-line-format))))

(ert-deftest minh-gis-table/ahead-and-behind-are-worded-together ()
  (minh-gis-tests--with-status-buffer _root
    (minh-gis-tests--render
     (concat "{\"fetchedAt\":\"2026-12-22T10:00:00\",\"modules\":[{\"module\":\"api\",\"root\":true,"
             "\"branch\":{\"name\":\"main\",\"detached\":false,\"gone\":false,"
             "\"upstream\":\"origin/main\",\"ahead\":2,\"behind\":3},\"files\":[]}]}"))
    (should (string-match-p "ahead 2, behind 3" (minh-gis-tests--row minh-gis-tests--api)))))

(ert-deftest minh-gis-table/missing-branch-shows-dashes ()
  (minh-gis-tests--with-status-buffer _root
    (minh-gis-tests--render
     "{\"modules\":[{\"module\":\"web\",\"root\":false,\"files\":[]}]}")
    ;; Branch, Ahead/Behind and Changes all have nothing to show.
    (should (string-match-p "web.*—.*—.*—" (minh-gis-tests--row minh-gis-tests--web)))))

(ert-deftest minh-gis-table/nonzero-status-with-a-complete-document-still-draws-the-table ()
  (minh-gis-tests--with-status-buffer _root
    (minh-gis-tests--render minh-gis-tests--status-json "" 1)
    (should (string-match-p minh-gis-tests--api (buffer-string)))
    (should-not (string-match-p "failed" header-line-format))))

(ert-deftest minh-gis-table/stderr-with-a-complete-document-is-flagged-in-the-header ()
  (minh-gis-tests--with-status-buffer _root
    (minh-gis-tests--render minh-gis-tests--status-json "WARNING: lib timed out" 0)
    (should (string-match-p "gis wrote to stderr" header-line-format))
    (should (string-match-p minh-gis-tests--api (buffer-string)))))

(ert-deftest minh-gis-table/unparsable-output-shows-the-failure-and-stderr ()
  (minh-gis-tests--with-status-buffer _root
    (minh-gis-tests--render "not json" "boom" 2)
    (should (string-match-p (regexp-quote "failed (status 2)") header-line-format))
    (should (string-match-p "boom" (buffer-string)))))

(ert-deftest minh-gis-table/format-option-error-asks-for-a-rebuild ()
  (minh-gis-tests--with-status-buffer _root
    (minh-gis-tests--render "" "gis: unknown option --format" 2)
    (should (string-match-p "does not understand --format=json, rebuild it" header-line-format))))

(ert-deftest minh-gis-table/empty-module-list-says-so ()
  (minh-gis-tests--with-status-buffer _root
    (minh-gis-tests--render "{\"fetchedAt\":\"2026-12-22T10:00:00\",\"modules\":[]}")
    (should (string-match-p "0 modules" header-line-format))
    (should (string-match-p "No modules\\." (buffer-string)))))

(ert-deftest minh-gis-table/rendering-a-module-puts-point-on-its-row ()
  (minh-gis-tests--with-status-buffer _root
    (minh-gis-tests--render minh-gis-tests--status-json nil 0 minh-gis-tests--web)
    (should (equal (gis--module-at-point) minh-gis-tests--web))))

;;; gis--parse-config

(ert-deftest minh-gis-config/reads-a-plain-file ()
  (minh-gis-tests--with-root root
    (let ((file (expand-file-name "gis.config" root)))
      (minh-gis-tests--write-file file "default_branches=main,develop\nfeature_branch_prefixes=feat/\n")
      (let ((alist (gis--parse-config file)))
        (should (equal (cdr (assoc "default_branches" alist)) '("main" "develop")))
        (should (equal (cdr (assoc "feature_branch_prefixes" alist)) '("feat/")))
        (should (= (length alist) 2))))))

(ert-deftest minh-gis-config/skips-comments-and-blank-lines-and-trims-spaces ()
  (minh-gis-tests--with-root root
    (let ((file (expand-file-name "gis.config" root)))
      (minh-gis-tests--write-file
       file
       (concat "# gis config\n\n  default_branches = main , develop \n"
               "# feature_branch_prefixes=x\nfeature_branch_prefixes =feat/ ,fix/\n"))
      (let ((alist (gis--parse-config file)))
        (should (equal (cdr (assoc "default_branches" alist)) '("main" "develop")))
        (should (equal (cdr (assoc "feature_branch_prefixes" alist)) '("feat/" "fix/")))
        (should (= (length alist) 2))))))

;;; minh-gis-tests.el ends here
