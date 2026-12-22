;;; minh/gis/autoload/commands.el -*- lexical-binding: t; -*-

(require 'gis-status (expand-file-name "status" (file-name-directory (macroexp-file-name))))

(defvar m--file-name-separator)
(declare-function m--consult-read-files "../../utils/autoload" (candidates &rest options))

;;;###autoload
(defun gis/magit-status-at-point()
  "Open `magit-status' for the module of the row at point."
  (interactive)
  (let* ((object (or (vtable-current-object) (user-error "No module at point")))
         (dir (expand-file-name (or (plist-get object :dir) ".") (gis--get-gis-marker))))
    (gis--call-outside-panel
     (lambda ()
       ;; Over another module's magit, Doom's display function would split the
       ;; code window rather than replace it.
       (let ((display-buffer-overriding-action
              '((display-buffer-reuse-window display-buffer-same-window))))
         (magit-status-setup-buffer dir))))))

;;;###autoload
(defun gis/magit-status-or-status ()
  "`magit-status', except inside a gis buffer, where `SPC g g' refreshes it.
`default-directory' there is the gis root, not a module -- opening magit on
it is never useful, and `RET'/`gis/magit-status-at-point' already covers
the module at point."
  (interactive)
  (if (derived-mode-p 'gis-status-mode)
      (gis/status)
    (call-interactively #'magit-status)))

;;;###autoload
(defun gis/create-branch()
  (interactive)
  (let* ((completion-ignore-case t)
         (default-directory (gis--get-gis-marker))
         (branch-name (read-string "Create branch: "))
         (modules (progn
                    (when (string-blank-p branch-name)
                      (user-error "No branch given"))
                    (completing-read-multiple "Modules (empty for all): "
                                              (gis--parse-modules)
                                              #'prot-common-crm-exclude-selected-p))))
    (gis--call-gis-function (append (list "cb" branch-name) modules)
                            "branching" t)))

;;;###autoload
(defun gis/delete-branch()
  (interactive)
  (let ((branch (gis--read-branch "Branch to delete: " t)))
    (unless (yes-or-no-p (format "Delete branch %s in all modules? " branch))
      (user-error "Aborted"))
    (gis--call-gis-function (list "rm" "-f" branch) "deleting branch")))

;;;###autoload
(defun gis/push(&rest args)
  (interactive)
  (let ((branch-name (gis--read-branch "Branch to push: " t))
        ;; transient hands its arguments back as "-f ", trailing space
        ;; and all, which gis would reject as an argv entry.
        (flags (seq-remove #'string-empty-p
                           (mapcar #'string-trim (flatten-list args)))))
    (when (and (member "-f" flags)
               (not (yes-or-no-p (format "Force-push %s in all modules? " branch-name))))
      (user-error "Aborted"))
    (gis--call-gis-function
     (append (list "push" branch-name "--no-interactive") flags)
     "pushing")))

;;;###autoload
(defun gis/fetch()
  (interactive)
  (gis--call-gis-function '("fetch") "fetching"))

;;;###autoload
(defun gis/pull()
  (interactive)
  (gis--call-gis-function '("pull") "pulling"))

;;;###autoload
(defun gis/yank-branch-name ()
  "Copy the branch of the module of the row at point."
  (interactive)
  (let* ((object (or (vtable-current-object) (user-error "No module at point")))
         (branch (plist-get (plist-get object :branch) :name)))
    (unless branch
      (user-error "No branch reported for module '%s'" (plist-get object :module)))
    (kill-new branch)
    (message "'%s' copied." branch)))

;;;###autoload
(defun gis/remote-prune-origin()
  "Run `git remote prune origin' on each submodule."
  (interactive)
  (gis--call-gis-function '("remote-prune-origin") "pruning"))

;;;###autoload
(defun gis/prune-local-merged-branch()
  "Delete, in every module, local branches already merged into the chosen base branch."
  (interactive)
  (let ((branch-name (gis--read-branch "Delete local branches merged into (all modules): ")))
    (gis--call-gis-function (list "prune" branch-name) "pruning")))

;;;###autoload
(defun gis/checkout (branch)
  "Check out BRANCH in every module."
  (interactive (list (gis--read-branch "Checkout branch: ")))
  (gis--call-gis-function (list "co" branch) "checking out"))

;;;###autoload
(defun gis/rebase-origin (branch)
  "Rebase every module on the tip of origin's BRANCH."
  (interactive (list (gis--read-branch "Rebase on branch: ")))
  (gis--call-gis-function (list "rebase-origin" branch) "rebasing"))

;;;###autoload
(defun gis/rebase-current-origin()
  (interactive)
  (gis--call-gis-function '("rebase-current-origin") "rebasing"))

;;;###autoload
(defun gis/find-modified-files()
  (interactive)
  (require 'consult)
  (let* ((default-directory (gis--get-gis-marker)) ;; FIXME: this changes the modeline directory
         ;; Synchronous: the completion prompt below needs the candidates.
         ;; `process-lines' keeps it off the shell and turns a gis failure
         ;; into an error rather than a list of stderr lines.
         (raw-candidates (or (process-lines gis-program "files")
                             (user-error "No modified files")))
         ;; `gis files' prints module-relative paths, so this is the root
         ;; they are relative to.
         (candidates (m-get-file-names raw-candidates default-directory))
         (selected (m--consult-read-files
                                  candidates
                                  :lookup (lambda (selected &rest _) (cdr (assoc selected candidates)))
                                  :group
                                  (lambda (cand transform)
                                    (if transform
                                        cand
                                      ;; CAND is either shown (property) or raw (separator).
                                      (let ((dir (or (get-text-property 0 'm-file-dir cand)
                                                     (when-let* ((sep (string-search m--file-name-separator cand)))
                                                       (substring cand (1+ sep))))))
                                        ;; A file at the module root has no directory.
                                        (if dir
                                            (upcase (car (file-name-split dir)))
                                          "/"))))
                                  :annotate (m-file-name-affix)
                                  :require-match t
                                  :prompt "Find (modified vc) file: ")))
    (unless selected (user-error "No file selected"))
    (gis--call-outside-panel (lambda () (find-file selected))))
  (setq this-command 'find-file))

(provide 'gis-commands)
