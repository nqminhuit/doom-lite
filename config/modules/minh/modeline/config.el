;;; minh/modeline/config.el --- Description -*- lexical-binding: t; -*-

;; this config is base on Protesilaos' tutorial:
;; config: https://protesilaos.com/codelog/2023-07-29-emacs-custom-modeline-tutorial/

;;; modeline flymake

(defvar-local prot-modeline--flymake-counts nil
  "Cached (TICK ERRORS WARNINGS NOTES) for the current buffer, or nil if stale.")

(defun prot-modeline--flymake-invalidate (&rest _)
  (setq prot-modeline--flymake-counts nil))

(defun prot-modeline--flymake-count ()
  "Return (ERRORS WARNINGS NOTES), recomputed only after a report or an edit.
Flymake has no end-of-report hook, so `flymake--publish-diagnostics' and
`flymake-mode-hook' reset the cache; the modified tick covers deleted text,
whose overlays vanish without a report."
  (let ((tick (buffer-chars-modified-tick)))
    (unless (eq (car prot-modeline--flymake-counts) tick)
      (let ((error-sev (flymake--severity :error))
            (warning-sev (flymake--severity :warning))
            (note-sev (flymake--severity :note))
            (errors 0) (warnings 0) (notes 0))
        (dolist (d (flymake-diagnostics))
          (let ((sev (flymake--severity (flymake-diagnostic-type d))))
            (cond ((= sev error-sev) (cl-incf errors))
                  ((= sev warning-sev) (cl-incf warnings))
                  ((= sev note-sev) (cl-incf notes)))))
        (setq prot-modeline--flymake-counts (list tick errors warnings notes))))
    (cdr prot-modeline--flymake-counts)))

(with-eval-after-load 'flymake
  (advice-add 'flymake--publish-diagnostics :after #'prot-modeline--flymake-invalidate)
  (add-hook 'flymake-mode-hook #'prot-modeline--flymake-invalidate))

(defun prot-modeline--flymake-segment ()
  "Return the Flymake diagnostic counters as a mode line string."
  (pcase-let ((`(,errors ,warnings ,notes) (prot-modeline--flymake-count)))
    (concat " ["
            (mapconcat
             #'identity
             (delq nil
                   (list (unless (zerop errors)
                           (propertize (format "E%d" errors) 'face 'error))
                         (unless (zerop warnings)
                           (propertize (format "W%d" warnings) 'face 'warning))
                         (unless (zerop notes)
                           (propertize (format "N%d" notes) 'face 'success))))
             " ")
            "]")))

(defvar-local prot-modeline-flymake
    '(:eval
      (when (and (bound-and-true-p flymake-mode)
                 (mode-line-window-selected-p))
        (prot-modeline--flymake-segment)))
  "Mode line construct displaying `flymake-mode-line-format'.
Specific to the current window's mode line.")

;;; caches (computed on demand / on file events, never on every redraw)
;;
;; Everything the mode line needs that touches the filesystem is cached
;; buffer-locally and stored *display-ready* (already propertized), because
;; `mode-line-format' is evaluated once per window on every redisplay.

(defvar-local prot-modeline--branch nil
  "Cached, display-ready VC branch name (without its glyph) for the current buffer.
Nil when the buffer visits no version-controlled local file.")

(defun prot-modeline--update-branch ()
  (setq prot-modeline--branch
        (when-let* ((file (buffer-file-name))
                    ((not (file-remote-p file)))
                    (backend (vc-backend file))
                    (rev (ignore-errors
                           (or (and (eq backend 'Git) (vc-git--symbolic-ref file))
                               (let ((rev (vc-working-revision file backend)))
                                 (and rev (substring rev 0 7)))))))
          (propertize rev 'face 'shadow))))

(defvar-local prot-modeline--project nil
  "Cache of the project-root segment, as ((DIRECTORY . BUFFER-NAME) . DISPLAY).
Keyed so buffers that move (eshell, dired) or get renamed recompute,
while ordinary buffers only ever compute once.")

(defun prot-modeline--update-project ()
  "Invalidate the cached project-root segment for this buffer."
  (setq prot-modeline--project nil))

(defun prot-modeline--project-root ()
  "Return the display-ready project-root segment for this buffer.
`m-truncate-my-project-path' walks the filesystem with
`locate-dominating-file' (~0.5-1.2ms), so it must never run from
redisplay directly."
  ;; Keyed on the buffer name as well as the directory: when no project
  ;; marker is found `m-truncate-my-project-path' falls back to the buffer
  ;; name, and that fallback gets cached too -- so a `rename-buffer' would
  ;; otherwise show the stale name forever.
  (let ((key (cons default-directory (buffer-name))))
    (if (equal key (car prot-modeline--project))
        (cdr prot-modeline--project)
      (cdr (setq prot-modeline--project
                 (cons key
                       (propertize
                        ;; Never stat a remote path from redisplay.
                        (or (file-remote-p default-directory 'host)
                            (m-truncate-my-project-path))
                        'face 'font-lock-function-name-face)))))))

;; Depth 90 runs after `vc-refresh-state' on `find-file-hook', so the branch is
;; already in VC's file cache and opening a file doesn't ask git twice.
(dolist (hook '(find-file-hook after-save-hook after-revert-hook))
  (add-hook hook #'prot-modeline--update-branch 90)
  (add-hook hook #'prot-modeline--update-project))

(defun prot-modeline--vc-refresh (&rest _)
  "Update the current buffer's cached branch and project segments."
  (prot-modeline--update-branch)
  ;; `m-truncate-my-project-path' caches its `(buffer-name)' fallback, so drop
  ;; it too or a repo created after the buffer was opened never shows up.
  (prot-modeline--update-project))

;; Magit refreshes VC in each affected file buffer after e.g. a checkout.
(advice-add 'vc-refresh-state :after #'prot-modeline--vc-refresh)

;;; clock

(defvar display-time-format)
(defvar display-time-default-load-average)
(defvar display-time-mail-file)
(setq display-time-format "%H:%M"
      display-time-default-load-average nil
      display-time-mail-file 'none)
;; Loading time.el takes ~10ms, so keep it out of startup.
(add-hook 'doom-first-input-hook #'display-time-mode)

;;; default global configs
(setq-default mode-line-format
              (list
               "%e"
               ;; `display-time-string' ends with a space.
               '(:eval (when (and (mode-line-window-selected-p)
                                  (bound-and-true-p display-time-mode))
                         display-time-string))
               '(:eval
                 (let ((file (buffer-file-name)))
                   (concat
                    (m-glyph "📁" "") (prot-modeline--project-root)
                    (m-glyph "📄" ":") (propertize (if file
                                         (file-name-nondirectory file)
                                       (buffer-name))
                                     'face '(:weight bold))
                    " "
                    (and file (buffer-modified-p) (m-glyph "✱" "* "))
                    (and buffer-read-only (m-glyph "🔒" "RO "))
                    (and prot-modeline--branch
                         (concat (m-glyph "🌿" "git:") prot-modeline--branch))
                    " ")))
               '(:eval (when defining-kbd-macro (propertize "<F4>" 'face 'highlight)))
               "%l:%c "
               '(:eval (when (mode-line-window-selected-p) "%p "))
               " "
               '(:eval (when (mode-line-window-selected-p) mode-name))
               ;; In every window: a background command matters most unselected.
               'mode-line-process
               prot-modeline-flymake))
