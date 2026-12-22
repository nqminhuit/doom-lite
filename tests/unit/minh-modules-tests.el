;;; minh-modules-tests.el --- ERT tests for the minh Doom modules -*- lexical-binding: t; -*-

;; Ported from linux-config tests/elisp; exercises config/modules/minh.

(require 'ert)
(require 'cl-lib)
(require 'crm)
(require 'outline)

(load (expand-file-name "../config-dir.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)

(defconst minh-tests--modules (expand-file-name "modules/minh/" (tcd-config-dir)))

(load (expand-file-name "utils/autoload.el" minh-tests--modules) nil t)
(load (expand-file-name "gis/autoload/transients.el" minh-tests--modules) nil t)

;;; m-get-file-names

(ert-deftest minh-file-names/keeps-paths-in-order ()
  (should (equal (mapcar #'cdr (m-get-file-names '("/p/src/a.el" "/p/b.el" "/q/c.el") "/p"))
                 '("/p/src/a.el" "/p/b.el" "/q/c.el"))))

(ert-deftest minh-file-names/shows-the-directory-relative-to-the-project ()
  (let ((display (mapcar #'car (m-get-file-names '("/p/src/a.el" "/p/b.el" "/q/c.el") "/p"))))
    (should (string-prefix-p "a.el " (nth 0 display)))
    (should (string-suffix-p " src/" (nth 0 display)))
    (should (string-suffix-p " ./" (nth 1 display)))
    (should (string-suffix-p " ../q/" (nth 2 display)))))

(ert-deftest minh-file-names/bare-names-have-no-directory-column ()
  (should (equal (m-get-file-names '("README.md") "/p") '(("README.md" . "README.md")))))

;;; prot-common-crm-exclude-selected-p

(ert-deftest minh-crm/keeps-a-fresh-entry ()
  (let ((crm-separator "[ \t]*,[ \t]*"))
    (should (prot-common-crm-exclude-selected-p "svc"))
    (should (prot-common-crm-exclude-selected-p "api,svc"))))

(ert-deftest minh-crm/hides-an-entry-already-selected ()
  (let ((crm-separator "[ \t]*,[ \t]*"))
    (should-not (prot-common-crm-exclude-selected-p "svc,api,svc"))
    (should-not (prot-common-crm-exclude-selected-p "a,b,c,b"))))

;;; gis--parse-status

(ert-deftest minh-gis/parse-status-rejects-non-json ()
  (should-not (gis--parse-status "gis: unknown option --format"))
  (should-not (gis--parse-status "")))

(ert-deftest minh-gis/parse-status-reads-false-and-null-as-nil ()
  (let* ((data (gis--parse-status
                (concat "{\"fetchedAt\":\"2026-09-23T10:00:00\",\"modules\":["
                        "{\"module\":\"api\",\"root\":true,"
                        "\"branch\":{\"name\":\"main\",\"detached\":false,\"gone\":false,"
                        "\"upstream\":null,\"ahead\":0,\"behind\":2},"
                        "\"files\":[{\"indexStatus\":\"M\",\"worktreeStatus\":\" \"}]}]}")))
         (module (car (plist-get data :modules)))
         (branch (plist-get module :branch)))
    (should (equal (plist-get module :module) "api"))
    (should (eq (plist-get module :root) t))
    ;; json.el's default `:false' would be truthy and mark every module detached.
    (should-not (plist-get branch :detached))
    (should-not (plist-get branch :upstream))
    (should (equal (plist-get branch :behind) 2))
    (should (equal (length (plist-get module :files)) 1))))

;;; gis--status-buffer auto-fetch timer

(ert-deftest minh-gis/status-buffer-starts-and-cancels-fetch-timer ()
  (let* ((gis-auto-fetch-interval 300)
         (buffer (gis--status-buffer "/tmp/minh-gis-test-timer/" t))
         (timer (buffer-local-value 'gis--fetch-timer buffer)))
    (unwind-protect
        (progn
          (should (timerp timer))
          (should (memq timer timer-list))
          (kill-buffer buffer)
          ;; kill-buffer-hook must have cancelled it, not merely left it behind.
          (should-not (memq timer timer-list)))
      (when (buffer-live-p buffer) (kill-buffer buffer)))))

(ert-deftest minh-gis/status-buffer-skips-fetch-timer-when-disabled ()
  (let* ((gis-auto-fetch-interval nil)
         (buffer (gis--status-buffer "/tmp/minh-gis-test-no-timer/" t)))
    (unwind-protect
        (should-not (buffer-local-value 'gis--fetch-timer buffer))
      (when (buffer-live-p buffer) (kill-buffer buffer)))))

;;; gis/status display

(defmacro minh-tests--with-gis-status (root &rest body)
  "Run BODY with `gis/status' stubbed to ROOT, restoring windows and buffers."
  (declare (indent 1))
  `(save-window-excursion
     (delete-other-windows)
     (cl-letf (((symbol-function 'gis--get-gis-marker) (lambda () ,root))
               ((symbol-function 'gis--status-reload) #'ignore))
       (unwind-protect (progn ,@body)
         (when-let* ((buffer (gis--status-buffer ,root)))
           (kill-buffer buffer))))))

(ert-deftest minh-gis/status-obeys-display-buffer-alist ()
  (minh-tests--with-gis-status "/tmp/minh-gis-test-popup/"
    (let ((display-buffer-alist
           '(("^\\*gis: " display-buffer-in-side-window (side . right))))
          (code (window-buffer)))
      (gis/status)
      (should (eq (window-parameter (selected-window) 'window-side) 'right))
      (should (derived-mode-p 'gis-status-mode))
      (should (get-buffer-window code)))))

(ert-deftest minh-gis/status-replaces-the-window-without-a-rule ()
  (minh-tests--with-gis-status "/tmp/minh-gis-test-no-rule/"
    (let ((display-buffer-alist nil))
      (gis/status)
      (should (one-window-p))
      (should (derived-mode-p 'gis-status-mode)))))

;;; gis--beside-panel-a

(defun minh-tests--side-window (buffer side)
  (display-buffer-in-side-window buffer `((side . ,side))))

(defun minh-tests--full-height-p (window)
  (and (window-at-side-p window 'top) (window-at-side-p window 'bottom)))

(ert-deftest minh-gis/panel-keeps-its-full-height-under-a-bottom-window ()
  (let ((gis-auto-fetch-interval nil)
        (other (get-buffer-create " *minh-tests-bottom*")))
    (minh-tests--with-gis-status "/tmp/minh-gis-test-anchor/"
      (unwind-protect
          (let ((panel (minh-tests--side-window
                        (gis--status-buffer "/tmp/minh-gis-test-anchor/" t) 'left)))
            (should (minh-tests--full-height-p panel))
            (should-not (window-at-side-p (minh-tests--side-window other 'bottom) 'left))
            (should (minh-tests--full-height-p panel)))
        (kill-buffer other)))))

(ert-deftest minh-gis/bottom-window-spans-the-frame-without-a-panel ()
  (save-window-excursion
    (delete-other-windows)
    (let ((other (get-buffer-create " *minh-tests-bottom*")))
      (unwind-protect
          (let ((window (minh-tests--side-window other 'bottom)))
            (should (window-at-side-p window 'left))
            (should (window-at-side-p window 'right)))
        (kill-buffer other)))))

;;; gis--call-outside-panel

(ert-deftest minh-gis/outside-panel-uses-the-code-window ()
  (save-window-excursion
    (delete-other-windows)
    (let ((code (selected-window))
          (panel (split-window-right)))
      (set-window-dedicated-p panel 'popup)
      (select-window panel)
      (let ((default-directory "/tmp/minh-gis-root/"))
        (should (equal (gis--call-outside-panel
                        (lambda () (list (selected-window) default-directory)))
                       (list code "/tmp/minh-gis-root/")))))))

(ert-deftest minh-gis/outside-panel-stays-in-an-ordinary-window ()
  (save-window-excursion
    (delete-other-windows)
    (let ((window (selected-window)))
      (split-window-right)
      (should (eq (gis--call-outside-panel #'selected-window) window)))))

(ert-deftest minh-gis/magit-at-point-replaces-the-code-window ()
  (save-window-excursion
    (delete-other-windows)
    (let ((code (selected-window))
          (panel (split-window-right))
          (magit (get-buffer-create " *minh-tests-magit*")))
      (set-window-dedicated-p panel 'popup)
      (select-window panel)
      (cl-letf (((symbol-function 'vtable-current-object) (lambda () '(:dir "svc")))
                ((symbol-function 'gis--get-gis-marker) (lambda () "/tmp/minh-gis-root/"))
                ;; Stands in for Doom's display function, which splits when the
                ;; code window already shows another module's magit.
                ((symbol-function 'magit-status-setup-buffer)
                 (lambda (_dir) (display-buffer magit '(display-buffer-pop-up-window)))))
        (unwind-protect
            (progn
              (gis/magit-status-at-point)
              (should (= (length (window-list)) 2))
              (should (eq (window-buffer code) magit)))
          (kill-buffer magit))))))

;;; gis/delete-branch and gis/find-modified-files

(ert-deftest minh-gis/autoload-loads-in-fresh-emacs ()
  (let ((buf (generate-new-buffer " *minh-gis-fresh*")))
    (unwind-protect
        (let ((status (call-process (expand-file-name invocation-name invocation-directory)
                                    nil buf nil "--batch" "-Q" "--eval"
                                    (format "(load %S nil t)"
                                            (expand-file-name "gis/autoload/transients.el" minh-tests--modules)))))
          (unless (eql status 0)
            (ert-fail (format "exit %s:\n%s" status (with-current-buffer buf (buffer-string))))))
      (kill-buffer buf))))

(defmacro minh-tests--with-delete-branch (confirm calls completion-args &rest body)
  "Run BODY with `gis/delete-branch' stubbed, answering CONFIRM at the yes/no prompt.
CALLS and COMPLETION-ARGS are bound to the recorded shell calls and `completing-read' args."
  (declare (indent 3))
  `(let ((,calls nil) (,completion-args nil))
     (cl-letf (((symbol-function 'gis--get-gis-marker) (lambda () temporary-file-directory))
               ((symbol-function 'gis--branches) (lambda () '("main" "feat")))
               ((symbol-function 'completing-read)
                (lambda (&rest prompt-args) (setq ,completion-args prompt-args) "feat"))
               ((symbol-function 'yes-or-no-p) (lambda (_prompt) ,confirm))
               ((symbol-function 'gis--call-gis-shell)
                (lambda (&rest shell-args) (push shell-args ,calls))))
       ,@body)))

(ert-deftest minh-gis/delete-branch-declined-does-nothing ()
  (minh-tests--with-delete-branch nil calls _args
    (should (equal (condition-case err (progn (gis/delete-branch) nil)
                     (user-error (cadr err)))
                   "Aborted"))
    (should-not calls)))

(ert-deftest minh-gis/delete-branch-confirmed-runs-rm ()
  (minh-tests--with-delete-branch t calls _args
    (gis/delete-branch)
    (should (= (length calls) 1))
    (let ((call (car calls)))
      (should (string-match-p " rm " (nth 0 call)))
      (should (string-match-p "feat" (nth 0 call)))
      (should (equal (nth 1 call) "deleting branch")))))

(ert-deftest minh-gis/delete-branch-requires-match ()
  (minh-tests--with-delete-branch t _calls args
    (gis/delete-branch)
    (should (nth 3 args))))

;; The function requires `consult', which is not on the -Q load-path.
(unless (locate-library "consult") (provide 'consult))

(ert-deftest minh-gis/find-modified-files-nil-selection-errors ()
  (let (read-args found)
    (cl-letf (((symbol-function 'gis--get-gis-marker) (lambda () temporary-file-directory))
              ((symbol-function 'process-lines) (lambda (&rest _) '("a.el")))
              ((symbol-function 'consult--read)
               (lambda (&rest args) (setq read-args args) nil))
              ((symbol-function 'find-file) (lambda (&rest _) (setq found t)))
              ((symbol-function 'gis--call-outside-panel) (lambda (fn) (funcall fn))))
      (should (equal (condition-case err (progn (gis/find-modified-files) nil)
                       (user-error (cadr err)))
                     "No file selected"))
      (should-not found)
      (should (eq (cadr (memq :require-match read-args)) t)))))

;;; gis branch prompts, progress, module files and transient wiring

(defconst minh-tests--gis-branch "feat")

(defmacro minh-tests--with-gis-root (root &rest body)
  "Run BODY with ROOT bound to a fresh temp directory that `gis--get-gis-marker' returns."
  (declare (indent 1))
  `(let ((,root (file-name-as-directory (make-temp-file "minh-gis-root" t))))
     (unwind-protect
         (cl-letf (((symbol-function 'gis--get-gis-marker) (lambda () ,root)))
           ,@body)
       (delete-directory ,root t))))

(defun minh-tests--write-file (file text)
  (with-temp-file file (insert text)))

(ert-deftest minh-gis/read-branch-offers-branches-and-binds-root ()
  (minh-tests--with-gis-root root
    (let (calls)
      (cl-letf (((symbol-function 'gis--branches) (lambda () '("main" "feat")))
                ((symbol-function 'completing-read)
                 (lambda (_prompt collection _predicate require-match)
                   (push (list collection require-match default-directory completion-ignore-case)
                         calls)
                   "main")))
        (should (equal (gis--read-branch "Branch: ") "main"))
        (should (equal (gis--read-branch "Branch: " t) "main")))
      (should (equal (reverse calls)
                     (list (list '("main" "feat") nil root t)
                           (list '("main" "feat") t root t)))))))

(ert-deftest minh-gis/branch-prompts-require-match-only-where-local ()
  (minh-tests--with-gis-root _root
    (let (required)
      (cl-letf (((symbol-function 'gis--branches) (lambda () (list minh-tests--gis-branch)))
                ((symbol-function 'completing-read)
                 (lambda (_prompt _collection _predicate require-match)
                   (push require-match required)
                   minh-tests--gis-branch))
                ((symbol-function 'yes-or-no-p) (lambda (_prompt) t))
                ((symbol-function 'gis--call-gis-shell) #'ignore)
                ((symbol-function 'gis--call-gis-function) #'ignore))
        (gis/delete-branch)
        (should (equal required '(t)))
        (setq required nil)
        (gis/push)
        (should (equal required '(t)))
        (setq required nil)
        (call-interactively #'gis/checkout)
        (should (equal required '(nil)))
        (setq required nil)
        (call-interactively #'gis/rebase-origin)
        (should (equal required '(nil)))
        (setq required nil)
        (call-interactively #'gis/prune-local-merged-branch)
        (should (equal required '(nil)))))))

(ert-deftest minh-gis/call-gis-function-adds-progress ()
  (minh-tests--with-gis-root _root
    (let (sent)
      (cl-letf (((symbol-function 'gis--command-buffer) (lambda (_root) nil))
                ((symbol-function 'gis--run-command)
                 (lambda (args _label _buffer) (push args sent))))
        (gis--call-gis-function '("fetch") "x")
        (gis--call-gis-function '("fetch") "x" t))
      (should (equal (reverse sent) '(("fetch" "--progress") ("fetch")))))))

(ert-deftest minh-gis/commands-send-progress-once ()
  (minh-tests--with-gis-root _root
    (let (sent)
      (cl-letf (((symbol-function 'gis--command-buffer) (lambda (_root) nil))
                ((symbol-function 'gis--run-command)
                 (lambda (args _label _buffer) (push args sent)))
                ((symbol-function 'gis--branches) (lambda () (list minh-tests--gis-branch)))
                ((symbol-function 'completing-read) (lambda (&rest _) minh-tests--gis-branch)))
        (gis/fetch)
        (gis/pull)
        (gis/remote-prune-origin)
        (gis/rebase-current-origin)
        (gis/checkout minh-tests--gis-branch)
        (gis/rebase-origin minh-tests--gis-branch)
        (gis/prune-local-merged-branch)
        (gis/push '("-f ")))
      (should (equal (reverse sent)
                     `(("fetch" "--progress")
                       ("pull" "--progress")
                       ("remote-prune-origin" "--progress")
                       ("rebase-current-origin" "--progress")
                       ("co" ,minh-tests--gis-branch "--progress")
                       ("rebase-origin" ,minh-tests--gis-branch "--progress")
                       ("prune" ,minh-tests--gis-branch "--progress")
                       ("push" ,minh-tests--gis-branch "--no-interactive" "-f" "--progress")))))))

(ert-deftest minh-gis/create-branch-sends-no-progress ()
  (minh-tests--with-gis-root _root
    (let (sent)
      (cl-letf (((symbol-function 'gis--command-buffer) (lambda (_root) nil))
                ((symbol-function 'gis--run-command)
                 (lambda (args _label _buffer) (push args sent)))
                ((symbol-function 'read-string) (lambda (&rest _) "x"))
                ((symbol-function 'completing-read-multiple) (lambda (&rest _) '("m1")))
                ((symbol-function 'gis--parse-modules) (lambda () '("m1" "m2"))))
        (gis/create-branch))
      (should (equal sent '(("cb" "x" "m1")))))))

(ert-deftest minh-gis/parse-modules-reads-gitmodules-tab-and-space-indents ()
  (minh-tests--with-gis-root root
    (minh-tests--write-file (expand-file-name ".gitmodules" root)
                            "[submodule \"api\"]\n\tpath = api\n\turl = x\n[submodule \"web\"]\n    path = web\n")
    (let ((default-directory root))
      (should (equal (gis--parse-modules) '("api" "web"))))))

(ert-deftest minh-gis/parse-modules-prefers-gis-modules ()
  (minh-tests--with-gis-root root
    (minh-tests--write-file (expand-file-name ".gitmodules" root) "\tpath = old\n")
    (minh-tests--write-file (expand-file-name ".gis-modules" root) "path = svc\npath = lib\n")
    (let ((default-directory root))
      (should (equal (gis--parse-modules) '("svc" "lib"))))))

(ert-deftest minh-gis/parse-modules-errors-without-module-files ()
  (minh-tests--with-gis-root root
    (let ((default-directory root))
      (let ((err (should-error (gis--parse-modules) :type 'user-error)))
        (should (string-match-p "No .gis-modules or .gitmodules"
                                (error-message-string err)))))))

(defconst minh-tests--gis-deleted-suffixes
  '(gis--fetch-dispatch gis--refresh-dispatch gis--spin-out-dispatch
    gis--delete-dispatch gis--pull-dispatch gis--rebase-current-origin-dispatch))

(defconst minh-tests--gis-prefixes
  '(gis-dispatch gis-dispatch-f gis-dispatch-branch
    gis-dispatch-pull gis-dispatch-rebase gis-dispatch-push))

(defun minh-tests--suffix-symbols (tree)
  "Command symbols of the transient suffix entries (KEY DESC COMMAND) in TREE."
  (cond ((vectorp tree) (minh-tests--suffix-symbols (append tree nil)))
        ((consp tree)
         (append (let ((command (nth 2 tree)))
                   (and (stringp (nth 0 tree)) (stringp (nth 1 tree))
                        (symbolp command) command
                        (list command)))
                 (mapcan #'minh-tests--suffix-symbols tree)))))

(defun minh-tests--prefix-suffixes ()
  "Command symbols referenced by the six gis prefixes, read from transients.el."
  (let (commands)
    (with-temp-buffer
      (insert-file-contents (expand-file-name "gis/autoload/transients.el" minh-tests--modules))
      (goto-char (point-min))
      (while (re-search-forward "^(transient-define-prefix " nil t)
        (goto-char (match-beginning 0))
        (let ((form (read (current-buffer))))
          (when (memq (cadr form) minh-tests--gis-prefixes)
            (setq commands (append (minh-tests--suffix-symbols (cddr form)) commands))))))
    (delete-dups commands)))

(ert-deftest minh-gis/prefixes-name-real-commands ()
  (dolist (old minh-tests--gis-deleted-suffixes)
    (should-not (fboundp old)))
  (should (commandp 'gis/checkout))
  (should (commandp 'gis/rebase-origin))
  (let ((suffixes (minh-tests--prefix-suffixes)))
    (should (member 'gis/checkout suffixes))
    (should (member 'gis--push-dispatch suffixes))
    (dolist (command suffixes)
      (should (commandp command)))))

(ert-deftest minh-gis/magit-status-or-status-refreshes-in-gis-buffer ()
  (let (refreshed magit-called)
    (with-temp-buffer
      (gis-status-mode)
      (cl-letf (((symbol-function 'gis/status) (lambda () (setq refreshed t)))
                ((symbol-function 'magit-status) (lambda (&rest _) (setq magit-called t))))
        (gis/magit-status-or-status)))
    (should refreshed)
    (should-not magit-called)))

;;; m--fd-args

(ert-deftest minh-fd-args/uses-the-ignore-file-when-readable ()
  (let* ((file (make-temp-file "m-ignore"))
         (m-fd-ignore-file file))
    (unwind-protect
        (should (equal (member "--ignore-file" (m--fd-args)) (list "--ignore-file" file)))
      (delete-file file))))

(ert-deftest minh-fd-args/falls-back-to-excluding-git-when-the-file-is-missing ()
  (let ((m-fd-ignore-file "/nonexistent/m-ignore"))
    (cl-letf (((symbol-function 'message) #'ignore))
      (let ((args (m--fd-args)))
        (should-not (member "--ignore-file" args))
        (should (equal (member "--exclude" args) '("--exclude" ".git")))))))

;;; m/catcmd

(ert-deftest minh-catcmd/missing-reference-file-is-a-user-error ()
  (let ((m-catcmd-file "/nonexistent/useful_linux_commands"))
    (should-error (m/catcmd) :type 'user-error)))

;;; m--project-file-candidates

(ert-deftest minh-project-files/expands-abbreviated-root-for-fd ()
  (let (args)
    (cl-letf (((symbol-function 'm--call)
               (lambda (&rest a) (setq args a) "/home/u/p/src/a.el\n")))
      (let ((res (m--project-file-candidates "~/p")))
        (should (equal (car (last args)) (expand-file-name "~/p/")))
        (should-not (string-prefix-p "~" (car (last args))))
        (should (equal (mapcar #'cdr res) '("/home/u/p/src/a.el")))))))

(ert-deftest minh-project-files/finds-files-under-tilde-root ()
  (unless (executable-find "fd") (ert-skip "fd is not installed"))
  (let* ((home (file-name-as-directory (make-temp-file "minh-home" t)))
         (default-directory home)
         (process-environment (cons (concat "HOME=" home) process-environment)))
    (unwind-protect
        (progn
          (make-directory (expand-file-name "p" home))
          (write-region "" nil (expand-file-name "p/a.el" home))
          (let ((res (m--project-file-candidates "~/p/")))
            (should (equal (mapcar #'cdr res) (list (expand-file-name "p/a.el" home))))))
      (delete-directory home t))))

;;; m--drag-1-line

(ert-deftest minh-drag/moves-a-line-down-past-the-next-line ()
  (with-temp-buffer
    (insert "a\nb\nc")
    (goto-char (point-min))
    (forward-line 1)
    (m--drag-1-line 1)
    (should (equal (buffer-string) "a\nc\nb"))
    (should (equal (buffer-substring (line-beginning-position) (line-end-position)) "b"))))

(ert-deftest minh-drag/moves-a-line-up-past-the-previous-line ()
  (with-temp-buffer
    (insert "a\nb\nc")
    (goto-char (point-max))
    (m--drag-1-line -1)
    (should (equal (buffer-string) "a\nc\nb"))
    (should (equal (buffer-substring (line-beginning-position) (line-end-position)) "c"))))

(ert-deftest minh-drag/keeps-the-final-newline-when-dragging-down ()
  (with-temp-buffer
    (insert "a\nb\nc\n")
    (goto-char (point-min))
    (forward-line 1)
    (m--drag-1-line 1)
    (should (equal (buffer-string) "a\nc\nb\n"))
    (should (equal (buffer-substring (line-beginning-position) (line-end-position)) "b"))))

(ert-deftest minh-drag/keeps-the-column-when-dragging ()
  (with-temp-buffer
    (insert "abc\nxyz\n")
    (goto-char (+ (point-min) 2))
    (m--drag-1-line 1)
    (should (equal (buffer-string) "xyz\nabc\n"))
    (should (= (current-column) 2))))

;;; m/quick-calc-region

(ert-deftest minh-calc/replaces-an-existing-result-with-the-new-one ()
  (with-temp-buffer
    (insert "2+3 = 9")
    (m/quick-calc-region (point-min) (point-max))
    (should (equal (buffer-string) "2+3 = 5"))))

(ert-deftest minh-calc/error-is-a-user-error-and-leaves-the-buffer-alone ()
  (with-temp-buffer
    (insert "2+ = 9")
    (let ((err (should-error (m/quick-calc-region (point-min) (point-max))
                             :type 'user-error)))
      (should (string-prefix-p "calc: " (cadr err))))
    (should (equal (buffer-string) "2+ = 9"))))

(ert-deftest minh-calc/appends-a-result-when-there-is-none ()
  (with-temp-buffer
    (insert "2*6")
    (m/quick-calc-region (point-min) (point-max))
    (should (equal (buffer-string) "2*6 = 12"))))

(ert-deftest minh-calc/blank-region-is-a-user-error-and-leaves-the-buffer-alone ()
  (with-temp-buffer
    (insert "   ")
    (should-error (m/quick-calc-region (point-min) (point-max)) :type 'user-error)
    (should (equal (buffer-string) "   "))))

;;; m/run-sh-paragraph

(defun minh-tests--sh-paragraph-command (line)
  "The command `m/run-sh-paragraph' compiles with point on zero-based LINE."
  (let (command)
    (with-temp-buffer
      (sh-mode)
      ;; The config enables outline-minor-mode in sh-mode; it sets the "###" outline regexp.
      (outline-minor-mode 1)
      (insert "### a\necho a\n### b\necho b\n")
      (goto-char (point-min))
      (forward-line line)
      (cl-letf (((symbol-function 'compile) (lambda (cmd &rest _) (setq command cmd))))
        (m/run-sh-paragraph)))
    command))

(ert-deftest minh-sh-paragraph/header-at-point-starts-its-own-block ()
  (let ((command (minh-tests--sh-paragraph-command 2)))
    (should (string-match-p "echo b" command))
    (should-not (string-match-p "echo a" command))))

(ert-deftest minh-sh-paragraph/body-line-runs-its-own-block ()
  (let ((command (minh-tests--sh-paragraph-command 1)))
    (should (string-match-p "echo a" command))
    (should-not (string-match-p "echo b" command))))

(ert-deftest minh-sh-paragraph/without-a-header-is-a-user-error-and-compiles-nothing ()
  (with-temp-buffer
    (sh-mode)
    (outline-minor-mode 1)
    (insert "echo a\necho b\n")
    (goto-char (point-min))
    (cl-letf (((symbol-function 'compile) (lambda (&rest _) (error "compile must not run"))))
      (should-error (m/run-sh-paragraph) :type 'user-error))))

(ert-deftest minh-sh-paragraph/prepends-the-vars-block ()
  (with-temp-buffer
    (sh-mode)
    (outline-minor-mode 1)
    (insert "### vars\ntoken=x\n### a\necho a\n")
    (goto-char (point-min))
    (forward-line 3)
    (let (command)
      (cl-letf (((symbol-function 'compile) (lambda (cmd &rest _) (setq command cmd))))
        (m/run-sh-paragraph))
      (should (string-prefix-p "token=x\n" command))
      (should (string-match-p "echo a" command)))))

;;; modeline flymake counts

(require 'flymake)
(load (expand-file-name "modeline/config.el" minh-tests--modules) nil t)

(defun minh-tests--flymake-diags (types)
  "One flymake diagnostic in the current buffer per severity in TYPES."
  (mapcar (lambda (type) (flymake-make-diagnostic (current-buffer) 1 2 type "x")) types))

(ert-deftest minh-modeline/flymake-count-cached-until-report ()
  (with-temp-buffer
    (insert "abc")
    (let ((diags (minh-tests--flymake-diags '(:error :warning)))
          (calls 0))
      (cl-letf (((symbol-function 'flymake-diagnostics)
                 (lambda (&rest _) (cl-incf calls) diags)))
        (prot-modeline--flymake-count)
        (prot-modeline--flymake-count)
        (should (= calls 1))
        (prot-modeline--flymake-invalidate)
        (prot-modeline--flymake-count)
        (should (= calls 2))))))

(ert-deftest minh-modeline/flymake-count-recounts-after-edit ()
  (with-temp-buffer
    (insert "abc")
    (let ((diags (minh-tests--flymake-diags '(:error)))
          (calls 0))
      (cl-letf (((symbol-function 'flymake-diagnostics)
                 (lambda (&rest _) (cl-incf calls) diags)))
        (prot-modeline--flymake-count)
        (insert "d")
        (prot-modeline--flymake-count)
        (should (= calls 2))))))

(ert-deftest minh-modeline/flymake-count-values ()
  (with-temp-buffer
    (insert "abc")
    (let ((diags (minh-tests--flymake-diags '(:error :error :warning :note :note :note))))
      (cl-letf (((symbol-function 'flymake-diagnostics) (lambda (&rest _) diags)))
        (should (equal (prot-modeline--flymake-count) '(2 1 3)))
        (should (equal (substring-no-properties (prot-modeline--flymake-segment)) " [2 1 3]"))))))

(ert-deftest minh-modeline/flymake-invalidate-registered ()
  (should (advice-member-p #'prot-modeline--flymake-invalidate 'flymake--publish-diagnostics))
  (should (memq #'prot-modeline--flymake-invalidate flymake-mode-hook)))

;;; m--glyph

(defmacro minh-tests--with-glyph (displayable &rest body)
  "Run BODY with a fresh glyph cache and `char-displayable-p' returning DISPLAYABLE."
  (declare (indent 1))
  `(let ((m--glyph-cache (make-hash-table :test #'equal)))
     (cl-letf (((symbol-function 'char-displayable-p) (lambda (_char) ,displayable)))
       ,@body)))

(ert-deftest minh-glyph/emoji-when-displayable ()
  (minh-tests--with-glyph t
    (should (equal (m--glyph "✱" "* ") "✱"))))

(ert-deftest minh-glyph/fallback-when-not-displayable ()
  (minh-tests--with-glyph nil
    (should (equal (m--glyph "✱" "* ") "* "))))

(ert-deftest minh-glyph/caches-per-terminal ()
  (let ((m--glyph-cache (make-hash-table :test #'equal))
        (calls 0))
    (cl-letf (((symbol-function 'char-displayable-p) (lambda (_char) (cl-incf calls) t)))
      (m--glyph "✱" "* ")
      (m--glyph "✱" "* ")
      (should (= calls 1))
      (cl-letf (((symbol-function 'terminal-coding-system) (lambda (&rest _) 'iso-latin-1)))
        (m--glyph "✱" "* ")
        (should (= calls 2))))))

(ert-deftest minh-glyph/negative-result-is-cached ()
  (let ((m--glyph-cache (make-hash-table :test #'equal))
        (calls 0))
    (cl-letf (((symbol-function 'char-displayable-p) (lambda (_char) (cl-incf calls) nil)))
      (should (equal (m--glyph "🔒" "RO ") "RO "))
      (should (equal (m--glyph "🔒" "RO ") "RO "))
      (should (= calls 1)))))

;;; modeline glyphs

(defmacro minh-tests--with-file-buffer (&rest body)
  "Run BODY in a buffer visiting a temp file, then kill it and delete the file."
  (declare (indent 0))
  `(let* ((file (make-temp-file "minh-modeline"))
          (buf (find-file-noselect file)))
     (unwind-protect
         (with-current-buffer buf ,@body)
       (kill-buffer buf)
       (delete-file file))))

(defun minh-tests--modeline-segment ()
  "Evaluate the file and branch segment of the default mode line in the current buffer.
`format-mode-line' yields \"\" under batch, so the segment form is evaluated directly."
  (eval (cadr (nth 1 (default-value 'mode-line-format))) t))

(ert-deftest minh-modeline/fallback-glyphs ()
  (minh-tests--with-glyph nil
    (minh-tests--with-file-buffer
      (set-buffer-modified-p t)
      (setq buffer-read-only t prot-modeline--branch "main")
      (let ((line (minh-tests--modeline-segment)))
        (should (string-search "* " line))
        (should (string-search "RO " line))
        (should (string-search "git:main" line))
        (dolist (glyph '("🌿" "🔒" "✱" "📄" "📁"))
          (should-not (string-search glyph line)))))))

(ert-deftest minh-modeline/emoji-glyphs ()
  (minh-tests--with-glyph t
    (minh-tests--with-file-buffer
      (set-buffer-modified-p t)
      (setq buffer-read-only t prot-modeline--branch "main")
      (let ((line (minh-tests--modeline-segment)))
        (should (string-search "✱" line))
        (should (string-search "🔒" line))
        (should (string-search "🌿main" line))))))

(ert-deftest minh-modeline/branch-cache-has-no-glyph ()
  (minh-tests--with-file-buffer
    (cl-letf (((symbol-function 'vc-backend) (lambda (_file) 'Git))
              ((symbol-function 'vc-git--symbolic-ref) (lambda (_file) "main")))
      (prot-modeline--update-branch))
    (should (equal (substring-no-properties prot-modeline--branch) "main"))
    (should-not (string-search "🌿" prot-modeline--branch))))

;;; gis command layer: progress filter, finish reporting and running commands

(defmacro minh-tests--capture-messages (var &rest body)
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

(defmacro minh-tests--with-gis-command (buffer &rest body)
  "Run BODY with BUFFER a fresh gis status buffer on a temp root, refresh stubbed."
  (declare (indent 1))
  `(minh-tests--with-gis-root root
     (let ((gis-auto-fetch-interval nil)
           (,buffer (gis--status-buffer root t)))
       (unwind-protect
           (cl-letf (((symbol-function 'gis--status-refresh) #'ignore))
             ,@body)
         (when (buffer-live-p ,buffer) (kill-buffer ,buffer))))))

(defun minh-tests--gis-wait (pred)
  "Pump process output until PRED returns non-nil, or fail after 10 seconds."
  (with-timeout (10 (error "Timed out waiting for the gis command"))
    (while (not (funcall pred))
      (accept-process-output nil 0.05))))

(defun minh-tests--gis-idle-p (buffer)
  "Non-nil once BUFFER has no gis command process left."
  (null (buffer-local-value 'gis--command-process buffer)))

(defun minh-tests--gis-run-sh (buffer script label)
  "Run SCRIPT with sh as the gis program, in BUFFER as LABEL, and wait for it to end."
  (let ((gis-program "sh"))
    (gis--run-command (list "-c" script) label buffer))
  (minh-tests--gis-wait (lambda () (minh-tests--gis-idle-p buffer))))

(ert-deftest minh-gis/progress-filter-applies-the-newest-snapshot ()
  (minh-tests--with-gis-command buffer
    (funcall (gis--make-progress-filter buffer) nil
             (concat "{\"alpha\":{\"status\":\"running\"}}\n"
                     "{\"alpha\":{\"status\":\"done\"},\"beta\":{\"status\":\"running\"}}\n"))
    (should (equal (buffer-local-value 'gis--progress buffer)
                   '(("alpha" . "done") ("beta" . "running"))))))

(ert-deftest minh-gis/progress-filter-waits-for-the-end-of-a-line ()
  (minh-tests--with-gis-command buffer
    (let ((filter (gis--make-progress-filter buffer)))
      (funcall filter nil "{\"alpha\":{\"sta")
      (should-not (buffer-local-value 'gis--progress buffer))
      (funcall filter nil "tus\":\"failed\"}}\n")
      (should (equal (buffer-local-value 'gis--progress buffer) '(("alpha" . "failed")))))))

(ert-deftest minh-gis/progress-filter-keeps-non-json-lines-as-the-log ()
  (minh-tests--with-gis-command buffer
    (funcall (gis--make-progress-filter buffer) nil
             "WARNING: beta timed out\n{\"beta\":{\"status\":\"failed\"}}\nERROR: gamma\n")
    (should (equal (buffer-local-value 'gis--command-log buffer)
                   '("WARNING: beta timed out" "ERROR: gamma")))
    (should (equal (buffer-local-value 'gis--progress buffer) '(("beta" . "failed"))))))

(ert-deftest minh-gis/finish-keeps-only-final-module-states ()
  (minh-tests--with-gis-command buffer
    (with-current-buffer buffer
      (setq gis--progress '(("alpha" . "done") ("beta" . "running") ("gamma" . "failed"))))
    (minh-tests--capture-messages _messages
      (gis--command-finished buffer "fetch" 0 ""))
    (should (equal (buffer-local-value 'gis--progress buffer)
                   '(("alpha" . "done") ("gamma" . "failed"))))))

(ert-deftest minh-gis/finish-success-reports-and-refreshes ()
  (minh-tests--with-gis-command buffer
    (let (refreshed)
      (cl-letf (((symbol-function 'gis--status-refresh) (lambda (&rest _) (setq refreshed t))))
        (should (equal (minh-tests--capture-messages messages
                         (gis--command-finished buffer "fetch" 0 ""))
                       '("gis fetch finished.")))
        (should refreshed)))))

(ert-deftest minh-gis/finish-success-with-warnings-reports-them ()
  (minh-tests--with-gis-command buffer
    (with-current-buffer buffer (setq gis--command-log '("WARNING: beta timed out")))
    (should (equal (minh-tests--capture-messages messages
                     (gis--command-finished buffer "fetch" 0 ""))
                   '("gis fetch finished: WARNING: beta timed out")))))

(ert-deftest minh-gis/finish-failure-quotes-stdout-without-stderr ()
  (minh-tests--with-gis-command buffer
    (should (equal (minh-tests--capture-messages messages
                     (gis--command-finished buffer "push" 1 "rejected\n"))
                   '("gis push failed (status 1): rejected")))))

(ert-deftest minh-gis/finish-failure-prefers-the-stderr-log ()
  (minh-tests--with-gis-command buffer
    (with-current-buffer buffer (setq gis--command-log '("ERROR: no remote")))
    (should (equal (minh-tests--capture-messages messages
                     (gis--command-finished buffer "push" 2 "ignored stdout"))
                   '("gis push failed (status 2): ERROR: no remote")))))

(ert-deftest minh-gis/run-command-success-runs-the-program-and-refreshes ()
  (minh-tests--with-gis-command buffer
    (let (refreshed)
      (cl-letf (((symbol-function 'gis--status-refresh) (lambda (&rest _) (setq refreshed t))))
        (should (equal (minh-tests--capture-messages messages
                         (minh-tests--gis-run-sh buffer "exit 0" "fetch"))
                       '("gis fetch finished.")))
        (should refreshed)))
    (should (minh-tests--gis-idle-p buffer))
    (should-not (buffer-local-value 'gis--command-label buffer))))

(ert-deftest minh-gis/run-command-failure-reports-the-exit-status ()
  (minh-tests--with-gis-command buffer
    (should (equal (minh-tests--capture-messages messages
                     (minh-tests--gis-run-sh buffer "echo conflict; exit 3" "rebase"))
                   '("gis rebase failed (status 3): conflict")))))

(ert-deftest minh-gis/second-command-while-running-is-refused ()
  (minh-tests--with-gis-command buffer
    (let ((gis-program "sh"))
      (gis--run-command '("-c" "sleep 30") "fetching" buffer))
    (let ((proc (buffer-local-value 'gis--command-process buffer)))
      (unwind-protect
          (let ((err (should-error (gis--call-gis-function '("pull") "pulling") :type 'user-error)))
            (should (string-match-p "gis fetching is already running" (cadr err))))
        (minh-tests--capture-messages _messages
          (signal-process proc 'kill)
          (minh-tests--gis-wait (lambda () (minh-tests--gis-idle-p buffer))))))))

(ert-deftest minh-gis/shell-command-success-reports-finished ()
  (minh-tests--with-gis-command buffer
    (should (equal (minh-tests--capture-messages messages
                     (gis--call-gis-shell "true" "rm")
                     (minh-tests--gis-wait (lambda () (minh-tests--gis-idle-p buffer))))
                   '("gis rm..." "gis rm finished.")))))

(ert-deftest minh-gis/shell-command-failure-reports-its-status ()
  (minh-tests--with-gis-command buffer
    (should (equal (minh-tests--capture-messages messages
                     (gis--call-gis-shell "exit 3" "rm")
                     (minh-tests--gis-wait (lambda () (minh-tests--gis-idle-p buffer))))
                   '("gis rm..." "gis rm failed (status 3)")))))

;;; utils, auto-modes, pulsar, flymake and real-buffer config

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(th-load-core)

(defvar doom-first-input-hook nil)
(defvar doom-real-buffer-p nil)
(defvar pulsar-pulse-functions nil)
(defvar pulsar-resolve-pulse-function-aliases t)

(defun minh-tests--config-text (rel)
  "The text of REL, relative to the config dir."
  (with-temp-buffer
    (insert-file-contents (expand-file-name rel (tcd-config-dir)))
    (buffer-string)))

(defconst minh-tests--old-helper-names
  '("mm--get-file-names" "m--open-lines" "m--drag-line" "m--truncate-my-project-path"))

(ert-deftest minh-utils/old-helper-names-are-gone-from-config ()
  (let (hits)
    (dolist (file (directory-files-recursively (tcd-config-dir) ""))
      (with-temp-buffer
        (insert-file-contents file)
        (dolist (name minh-tests--old-helper-names)
          (goto-char (point-min))
          (when (search-forward name nil t)
            (push (format "%s: %s" file name) hits)))))
    (should-not hits)))

(ert-deftest minh-utils/renamed-helpers-are-defined ()
  (dolist (fn '(m-get-file-names m-truncate-my-project-path m-open-lines m-drag-line
                m-mark-real-buffer-h))
    (should (fboundp fn))))

(defun minh-tests--auto-mode (file)
  (assoc-default file auto-mode-alist #'string-match-p))

(ert-deftest minh-majormodes/module-registers-its-auto-mode-entries ()
  (let ((auto-mode-alist auto-mode-alist))
    (load (expand-file-name "modules/minh/majormodes/config.el" (tcd-config-dir)) nil t)
    (should (eq (minh-tests--auto-mode "/p/deploy.ps1") 'm-powershell-mode))
    (should (eq (minh-tests--auto-mode "/p/tool.psm1") 'm-powershell-mode))
    (should (eq (minh-tests--auto-mode "/p/api.proto") 'm-proto-mode))
    (should (eq (minh-tests--auto-mode "/p/Containerfile") 'containerfile-mode))
    (should (eq (minh-tests--auto-mode "/p/Dockerfile.prod") 'containerfile-mode))))

(ert-deftest minh-majormodes/root-config-no-longer-registers-them ()
  (let ((text (minh-tests--config-text "config.el")))
    (dolist (mode '("m-powershell-mode" "m-proto-mode" "containerfile-mode"))
      (should-not (string-match-p (regexp-quote mode) text)))))

(defconst minh-tests--pulsar-functions
  '(+lookup/definition +lookup/implementations
    +workspace/switch-to-0 +workspace/switch-to-1 +workspace/switch-to-2
    +workspace/switch-to-3 +workspace/switch-to-4 +workspace/switch-to-5
    +workspace/switch-to-6 +workspace/switch-to-7 +workspace/switch-to-8
    kill-current-buffer evil-jump-backward evil-jump-forward evil-jump-item
    evil-window-down evil-window-up evil-window-left evil-window-right
    evil-window-top evil-window-middle evil-window-bottom find-file
    consult-bookmark keyboard-quit evil-switch-to-windows-last-buffer))

(ert-deftest minh-pulsar/root-config-no-longer-enables-pulsar ()
  (should-not (string-match-p "pulsar-global-mode" (minh-tests--config-text "config.el"))))

(defun minh-tests--load-pulsar-config ()
  "Load the pulsar module config with `pulsar' provided, so its `with-eval-after-load' runs.
Return how many times the config resolved pulse function aliases."
  (let ((had (featurep 'pulsar))
        ;; Hooks from earlier loads would otherwise run again on `provide'.
        (after-load-alist nil)
        (resolutions 0))
    (unless had (provide 'pulsar))
    (unwind-protect
        (cl-letf (((symbol-function 'pulsar-resolve-function-aliases)
                   (lambda () (cl-incf resolutions))))
          (load (expand-file-name "modules/minh/pulsar/config.el" (tcd-config-dir)) nil t))
      (unless had (setq features (delq 'pulsar features))))
    resolutions))

(ert-deftest minh-pulsar/module-enables-global-mode-on-first-input ()
  (let ((doom-first-input-hook nil))
    (minh-tests--load-pulsar-config)
    (should (memq #'pulsar-global-mode doom-first-input-hook))))

(ert-deftest minh-pulsar/config-skips-the-alias-scan-and-resolves-once ()
  (let ((pulsar-resolve-pulse-function-aliases t)
        (pulsar-pulse-functions nil))
    (should (= (minh-tests--load-pulsar-config) 1))
    (should-not pulsar-resolve-pulse-function-aliases)))

(ert-deftest minh-pulsar/pulse-functions-keep-the-workspace-and-jump-commands ()
  (let ((pulsar-pulse-functions nil))
    (minh-tests--load-pulsar-config)
    ;; `add-to-list' prepends, so the final list is the reverse of the order it was built in.
    (should (equal pulsar-pulse-functions (reverse minh-tests--pulsar-functions)))))

(ert-deftest minh-eglot/flymake-bang-suppressed-for-every-diagnostic-type ()
  (require 'flymake)
  (require 'eglot)
  (let ((flymake-indicator-type 'margins))
    (load (expand-file-name "modules/minh/eglot/config.el" (tcd-config-dir)) nil t)
    (dolist (type '(flymake-error flymake-warning flymake-note
                    eglot-error eglot-warning eglot-note))
      (let ((cell (assq 'before-string (get type 'flymake-overlay-control))))
        (should cell)
        (should-not (cdr cell))))
    (should-not flymake-indicator-type)))

(ert-deftest minh-eglot/root-config-no-longer-touches-flymake ()
  (should-not (string-match-p "flymake" (minh-tests--config-text "config.el"))))

(ert-deftest minh-real-buffer/helper-marks-only-the-current-buffer ()
  (with-temp-buffer
    (m-mark-real-buffer-h)
    (should (buffer-local-value 'doom-real-buffer-p (current-buffer)))
    (should-not (default-value 'doom-real-buffer-p))))

(ert-deftest minh-real-buffer/mode-hooks-use-the-helper ()
  (dolist (rel '("modules/minh/gis/config.el" "modules/minh/keybindings/config.el"))
    (let ((text (minh-tests--config-text rel)))
      (should (string-match-p "#'m-mark-real-buffer-h" text))
      (should-not (string-match-p "setq-local[ \t\n]+doom-real-buffer-p" text)))))

;;; minh-modules-tests.el ends here
