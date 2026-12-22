;;; lib-sessions-themes-config-tests.el --- lisp/lib/{sessions,themes,config}.el -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'desktop)
(require 'cus-edit)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(defconst lst--root th-root)

(defvar doom-theme nil)
(defvar doom-load-theme-hook nil)
(defvar doom-emacs-dir nil)
(defvar doom-user-dir nil)
(defvar doom-local-dir nil)
(defvar doom-debug-mode nil)
(defvar doom-profile-init-dir-name "init.d")
(defvar doom-incremental-packages '(t))
;; Stands in for lisp/doom-profiles.el, which `doom/reload-env' requires.
(provide 'doom-profiles)

(th-load-core)
(load (expand-file-name "lisp/lib/files.el" lst--root) nil t)
(load (expand-file-name "lisp/lib/sessions.el" lst--root) nil t)
(load (expand-file-name "lisp/lib/themes.el" lst--root) nil t)
(load (expand-file-name "lisp/lib/config.el" lst--root) nil t)

(defconst lst--fake-theme 'lst-fake)
(defconst lst--finished "finished\n")

(defmacro lst--with-tmp (var &rest body)
  "Bind VAR to a fresh temp dir (with trailing slash) for BODY, then delete it."
  (declare (indent 1))
  `(let ((,var (file-name-as-directory (file-truename (make-temp-file "lst-" t)))))
     (unwind-protect (progn ,@body)
       (delete-directory ,var t))))

(defun lst--messages (thunk)
  (let (msgs)
    (cl-letf (((symbol-function 'message)
               (lambda (fmt &rest args) (when fmt (push (apply #'format fmt args) msgs)))))
      (funcall thunk))
    (nreverse msgs)))

;;; sessions

(defmacro lst--with-session-env (dir &rest body)
  "Run BODY with `desktop' state pointed at DIR (bound to a fresh temp dir) and no frames saved."
  (declare (indent 1))
  `(lst--with-tmp ,dir
     (let ((desktop-dirname ,dir)
           (desktop-base-file-name ".emacs.desktop")
           (desktop-restore-frames nil)
           (desktop-file-modtime nil)
           (desktop-globals-to-save nil)
           (desktop-path (list ,dir))
           (desktop-load-locked-desktop nil)
           (before (buffer-list)))
       (unwind-protect (progn ,@body)
         (dolist (b (buffer-list))
           (unless (memq b before) (kill-buffer b)))))))

(defun lst--visit (dir name text)
  "Create DIR/NAME holding TEXT and return a buffer visiting it."
  (let ((file (expand-file-name name dir)))
    (write-region text nil file nil 'silent)
    (find-file-noselect file)))

(ert-deftest lst/session-file-default-and-named ()
  (lst--with-session-env dir
    (should (equal (doom-session-file) (expand-file-name ".emacs.desktop" dir)))
    (should (equal (doom-session-file "other.el") (expand-file-name "other.el" dir)))))

(ert-deftest lst/save-session-writes-file-listing-visited-buffers ()
  (lst--with-session-env dir
    (let* ((buf (lst--visit dir "note.txt" "hi"))
           (session (expand-file-name "s.desktop" dir)))
      (doom-save-session session)
      (should (file-exists-p session))
      (with-temp-buffer
        (insert-file-contents session)
        (should (search-forward (buffer-file-name buf) nil t)))
      (kill-buffer buf))))

(ert-deftest lst/save-session-defaults-to-the-session-file ()
  (lst--with-session-env dir
    (let ((buf (lst--visit dir "note.txt" "hi")))
      (doom-save-session)
      (should (file-exists-p (expand-file-name ".emacs.desktop" dir)))
      (kill-buffer buf))))

(ert-deftest lst/save-session-creates-missing-directories ()
  (lst--with-session-env dir
    (let ((session (expand-file-name "a/b/s.desktop" dir)))
      (doom-save-session session)
      (should (file-exists-p session)))))

(ert-deftest lst/save-session-overwrites-without-prompting ()
  (lst--with-session-env dir
    (let ((session (expand-file-name "s.desktop" dir))
          (a (lst--visit dir "a.txt" "a"))
          (b (lst--visit dir "b.txt" "b")))
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) (error "prompted")))
                ((symbol-function 'y-or-n-p) (lambda (&rest _) (error "prompted"))))
        (kill-buffer b)
        (doom-save-session session)
        (setq b (lst--visit dir "b.txt" "b"))
        (doom-save-session session))
      (with-temp-buffer
        (insert-file-contents session)
        (should (search-forward "b.txt" nil t)))
      (kill-buffer a)
      (kill-buffer b))))

(ert-deftest lst/load-session-restores-saved-buffers ()
  (lst--with-session-env dir
    (let* ((buf (lst--visit dir "note.txt" "restore me"))
           (file (buffer-file-name buf))
           (session (expand-file-name "s.desktop" dir)))
      (doom-save-session session)
      (kill-buffer buf)
      (should-not (get-file-buffer file))
      ;; `desktop-read' is a no-op in batch mode.
      (let ((noninteractive nil))
        (lst--messages (lambda () (doom-load-session session))))
      (let ((restored (get-file-buffer file)))
        (should restored)
        (should (equal (with-current-buffer restored (buffer-string)) "restore me"))))))

(ert-deftest lst/load-session-without-file-signals-user-error ()
  (lst--with-session-env dir
    (let* ((missing (expand-file-name "none.desktop" dir))
           (err (should-error (doom-load-session missing) :type 'user-error)))
      (should (string-prefix-p "No session file at" (cadr err))))))

(ert-deftest lst/quickload-forced-without-file-signals-user-error ()
  (lst--with-session-env _dir
    (let (msgs)
      (cl-letf (((symbol-function 'message)
                 (lambda (fmt &rest args) (when fmt (push (apply #'format fmt args) msgs)))))
        (should-error (doom/quickload-session t) :type 'user-error))
      (should-not (member "Session restored. Welcome back." msgs)))))

(ert-deftest lst/load-session-fakes-display-in-daemon ()
  (lst--with-session-env dir
    (let ((session (expand-file-name "s.desktop" dir)) seen)
      (write-region "" nil session nil 'silent)
      (cl-letf (((symbol-function 'daemonp) (lambda () t))
                ((symbol-function 'desktop-read)
                 (lambda (d) (setq seen (list d (display-graphic-p) (display-color-p))))))
        (lst--messages (lambda () (doom-load-session session))))
      (should (equal seen (list dir t t))))))

(ert-deftest lst/load-session-binds-lock-name-and-safe-locals ()
  (lst--with-session-env dir
    (let ((session (expand-file-name "s.desktop" dir)) seen)
      (write-region "" nil session nil 'silent)
      (cl-letf (((symbol-function 'desktop-read)
                 (lambda (d) (setq seen (list d desktop-base-file-name desktop-base-lock-name
                                              enable-local-variables desktop-restore-reuses-frames)))))
        (lst--messages (lambda () (doom-load-session session))))
      (should (equal seen (list dir "s.desktop" "s.desktop.lock" :safe nil))))))

(ert-deftest lst/quickload-asks-unless-forced ()
  (let (loaded)
    (cl-letf (((symbol-function 'doom-load-session) (lambda (&rest _) (setq loaded t))))
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
        (should (equal (car (last (lst--messages (lambda () (doom/quickload-session nil)))))
                       "Session not restored."))
        (should-not loaded))
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
        (lst--messages (lambda () (doom/quickload-session nil)))
        (should loaded))
      (setq loaded nil)
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) (error "prompted"))))
        (should (equal (car (last (lst--messages (lambda () (doom/quickload-session t)))))
                       "Session restored. Welcome back."))
        (should loaded)))))

(ert-deftest lst/quicksave-saves-to-default-file ()
  (let (args)
    (cl-letf (((symbol-function 'doom-save-session) (lambda (&rest a) (setq args (list a)))))
      (should (equal (lst--messages #'doom/quicksave-session)
                     '("Saving session" "Saving session...DONE")))
      (should (equal args '(nil))))))

(ert-deftest lst/load-and-save-session-commands-delegate-with-file ()
  (let (loaded saved)
    (cl-letf (((symbol-function 'doom-load-session) (lambda (f) (setq loaded f)))
              ((symbol-function 'doom-save-session) (lambda (f) (setq saved f))))
      (lst--messages (lambda () (doom/load-session "/x/l.desktop")))
      (lst--messages (lambda () (doom/save-session "/x/s.desktop")))
      (should (equal loaded "/x/l.desktop"))
      (should (equal saved "/x/s.desktop"))
      (should-error (doom/load-session nil))
      (should-error (doom/save-session nil)))))

(ert-deftest lst/load-and-save-session-prompt-in-the-session-directory ()
  (lst--with-session-env dir
    (let (prompts loaded saved)
      (cl-letf (((symbol-function 'read-file-name)
                 (lambda (prompt d initial &optional mustmatch)
                   (push (list prompt d initial mustmatch) prompts)
                   "/picked"))
                ((symbol-function 'doom-load-session) (lambda (f) (setq loaded f)))
                ((symbol-function 'doom-save-session) (lambda (f) (setq saved f))))
        (lst--messages (lambda () (call-interactively #'doom/load-session)))
        (lst--messages (lambda () (call-interactively #'doom/save-session))))
      (should (equal loaded "/picked"))
      (should (equal saved "/picked"))
      (should (equal (nreverse prompts)
                     `(("Session to restore: " ,dir ".emacs.desktop" t)
                       ("Save session to: " ,dir ".emacs.desktop" nil)))))))

(ert-deftest lst/restart-delegates-to-restart-emacs ()
  (let (called)
    (cl-letf (((symbol-function 'restart-emacs) (lambda (&rest _) (setq called t))))
      (doom/restart)
      (should called))))

;;; themes: face specs

(ert-deftest lst/normalize-face-spec-plain-attributes-get-a-default-clause ()
  (should (equal (doom--normalize-face-spec '(foo :foreground "red" :weight bold))
                 '((foo ((t (:foreground "red" :weight bold))))))))

(ert-deftest lst/normalize-face-spec-keeps-display-clauses ()
  (let ((clauses '((((class color)) :foreground "a") (t :foreground "b"))))
    (should (equal (doom--normalize-face-spec (cons 'foo clauses))
                   `((foo ,clauses))))))

(ert-deftest lst/normalize-face-spec-expands-face-lists ()
  (should (equal (doom--normalize-face-spec '((a b) :slant italic))
                 '((a ((t (:slant italic)))) (b ((t (:slant italic))))))))

(defmacro lst--with-theme-sandbox (&rest body)
  "Run BODY with a fresh fake theme and the global theme/hook state restored after."
  (declare (indent 0))
  `(let ((custom-known-themes custom-known-themes)
         (custom-enabled-themes custom-enabled-themes)
         (doom-customize-theme-hook nil)
         (user-settings (copy-sequence (get 'user 'theme-settings)))
         (user-faces (mapcar (lambda (f) (cons f (get f 'theme-face)))
                             '(lst-face lst-parent lst-child))))
     (custom-declare-theme lst--fake-theme nil)
     (unwind-protect (progn ,@body)
       (mapc #'disable-theme (copy-sequence custom-enabled-themes))
       (put 'user 'theme-settings user-settings)
       (dolist (f user-faces) (put (car f) 'theme-face (cdr f)))
       (put lst--fake-theme 'theme-settings nil))))

(defface lst-face '((t :foreground "black")) "Test face." :group 'faces)
(defface lst-parent '((t :foreground "black")) "Test face." :group 'faces)
(defface lst-child '((t :foreground "black")) "Test face." :group 'faces)

(ert-deftest lst/run-customize-theme-hook-returns-nil-and-clears-inhibit ()
  (let ((custom--inhibit-theme-enable t) seen)
    (should-not (doom--run-customize-theme-hook
                 (lambda () (setq seen custom--inhibit-theme-enable) 'result)))
    (should-not seen)
    (should (eq custom--inhibit-theme-enable t))))

(ert-deftest lst/run-customize-theme-hook-blocks-saved-property-writes ()
  (let ((sym (make-symbol "lst-sym")))
    (doom--run-customize-theme-hook
     (lambda ()
       (put sym 'saved-face 'junk)
       (put sym 'saved-value 'junk)
       (put sym 'theme-face 'kept)))
    (should-not (get sym 'saved-face))
    (should-not (get sym 'saved-value))
    (should (eq (get sym 'theme-face) 'kept))
    ;; The temporary advice is gone afterwards.
    (should-not (advice--p (symbol-function 'put)))
    (put sym 'saved-face 'now-allowed)
    (should (eq (get sym 'saved-face) 'now-allowed))))

(ert-deftest lst/apply-customized-faces-runs-every-hook-function ()
  (let ((doom-customize-theme-hook nil) ran)
    (add-hook 'doom-customize-theme-hook (lambda () (push 'a ran) nil))
    (add-hook 'doom-customize-theme-hook (lambda () (push 'b ran) nil) 'append)
    (doom-apply-customized-faces-h)
    (should (equal (sort ran #'string<) '(a b)))))

(ert-deftest lst/apply-customized-faces-does-not-stop-at-a-truthy-hook-function ()
  (let ((doom-customize-theme-hook nil) ran)
    (add-hook 'doom-customize-theme-hook (lambda () (push 'a ran) t))
    (add-hook 'doom-customize-theme-hook (lambda () (push 'b ran) nil) 'append)
    (doom-apply-customized-faces-h)
    (should (equal (sort ran #'string<) '(a b)))))

(ert-deftest lst/load-theme-hook-runs-customizations ()
  (should (memq 'doom-apply-customized-faces-h doom-load-theme-hook)))

(ert-deftest lst/set-faces-macro-applies-immediately-without-a-theme ()
  (lst--with-theme-sandbox
    (let ((doom-theme nil))
      (custom-set-faces! '(lst-face :foreground "red" :weight bold))
      (should (equal (cadr (assq 'user (get 'lst-face 'theme-face)))
                     '((t (:foreground "red" :weight bold)))))
      (should (= (length doom-customize-theme-hook) 1)))))

(ert-deftest lst/set-faces-macro-defers-until-theme-loaded ()
  (lst--with-theme-sandbox
    (let ((doom-theme 'some-theme))
      (custom-set-faces! '(lst-face :foreground "red"))
      (should-not (assq 'user (get 'lst-face 'theme-face)))
      (run-hooks 'doom-customize-theme-hook)
      (should (assq 'user (get 'lst-face 'theme-face))))))

(ert-deftest lst/theme-set-faces-macro-only-touches-enabled-themes ()
  (lst--with-theme-sandbox
    (let ((doom-theme 'some-theme))
      (custom-theme-set-faces! 'lst-fake '(lst-face :foreground "red"))
      (run-hooks 'doom-customize-theme-hook)
      (should-not (assq lst--fake-theme (get 'lst-face 'theme-face)))
      (setq custom-enabled-themes (list lst--fake-theme))
      (run-hooks 'doom-customize-theme-hook)
      (should (assq lst--fake-theme (get 'lst-face 'theme-face))))))

(ert-deftest lst/theme-set-faces-macro-accepts-theme-lists-and-face-lists ()
  (lst--with-theme-sandbox
    (let ((doom-theme 'some-theme))
      (setq custom-enabled-themes (list lst--fake-theme))
      (custom-theme-set-faces! (list lst--fake-theme 'missing)
        '((lst-face lst-parent) :slant italic))
      (run-hooks 'doom-customize-theme-hook)
      (dolist (f '(lst-face lst-parent))
        (should (assq lst--fake-theme (get f 'theme-face)))))))

(ert-deftest lst/theme-set-faces-macro-registers-hook-at-low-priority ()
  (lst--with-theme-sandbox
    (let ((doom-theme 'some-theme))
      (custom-theme-set-faces! nil '(lst-face :foreground "red"))
      (add-hook 'doom-customize-theme-hook #'ignore)
      (should (string-prefix-p "doom--customize-themes-h-"
                               (symbol-name (car (last doom-customize-theme-hook)))))
      (should (= (length doom-customize-theme-hook) 2)))))

;;; themes: attribute lookup

(defun lst--set-theme-faces (&rest specs)
  (apply #'custom-theme-set-faces lst--fake-theme specs))

(ert-deftest lst/theme-face-attribute-reads-plain-attributes ()
  (lst--with-theme-sandbox
    (lst--set-theme-faces '(lst-face ((t :foreground "red" :weight bold))))
    (should (equal (doom-theme-face-attribute lst--fake-theme 'lst-face :foreground) "red"))
    (should (eq (doom-theme-face-attribute lst--fake-theme 'lst-face :weight) 'bold))))

(ert-deftest lst/theme-face-attribute-unspecified-when-missing ()
  (lst--with-theme-sandbox
    (lst--set-theme-faces '(lst-face ((t :foreground "red"))))
    (should (eq (doom-theme-face-attribute lst--fake-theme 'lst-face :background) 'unspecified))
    (should (eq (doom-theme-face-attribute lst--fake-theme 'lst-parent :foreground) 'unspecified))))

(ert-deftest lst/theme-face-attribute-assumes-dark-colour-display ()
  (lst--with-theme-sandbox
    (lst--set-theme-faces
     '(lst-face ((((background light)) :foreground "on-light")
                 (((background dark)) :foreground "on-dark"))))
    (should (equal (doom-theme-face-attribute lst--fake-theme 'lst-face :foreground) "on-dark"))))

(ert-deftest lst/theme-face-attribute-picks-color-over-mono-display ()
  (lst--with-theme-sandbox
    (lst--set-theme-faces
     '(lst-face ((((class color) (min-colors 256)) :foreground "color")
                 (t :foreground "mono"))))
    (should (equal (doom-theme-face-attribute lst--fake-theme 'lst-face :foreground) "color"))))

(ert-deftest lst/theme-face-attribute-recursive-follows-inherit ()
  (lst--with-theme-sandbox
    (lst--set-theme-faces
     '(lst-parent ((t :foreground "blue")))
     '(lst-child ((t :inherit lst-parent :weight bold))))
    (should (eq (doom-theme-face-attribute lst--fake-theme 'lst-child :foreground)
                'unspecified))
    (should (equal (doom-theme-face-attribute lst--fake-theme 'lst-child :foreground t)
                   "blue"))))

(ert-deftest lst/theme-face-attribute-own-value-beats-inherited ()
  (lst--with-theme-sandbox
    (lst--set-theme-faces
     '(lst-parent ((t :foreground "blue")))
     '(lst-child ((t :inherit lst-parent :foreground "green"))))
    (should (equal (doom-theme-face-attribute lst--fake-theme 'lst-child :foreground t)
                   "green"))))

;;; themes: reload

(defun lst--reload (&optional colorschemes)
  "Run `doom/reload-theme'; return (MESSAGES FONT-RELOADS)."
  (let ((fonts 0) msgs)
    (cl-letf (((symbol-function 'doom/reload-font) (lambda () (cl-incf fonts)))
              ((symbol-function 'doom--theme-is-colorscheme-p)
               (lambda (th) (memq th colorschemes))))
      (setq msgs (lst--messages #'doom/reload-theme)))
    (list msgs fonts)))

(ert-deftest lst/reload-theme-reloads-theme-files-and-keeps-order ()
  (lst--with-theme-sandbox
    (mapc #'disable-theme (copy-sequence custom-enabled-themes))
    (load-theme 'wombat t)
    (enable-theme lst--fake-theme)
    (let ((before (copy-sequence custom-enabled-themes))
          (loads nil))
      (should (equal before (list lst--fake-theme 'wombat)))
      (advice-add 'load-theme :before (lambda (th &rest _) (push th loads)) '((name . lst-spy)))
      (unwind-protect
          (let ((res (lst--reload '(wombat))))
            (should (equal custom-enabled-themes before))
            ;; Only the theme backed by a file is loaded; the file-less one is re-enabled.
            (should (equal loads '(wombat)))
            (should (= (cadr res) 1))
            (should (equal (car (last (car res))) "Reloaded 1 theme: wombat")))
        (advice-remove 'load-theme 'lst-spy)))))

(ert-deftest lst/reload-theme-pluralises-and-lists-colorschemes ()
  (lst--with-theme-sandbox
    (mapc #'disable-theme (copy-sequence custom-enabled-themes))
    (load-theme 'wombat t)
    (load-theme 'tango t)
    (let ((msgs (car (lst--reload '(wombat tango)))))
      (should (equal (car (last msgs)) "Reloaded 2 themes: tango, wombat")))))

(ert-deftest lst/reload-theme-with-no-themes-still-reloads-fonts ()
  (lst--with-theme-sandbox
    (mapc #'disable-theme (copy-sequence custom-enabled-themes))
    (let ((res (lst--reload)))
      (should (= (cadr res) 1))
      (should (equal (car (last (car res))) "Reloaded 0 theme: ")))))

;;; config

(ert-deftest lst/reload-hooks-have-expected-defaults ()
  (should (equal (default-value 'doom-after-reload-hook) '(doom-kill-childframes-h)))
  (should-not (default-value 'doom-before-reload-hook)))

(ert-deftest lst/open-private-config-browses-user-dir ()
  (lst--with-tmp dir
    (let ((doom-user-dir dir) browsed)
      (cl-letf (((symbol-function 'doom-project-browse) (lambda (d) (setq browsed d))))
        (doom/open-private-config))
      (should (equal browsed dir)))))

(ert-deftest lst/open-private-config-errors-when-user-dir-missing ()
  (lst--with-tmp dir
    (let ((doom-user-dir (expand-file-name "missing/" dir)))
      (cl-letf (((symbol-function 'doom-project-browse) (lambda (_) (error "browsed"))))
        (let ((err (should-error (doom/open-private-config) :type 'user-error)))
          (should (string-match-p "DOOMDIR doesn.t exist" (cadr err))))))))

(ert-deftest lst/find-file-in-private-config-searches-user-dir ()
  (let ((doom-user-dir "/some/dir/") searched)
    (cl-letf (((symbol-function 'doom-project-find-file) (lambda (d) (setq searched d))))
      (doom/find-file-in-private-config))
    (should (equal searched "/some/dir/"))))

(defmacro lst--with-fake-compile (&rest body)
  "Run BODY with `compile' stubbed; it records its call in `lst--compile'.
The stub returns a buffer shown in the selected window, like a real compilation."
  (declare (indent 0))
  `(let ((lst--compile nil)
         (comp-buf (generate-new-buffer "*lst-compilation*")))
     (save-window-excursion
       (unwind-protect
           (cl-letf (((symbol-function 'compile)
                      (lambda (cmd comint)
                        (setq lst--compile
                              (list :cmd cmd :comint comint :dir default-directory
                                    :emacsdir (getenv "EMACSDIR") :doomdir (getenv "DOOMDIR")
                                    :localdir (getenv "DOOMLOCALDIR") :debug (getenv "DEBUG")
                                    :emacs (getenv "EMACS") :path (getenv "PATH")))
                        (switch-to-buffer comp-buf)
                        comp-buf)))
             ,@body)
         (kill-buffer comp-buf)))))

(defvar lst--compile nil)

(ert-deftest lst/reload-compiles-with-environment-of-this-session ()
  (lst--with-tmp dir
    (lst--with-fake-compile
      (let ((doom-emacs-dir dir) (doom-user-dir "/u/") (doom-local-dir "/l/")
            (doom-debug-mode nil) (doom-reload-command "%s sync -B -e"))
        (doom/reload)
        (should (equal (plist-get lst--compile :cmd) "bin/doom sync -B -e"))
        (should (plist-get lst--compile :comint))
        (should (equal (plist-get lst--compile :dir) dir))
        (should (equal (plist-get lst--compile :emacsdir) dir))
        (should (equal (plist-get lst--compile :doomdir) "/u/"))
        (should (equal (plist-get lst--compile :localdir) "/l/"))
        (should-not (plist-get lst--compile :debug))
        (should (string-prefix-p (expand-file-name "bin/" dir) (plist-get lst--compile :path)))
        (should (string-match-p (regexp-quote (shell-quote-argument invocation-name))
                                (plist-get lst--compile :emacs)))))))

(ert-deftest lst/reload-passes-log-level-when-debugging ()
  (lst--with-fake-compile
    (let ((doom-emacs-dir "/e/") (doom-user-dir "/u/") (doom-local-dir "/l/")
          (doom-debug-mode t) (doom-log-level 2))
      (doom/reload)
      (should (equal (plist-get lst--compile :debug) "2")))))

(ert-deftest lst/reload-requires-incremental-packages ()
  (lst--with-fake-compile
    (let ((doom-emacs-dir "/e/") (doom-user-dir "/u/") (doom-local-dir "/l/")
          (doom-incremental-packages '(t lst-incremental-a lst-incremental-b))
          required)
      (cl-letf (((symbol-function 'require) (lambda (f &rest _) (push f required))))
        (doom/reload))
      (should (equal (nreverse required) '(lst-incremental-a lst-incremental-b))))))

(ert-deftest lst/reload-success-runs-hooks-around-init-reload ()
  (lst--with-fake-compile
    (let ((doom-emacs-dir "/e/") (doom-user-dir "/u/") (doom-local-dir "/l/")
          (doom-before-reload-hook nil) (doom-after-reload-hook nil)
          log)
      (add-hook 'doom-before-reload-hook (lambda () (push 'before log)))
      (add-hook 'doom-after-reload-hook (lambda () (push 'after log)))
      (cl-letf (((symbol-function 'startup--load-user-init-file)
                 (lambda (arg) (push (list 'init arg (and (doom-context-p 'reload) t)) log))))
        (doom/reload)
        (should-not log)
        (let ((msgs (lst--messages
                     (lambda ()
                       (with-current-buffer comp-buf
                         (run-hook-with-args 'compilation-finish-functions comp-buf lst--finished))))))
          (should (equal (reverse log) '(before (init nil t) after)))
          (should (member "Config successfully reloaded!" msgs)))))))

(ert-deftest lst/reload-success-runs-after-hooks-even-if-init-fails ()
  (lst--with-fake-compile
    (let ((doom-emacs-dir "/e/") (doom-user-dir "/u/") (doom-local-dir "/l/")
          (doom-before-reload-hook nil) (doom-after-reload-hook nil)
          after)
      (add-hook 'doom-after-reload-hook (lambda () (setq after t)))
      (cl-letf (((symbol-function 'startup--load-user-init-file)
                 (lambda (_) (error "broken config"))))
        (doom/reload)
        (let ((msgs (lst--messages
                     (lambda ()
                       (with-current-buffer comp-buf
                         (run-hook-with-args 'compilation-finish-functions comp-buf lst--finished))))))
          (should after)
          (should (cl-some (lambda (m) (string-match-p "PRIVATE CONFIG ERROR:.*broken config" m))
                           msgs)))))))

(ert-deftest lst/reload-failure-signals-and-skips-config ()
  (lst--with-fake-compile
    (let ((doom-emacs-dir "/e/") (doom-user-dir "/u/") (doom-local-dir "/l/")
          (doom-before-reload-hook nil) (doom-after-reload-hook nil))
      (add-hook 'doom-before-reload-hook (lambda () (error "ran")))
      (cl-letf (((symbol-function 'startup--load-user-init-file) (lambda (_) (error "ran"))))
        (doom/reload)
        (should-error
         (with-current-buffer comp-buf
           (run-hook-with-args 'compilation-finish-functions comp-buf "exited abnormally with code 1\n"))
         :type 'user-error)))))

(ert-deftest lst/reload-env-loads-envvar-file ()
  (lst--with-tmp dir
    (let ((env-file (expand-file-name "05-doom-env.load.el" dir)))
      (write-region ";; -*- lexical-binding: t -*-\n(setq lst--env-loaded (and (doom-context-p 'reload) t))" nil env-file nil 'silent)
      (defvar lst--env-loaded nil)
      (let (args)
        (cl-letf (((symbol-function 'doom-profile-dir)
                   (lambda (&rest a) (setq args a) env-file)))
          (setq lst--env-loaded nil)
          (doom/reload-env)
          (should (eq lst--env-loaded t))
          (should (equal args '(t "init.d" "05-doom-env.load.el"))))))))

(ert-deftest lst/reload-env-errors-without-envvar-file ()
  (lst--with-tmp dir
    (cl-letf (((symbol-function 'doom-profile-dir)
               (lambda (&rest _) (expand-file-name "missing.el" dir))))
      (let ((err (should-error (doom/reload-env) :type 'user-error)))
        (should (string-match-p "doom sync --env" (cadr err)))))))

;;; lib-sessions-themes-config-tests.el ends here
