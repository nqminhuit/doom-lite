;;; minh/gis/autoload/status.el -*- lexical-binding: t; -*-

(require 'ansi-color)
(require 'vtable)
(require 'gis-run (expand-file-name "run" (file-name-directory (macroexp-file-name))))
(require 'gis-render (expand-file-name "render" (file-name-directory (macroexp-file-name))))

;; Defined in config.el, which Doom loads eagerly, and filled in by the
;; keybindings module.
(defvar gis-status-vtable-map)

(defconst gis-mode-name "gis-mode"
  "Mode line lighter for `gis-status-mode'.")

(define-derived-mode gis-status-mode special-mode gis-mode-name)

;;; The status buffer
;;
;; One buffer per root, matched on `gis--root' (buffer names can collide across roots).

(defun gis--status-buffer (root &optional create)
  "The status buffer reporting on ROOT, made when CREATE and there is none."
  (or (seq-find (lambda (buffer)
                  (with-current-buffer buffer
                    (and (derived-mode-p 'gis-status-mode)
                         (equal gis--root root))))
                (buffer-list))
      (when create
        (with-current-buffer
            (generate-new-buffer
             (format "*gis: %s*"
                     (file-name-nondirectory (directory-file-name root))))
          ;; The mode first: it runs `kill-all-local-variables'.
          (gis-status-mode)
          (setq-local gis--root root)
          ;; Leave `buffer-file-name' unset: this buffer visits no file, and setting it
          ;; makes Emacs offer to save it and vc look for a branch.
          (setq-local default-directory root)
          (setq-local revert-buffer-function
                      (lambda (&rest _) (gis--status-reload)))
          (when gis-auto-fetch-interval
            (setq-local gis--fetch-timer
                        (run-with-timer gis-auto-fetch-interval gis-auto-fetch-interval
                                         #'gis--auto-fetch (current-buffer)))
            ;; Local and one-shot: the buffer is being killed anyway, so
            ;; nothing else needs this hook afterward.
            (add-hook 'kill-buffer-hook
                      (lambda ()
                        (when (timerp gis--fetch-timer)
                          (cancel-timer gis--fetch-timer)))
                      nil t))
          (current-buffer)))))

(defun gis--status-refresh (&optional buffer)
  "Re-run `gis status' into BUFFER, current by default, displaying nothing.
Sentinels call this rather than `gis/status', which would take over
whatever window is selected whenever the command happens to finish."
  (with-current-buffer (or buffer (current-buffer))
    (gis-status-init '("status" "--format=json"))))

(defun gis--status-reload ()
  "Refresh the current status buffer, dropping the last command's markers."
  (setq gis--progress nil)
  (gis--status-refresh))

;;;###autoload
(defun gis/status ()
  "Show the status of every gis module of the current project as a table."
  (interactive)
  (let ((root (gis--get-gis-marker)))
    ;; Unlike `switch-to-buffer', obeys `display-buffer-alist', where the
    ;; popup rule in config.el lives.
    (pop-to-buffer-same-window (gis--status-buffer root t))
    (gis--status-reload)))

(defun gis--call-outside-panel (fn)
  "Call FN from the last ordinary window when a dedicated one is selected.
In the status popup, `find-file' would open inside it and magit would split
the code window.  FN keeps the current `default-directory'."
  (let ((dir default-directory)
        (window (and (window-dedicated-p) (get-mru-window nil nil t))))
    (when window (select-window window))
    (let ((default-directory dir))
      (funcall fn))))

(defun gis--anchored-panel ()
  "The status panel, when it is the frame's left-most full-height column."
  (when-let* ((window (window-child (frame-root-window))))
    (and (eq (window-parameter window 'window-side) 'left)
         (window-live-p window)
         (window-next-sibling window)
         (with-current-buffer (window-buffer window)
           (derived-mode-p 'gis-status-mode))
         window)))

(defun gis--beside-panel-a (make buffer &rest args)
  "Open a new side window beside the anchored status panel, not around it.
Doom's popups always split the frame root, which would push the panel inward
or under a bottom popup.  Leans on the window.el internal Doom also rebinds."
  (let ((panel (gis--anchored-panel)))
    (if (or (null panel)
            (with-current-buffer buffer (derived-mode-p 'gis-status-mode)))
        (apply make buffer args)
      (cl-letf (((symbol-function 'window--make-major-side-window-next-to)
                 (lambda (_side) (window-next-sibling panel))))
        (apply make buffer args)))))

(advice-add 'window--make-major-side-window :around #'gis--beside-panel-a)

;;;###autoload
(defun gis/eshell ()
  "`project-eshell' for the current project, outside the status panel."
  (interactive)
  (gis--call-outside-panel #'project-eshell))

(define-obsolete-function-alias 'gis/status-one-line #'gis/status "2026-08-26"
  "The one line and the expanded view were replaced by a single table.")

(defun gis-status-init (args)
  "Fill the current gis status buffer by running gis with ARGS asynchronously."
  (when gis--root (setq-local default-directory gis--root))
  (let ((module (gis--module-at-point)))
    (setq header-line-format (format "Running %s %s..."
                                     gis-program (string-join args " ")))
    (force-mode-line-update)
    (gis--run args
              (lambda (stdout stderr status)
                (gis--render-status stdout stderr status module)))))

;;; Running a gis command
;;
;; Never displays a buffer (a sentinel must not steal the window); results land in
;; the root's status buffer.  Arguments are a list, so no shell quoting.

(defun gis--progress-parse (line)
  "Parse LINE, one `--progress' snapshot, into an alist of module to state.
Returns nil for gis's own ERROR and WARNING lines, which share the stream."
  (when (string-prefix-p "{" line)
    (condition-case nil
        (mapcar (lambda (entry)
                  (cons (symbol-name (car entry))
                        (alist-get 'status (cdr entry))))
                (json-parse-string line :object-type 'alist :array-type 'list))
      (error nil))))

(defun gis--apply-progress (snapshot)
  "Redraw the rows of `gis--table' whose state changed in SNAPSHOT."
  (when gis--table
    (gis--with-window
     (current-buffer)
     (lambda ()
       (save-excursion
         ;; `vtable-beginning-of-table' needs point on text carrying the table.
         (goto-char (point-min))
         (dolist (module (vtable-objects gis--table))
           (let ((state (gis--progress-state module snapshot)))
             (unless (equal state (plist-get module :progress))
               (plist-put module :progress state)
               (vtable-update-object gis--table module)))))))))

(defun gis--log-lines (lines)
  "Those of the stderr LINES worth reporting: neither blank nor a snapshot."
  (seq-remove (lambda (line)
                (or (string-prefix-p "{" line)
                    (string-empty-p (string-trim line))))
              lines))

(defun gis--drain (proc)
  "Give PROC, if still live, up to 0.1 s to deliver its remaining output."
  (let ((deadline (+ (float-time) 0.1)))
    (while (and (process-live-p proc) (< (float-time) deadline))
      ;; An integer JUST-THIS-ONE holds timers off: auto-fetch must not start here.
      (accept-process-output proc 0.01 nil 1))))

(defun gis--make-progress-filter (buffer)
  "Return a stderr filter feeding the marker column of BUFFER's table.
Each line is a snapshot of every module, so only the newest one matters."
  (let ((pending ""))
    (lambda (_proc output)
      (let* ((lines (split-string (concat pending output) "\n"))
             (complete (butlast lines)))
        ;; What followed the last newline: a partial line, or "".
        (setq pending (car (last lines)))
        (when (and complete (buffer-live-p buffer))
          (with-current-buffer buffer
            (setq gis--command-log
                  (nconc gis--command-log (gis--log-lines complete)))
            (when-let* ((snapshot (seq-some #'gis--progress-parse
                                            (reverse complete))))
              (setq gis--progress snapshot)
              (gis--apply-progress snapshot))))))))

(defun gis--command-start (buffer label)
  "Mark BUFFER, when there is one, as running a gis command doing LABEL."
  (when buffer
    (with-current-buffer buffer
      (setq gis--command-label label
            gis--command-log nil
            gis--progress nil)
      (setq-local mode-line-process (format " %s" label))
      (force-mode-line-update)
      ;; A command with no progress stream would otherwise leave the last
      ;; one's markers standing for its whole run.
      (gis--apply-progress nil))))

(defun gis--command-finished (buffer label status fallback &optional log)
  "Report the exit of the LABEL command with STATUS and refresh BUFFER.
FALLBACK is its stdout, quoted only when stderr said nothing.
LOG is the stderr lines, used when there is no live BUFFER to hold them."
  (let ((log (if (buffer-live-p buffer)
                 (buffer-local-value 'gis--command-log buffer)
               log)))
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (setq gis--command-process nil
              gis--command-label nil)
        (setq-local mode-line-process nil)
        (force-mode-line-update)
        ;; The stderr pipe is a process of its own and is deleted with the
        ;; command, so its last snapshot can be lost.  A module left mid-flight
        ;; would then keep its marker for good, the states now outliving the
        ;; command -- drop what did not reach a final state instead.
        (setq gis--progress
              (seq-filter (lambda (state)
                            (member (cdr state) '("done" "failed")))
                          gis--progress))
        (gis--status-refresh)))
    (let ((warnings (string-trim (string-join log "\n"))))
      (cond
       ((/= status 0)
        (let ((text (string-trim (string-join (or log (list fallback)) "\n"))))
          (message "gis %s failed (status %d)%s" label status
                   (if (string-empty-p text)
                       ""
                     (concat ": " (ansi-color-apply text))))))
       ;; gis exits 0 after aborting whatever it could not finish inside
       ;; `module_timeout_seconds', so a clean status is not a clean run: the
       ;; aborted modules were never fetched, and their rows go on showing
       ;; what they showed before.
       ((not (string-empty-p warnings))
        (message "gis %s finished: %s" label (ansi-color-apply warnings)))
       (t (message "gis %s finished." label))))))

(defun gis--run-command (args label buffer)
  "Run `gis-program' with ARGS, reporting progress into BUFFER as LABEL.
The streams are kept apart because `--progress' writes to stderr; stdout
is collected only so that a failure has something to quote.  Without a
BUFFER to filter into, stderr stays in its own buffer until the exit."
  (gis--command-start buffer label)
  (let* ((out (generate-new-buffer " *gis-command-stdout*"))
         (err (generate-new-buffer " *gis-command-stderr*"))
         (proc (make-process
                :name "gis-command"
                :buffer out
                :command (cons gis-program args)
                :connection-type 'pipe
                :noquery t
                :stderr err
                :sentinel
                (lambda (proc _event)
                  (unless (process-live-p proc)
                    (gis--drain (get-buffer-process err))
                    (let ((status (process-exit-status proc))
                          (stdout (with-current-buffer out (buffer-string)))
                          (log (with-current-buffer err
                                 (gis--log-lines
                                  (split-string (buffer-string) "\n")))))
                      (gis--discard-buffer out)
                      (gis--discard-buffer err)
                      (gis--command-finished buffer label status stdout log)))))))
    ;; As in `gis--run': the `:stderr' process inherits neither `:noquery'
    ;; nor silence about finishing.
    (when-let* ((errproc (get-buffer-process err)))
      (set-process-query-on-exit-flag errproc nil)
      (set-process-sentinel errproc #'ignore)
      (when buffer
        (set-process-filter errproc (gis--make-progress-filter buffer))))
    (when buffer
      (with-current-buffer buffer (setq gis--command-process proc)))
    proc))

(defun gis--auto-fetch (buffer)
  "Run `gis fetch' in BUFFER unless a command is already running there.
Called from `gis--fetch-timer'; skips silently rather than erroring, since
there is no interactive context to report a `user-error' to."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (unless (process-live-p gis--command-process)
        (gis--run-command '("fetch" "--progress") "auto-fetching" buffer)))))

(defun gis--command-buffer (root)
  "The status buffer of ROOT, refusing while a command is running in it.
Nil when there is none, in which case the command runs unwatched."
  (let ((buffer (gis--status-buffer root)))
    (when (and buffer
               (process-live-p (buffer-local-value 'gis--command-process buffer)))
      (user-error "gis %s is already running in %s"
                  (buffer-local-value 'gis--command-label buffer)
                  (buffer-name buffer)))
    buffer))

(defun gis--call-gis-function (args label &optional no-progress)
  "Run `gis' with ARGS for the current project, reported as LABEL.
Appends `--progress' for the marker column unless NO-PROGRESS."
  (let* ((root (gis--get-gis-marker))
         (buffer (gis--command-buffer root))
         (default-directory root))
    (gis--run-command (if no-progress args (append args '("--progress")))
                      label buffer)
    (message "gis %s..." label)))

(defun gis--call-gis-shell (cmd label)
  "Run the shell command CMD for the current project, reported as LABEL.
`gis rm' has no flag to skip its prompt, so it still needs a `yes |'
pipeline -- and with a shell in the way, no stderr to read progress from."
  (let* ((root (gis--get-gis-marker))
         (buffer (gis--command-buffer root))
         (default-directory root))
    (gis--command-start buffer label)
    (let ((proc (start-process-shell-command "gis-command" nil cmd)))
      (set-process-query-on-exit-flag proc nil)
      (set-process-sentinel
       proc
       (lambda (proc _event)
         (unless (process-live-p proc)
           (gis--command-finished buffer label (process-exit-status proc) ""))))
      (when buffer
        (with-current-buffer buffer (setq gis--command-process proc))))
    (message "gis %s..." label)))

(provide 'gis-status)
