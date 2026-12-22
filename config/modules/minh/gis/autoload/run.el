;;; minh/gis/autoload/run.el -*- lexical-binding: t; -*-

;; Siblings `require' their predecessors by path (run, render, status, commands,
;; transients), so loading any cookie'd entry point pulls in what it calls.

(require 'cl-lib)
;; For `string-trim' and friends.
(require 'subr-x)

(defgroup gis nil
  "Drive the gis CLI over several git repositories at once."
  :group 'tools
  :prefix "gis-")

;; The status document carries no colors -- the CLI colors its *text* output
;; from these same two settings in ~/.config/gis.config, so the table has to
;; know them to keep the branch colors meaning the same thing.
(defcustom gis-default-branches '("master" "main" "develop")
  "Branch names to display as a module's default branch.
Mirrors the `default_branches' key of ~/.config/gis.config."
  :type '(repeat string))

(defcustom gis-feature-branch-prefixes '("feature/")
  "Prefixes marking a branch as a feature branch.
Mirrors the `feature_branch_prefixes' key of ~/.config/gis.config."
  :type '(repeat string))

(defcustom gis-auto-fetch-interval 300
  "Seconds between automatic `gis fetch' runs in an open status buffer.
Nil disables the automatic fetch."
  :type '(choice (const :tag "Disabled" nil) integer))

(defcustom gis-config-file
  (expand-file-name "gis.config" (or (getenv "XDG_CONFIG_HOME") "~/.config"))
  "The gis CLI's own config file, read to keep the branch colors in sync."
  :type 'file)

(defvar gis--config-cache nil
  "Cons of `gis-config-file's modification time and its parsed alist.")

(defun gis--parse-config (file)
  "Parse FILE, a java properties file, into an alist of key to value list."
  (with-temp-buffer
    (insert-file-contents file)
    (let (alist)
      (while (re-search-forward "^\\([^#=\n]+\\)=\\(.*\\)$" nil t)
        ;; Read both groups first: `string-trim' clobbers the match data.
        (let ((key (match-string 1))
              (value (match-string 2)))
          (push (cons (string-trim key) (split-string value "," t "[ \t]+"))
                alist)))
      alist)))

(defun gis--config (key fallback)
  "Value of KEY in `gis-config-file' as a list, FALLBACK when it has no such key.
A key present in the file *replaces* the fallback rather than adding to
it, which is how GisConfig.java reads this very same file -- so the table
colors branches exactly like the CLI does."
  (let ((mtime (file-attribute-modification-time (file-attributes gis-config-file))))
    (when (and mtime (not (equal mtime (car gis--config-cache))))
      (setq gis--config-cache (cons mtime (gis--parse-config gis-config-file))))
    (if-let* ((entry (assoc key (cdr gis--config-cache))))
        (cdr entry)
      fallback)))

(defun gis--get-gis-marker()
  "Check if current directory belong to a git submodule or gis modules.
Return the root module."
  (unless (executable-find "gis") (user-error "Couldn't find 'gis' in your PATH"))
  ;; Expanded because status buffers are keyed on this string.
  (expand-file-name
   (or (locate-dominating-file default-directory ".gis-modules" )
       (locate-dominating-file default-directory ".gitmodules")
       (user-error "Buffer does not belong to a git submodule!"))))

(defconst gis--module-files
  '((".gis-modules" . "^path = \\(.+\\)$")
    (".gitmodules" . "^[\t ]+path = \\(.+\\)$"))
  "Alist of module list file to the regexp matching a module path in it.")

(defun gis--parse-modules ()
  "Parse module names from .gis-modules or .gitmodules in default-directory.
Prefer .gis-modules over .gitmodules. Signal error if neither exists."
  (if-let* ((entry (seq-find (lambda (entry) (file-exists-p (car entry)))
                             gis--module-files)))
      (with-temp-buffer
        (insert-file-contents (car entry))
        (let (modules)
          (while (re-search-forward (cdr entry) nil t)
            (push (match-string 1) modules))
          (nreverse modules)))
    (user-error "No .gis-modules or .gitmodules found in project root")))

(defconst gis-program "gis")

;;; Running gis
;;
;; Status runs asynchronously so refreshes never block Emacs.  Commands feeding a
;; completion prompt stay synchronous and use `process-lines' (no shell quoting).

(defvar-local gis--process nil
  "The gis process currently populating this buffer, if any.")

(defvar-local gis--root nil
  "Absolute gis root this status buffer reports on.")

(defvar-local gis--command-process nil
  "The fetch, pull or push running for this buffer, if any.
Separate from `gis--process' so a status refresh and a command cannot
cancel each other.")

(defvar-local gis--command-label nil
  "What that command is doing.")

(defvar-local gis--command-log nil
  "Its stderr lines that were not progress snapshots.")

(defvar-local gis--progress nil
  "Newest `--progress' snapshot: an alist of module name to state.
Outlives the command, so its markers stay on the rows until the next one
or a manual refresh.")

(defvar-local gis--fetch-timer nil
  "Timer that periodically runs `gis fetch' in this status buffer, if any.")

;; Survive the `kill-all-local-variables' done by `gis-status-mode'.
(dolist (symbol '(gis--process gis--root gis--command-process
                  gis--command-label gis--command-log gis--progress
                  gis--fetch-timer))
  (put symbol 'permanent-local t))

(defun gis--discard-buffer (buffer)
  "Kill BUFFER, first deleting whatever process still holds it.
The stderr pipe is a process of its own, and killing a buffer that a live
process is attached to prompts."
  (when (buffer-live-p buffer)
    (when-let* ((proc (get-buffer-process buffer)))
      (delete-process proc))
    (kill-buffer buffer)))

(defun gis--run (args callback)
  "Run `gis-program' with ARGS asynchronously for the current buffer.
CALLBACK is called in that buffer with stdout, stderr and the exit
status.  Cancels any run still in flight, so holding down the refresh key
cannot pile up processes.

The two streams are kept apart because the status output is JSON: gis
writes a warning per troubled module to stderr, which would otherwise be
spliced into the middle of the document and make it unparsable."
  (let ((buf (current-buffer)))
    (when (process-live-p gis--process)
      (set-process-sentinel
       gis--process
       (lambda (proc _event)
         (unless (process-live-p proc)
           (gis--discard-buffer (process-buffer proc))
           (gis--discard-buffer (process-get proc 'gis-stderr)))))
      (delete-process gis--process))
    (let ((out (generate-new-buffer " *gis-stdout*"))
          (err (generate-new-buffer " *gis-stderr*")))
      (setq gis--process
            (make-process
             :name "gis"
             :buffer out
             :command (cons gis-program args)
             :connection-type 'pipe
             :noquery t
             :stderr err
             :sentinel
             (lambda (proc _event)
               (unless (process-live-p proc)
                 (let ((stdout (with-current-buffer out (buffer-string)))
                       (stderr (with-current-buffer err (buffer-string)))
                       (status (process-exit-status proc)))
                   (gis--discard-buffer out)
                   (gis--discard-buffer err)
                   (when (buffer-live-p buf)
                     (with-current-buffer buf
                       (setq gis--process nil)
                       (funcall callback stdout stderr status))))))))
      (process-put gis--process 'gis-stderr err)
      ;; `:stderr' spawns a process of its own, which neither inherits
      ;; `:noquery' nor stays quiet about finishing.
      (when-let* ((errproc (get-buffer-process err)))
        (set-process-query-on-exit-flag errproc nil)
        (set-process-sentinel errproc #'ignore)))))

(defun gis--read-branch (prompt &optional require-match)
  "Read a branch, prompting with PROMPT and offering the local branches gis knows.
Unless REQUIRE-MATCH, any name is accepted, e.g. a branch that exists only on origin."
  (let* ((completion-ignore-case t)
         (default-directory (gis--get-gis-marker))
         (branch (completing-read prompt (gis--branches) nil require-match)))
    (when (string-blank-p branch)
      (user-error "No branch given"))
    branch))

(defun gis--branches ()
  "Return the branch names known to gis, for completion.
Synchronous by necessity -- the caller prompts with the result."
  (let ((default-directory (gis--get-gis-marker)))
    (condition-case err
        ;; gis prints several branches per line.
        (mapcan #'split-string
                (process-lines gis-program "branches" "--no-module-name"))
      (error (user-error "Could not list gis branches: %s"
                         (error-message-string err))))))

(provide 'gis-run)
