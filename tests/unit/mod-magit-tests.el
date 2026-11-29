;;; mod-magit-tests.el --- tools/magit window, revert and quit logic -*- lexical-binding: t; -*-

;; Magit is not installed in CI. Only the few magit entry points autoload.el calls are
;; stubbed (`mmt--with-magit'); the tests cover doom-lite's own decisions around them.

(require 'ert)
(require 'cl-lib)

(defconst mmt--root
  (expand-file-name "../../" (file-name-directory (or load-file-name buffer-file-name))))

(defun mmt--path (rel) (expand-file-name rel mmt--root))

(load (mmt--path "lisp/doom-lib.el") nil t)
(load (mmt--path "lisp/lib/buffers.el") nil t)

;;; Magit stand-ins

(defvar magit-display-buffer-noselect nil)
(defvar magit-auto-revert-counter 0)
(defvar magit-bury-buffer-function nil)
(defvar +magit-open-windows-in-direction 'right)
(defvar +magit-auto-revert 'local)
(defvar-local magit--default-directory nil)
(defvar git-commit-mode nil)

(define-derived-mode magit-mode special-mode "Magit")
(dolist (m '(magit-status-mode magit-diff-mode magit-stash-mode magit-process-mode
             magit-revision-mode magit-log-select-mode magit-log-mode))
  (eval `(define-derived-mode ,m magit-mode ,(symbol-name m)) t))

(load (mmt--path "modules/tools/magit/autoload.el") nil t)

(defvar mmt--repo-buffers nil "Buffers the stubbed `magit-auto-revert-repository-buffer-p' accepts.")
(defvar mmt--toplevel "/repo/")
(defvar mmt--magit-buffers nil "Result of the stubbed `magit-mode-get-buffers'.")

(defmacro mmt--with-magit (&rest body)
  "Run BODY with the magit functions autoload.el calls replaced by stubs."
  (declare (indent 0))
  `(cl-letf (((symbol-function 'magit-toplevel) (lambda (&rest _) mmt--toplevel))
             ((symbol-function 'magit-mode-get-buffers) (lambda () mmt--magit-buffers))
             ((symbol-function 'magit-auto-revert-repository-buffer-p)
              (lambda (b) (memq b mmt--repo-buffers))))
     ,@body))

(defmacro mmt--keeping-windows (&rest body)
  "Run BODY in a single window, then restore the window configuration."
  (declare (indent 0))
  `(let ((wc (current-window-configuration))
         (magit-display-buffer-noselect nil))
     (unwind-protect (progn (delete-other-windows) ,@body)
       (set-window-configuration wc))))

(defun mmt--buffer (mode &optional name)
  (with-current-buffer (generate-new-buffer (or name " *mmt*"))
    (unless (eq mode 'fundamental-mode) (funcall mode))
    (current-buffer)))

(defmacro mmt--with-buffers (specs &rest body)
  "Bind each (VAR MODE) in SPECS to a fresh buffer for BODY, killing them after."
  (declare (indent 1))
  `(let ,(mapcar (lambda (s) `(,(car s) (mmt--buffer ',(cadr s)))) specs)
     (unwind-protect (progn ,@body)
       ,@(mapcar (lambda (s) `(when (buffer-live-p ,(car s)) (kill-buffer ,(car s)))) specs))))

;;; Advice

(ert-deftest mod-magit/version-advice-is-installed ()
  (should (advice-member-p '+magit--ignore-version-a 'magit-version)))

(ert-deftest mod-magit/version-advice-silences-non-interactive-calls ()
  (let ((inhibit-message nil))
    (should (eq t (+magit--ignore-version-a (lambda () inhibit-message))))
    (should-not inhibit-message)))

(ert-deftest mod-magit/version-advice-passes-arguments-through ()
  (should (equal '(1 2) (+magit--ignore-version-a #'list 1 2))))

;;; +magit-display-buffer-fn

(defun mmt--display-action (target &optional from)
  "The display action chosen for buffer TARGET while the current buffer is FROM."
  (let (action)
    (cl-letf (((symbol-function 'display-buffer) (lambda (_b a) (setq action a))))
      (with-current-buffer (or from (current-buffer))
        (+magit-display-buffer-fn target)))
    action))

(ert-deftest mod-magit/display-reuses-a-visible-status-window ()
  (mmt--keeping-windows
    (mmt--with-buffers ((status magit-status-mode) (other magit-diff-mode))
      (set-window-buffer (selected-window) status)
      (should (equal (mmt--display-action status other) '(display-buffer-reuse-window))))))

(ert-deftest mod-magit/display-hidden-status-from-outside-uses-same-window ()
  (mmt--with-buffers ((status magit-status-mode) (plain fundamental-mode))
    (should (equal (mmt--display-action status plain) '(display-buffer-same-window)))))

(ert-deftest mod-magit/display-below-selected-from-a-commit-window ()
  (mmt--with-buffers ((diff magit-diff-mode) (commit fundamental-mode))
    (with-current-buffer commit
      (let ((git-commit-mode t))
        (pcase (mmt--display-action diff commit)
          (`(display-buffer-below-selected . ,alist)
           (should (= (alist-get 'window-height alist)
                      (truncate (* (window-height) 0.7)))))
          (other (ert-fail (list "unexpected action" other))))))))

(ert-deftest mod-magit/display-process-buffers-get-a-small-window ()
  (mmt--with-buffers ((proc magit-process-mode) (status magit-status-mode))
    (pcase (mmt--display-action proc status)
      (`(display-buffer-below-selected . ,alist)
       (should (= (alist-get 'window-height alist)
                  (truncate (* (window-height) 0.35)))))
      (other (ert-fail (list "unexpected action" other))))))

(ert-deftest mod-magit/display-never-replaces-the-log-select-buffer ()
  (mmt--with-buffers ((select magit-log-select-mode) (rev magit-revision-mode))
    (pcase (mmt--display-action rev select)
      (`(display-buffer-below-selected . ,alist)
       (should (= (alist-get 'window-height alist)
                  (truncate (* (window-height) 0.7)))))
      (other (ert-fail (list "unexpected action" other))))))

(ert-deftest mod-magit/display-diff-from-status-uses-the-same-window ()
  (mmt--with-buffers ((status magit-status-mode) (diff magit-diff-mode) (stash magit-stash-mode))
    (should (equal (mmt--display-action diff status) '(display-buffer-same-window)))
    (should (equal (mmt--display-action stash status) '(display-buffer-same-window)))))

(ert-deftest mod-magit/display-other-magit-modes-reuse-the-window ()
  (mmt--with-buffers ((status magit-status-mode) (log magit-log-mode))
    (should (equal (mmt--display-action log status) '(display-buffer-same-window)))))

(ert-deftest mod-magit/display-companion-buffers-open-in-a-direction ()
  (mmt--with-buffers ((status magit-status-mode) (rev magit-revision-mode)
                      (diff magit-diff-mode) (stash magit-stash-mode))
    (should (equal (mmt--display-action rev status) '(+magit--display-buffer-in-direction)))
    (should (equal (mmt--display-action stash status) '(display-buffer-same-window)))
    (should (equal (mmt--display-action status diff) '(+magit--display-buffer-in-direction)))))

;;; +magit--display-buffer-in-direction

(ert-deftest mod-magit/direction-splits-when-nothing-is-there ()
  (mmt--keeping-windows
    (mmt--with-buffers ((buf magit-revision-mode))
      (let ((origin (selected-window))
            (+magit-open-windows-in-direction 'right))
        (let ((win (+magit--display-buffer-in-direction buf nil)))
          (should (= 2 (length (window-list))))
          (should (eq win (selected-window)))
          (should (eq (window-buffer win) buf))
          (should (eq (window-in-direction 'left win) origin))
          (should (window-parameter win 'quit-restore)))))))

(ert-deftest mod-magit/direction-alist-overrides-the-default ()
  (mmt--keeping-windows
    (mmt--with-buffers ((buf magit-revision-mode))
      (let ((origin (selected-window))
            (+magit-open-windows-in-direction 'right))
        (let ((win (+magit--display-buffer-in-direction buf '((direction . below)))))
          (should (eq (window-in-direction 'above win) origin)))))))

(ert-deftest mod-magit/direction-reuses-an-existing-window ()
  (mmt--keeping-windows
    (mmt--with-buffers ((buf magit-revision-mode) (old fundamental-mode))
      (let* ((origin (selected-window))
             (right (split-window origin nil 'right))
             (+magit-open-windows-in-direction 'right))
        (set-window-buffer right old)
        (let ((win (+magit--display-buffer-in-direction buf nil)))
          (should (= 2 (length (window-list))))
          (should (eq win right))
          (should (eq (window-buffer right) buf)))))))

(ert-deftest mod-magit/direction-falls-back-to-the-opposite-side ()
  (mmt--keeping-windows
    (mmt--with-buffers ((buf magit-revision-mode))
      (let* ((left (selected-window))
             (right (split-window left nil 'right))
             (+magit-open-windows-in-direction 'right))
        (select-window right)
        (let ((win (+magit--display-buffer-in-direction buf nil)))
          (should (= 2 (length (window-list))))
          (should (eq win left))
          (should (eq (window-buffer left) buf)))))))

(ert-deftest mod-magit/direction-never-reuses-a-dedicated-window ()
  (mmt--keeping-windows
    (mmt--with-buffers ((buf magit-revision-mode) (pinned fundamental-mode))
      (let* ((origin (selected-window))
             (right (split-window origin nil 'right))
             (+magit-open-windows-in-direction 'right))
        (set-window-buffer right pinned)
        (set-window-dedicated-p right t)
        (let ((win (+magit--display-buffer-in-direction buf nil)))
          (should (= 3 (length (window-list))))
          (should-not (eq win right))
          (should (eq (window-buffer right) pinned))
          (should (eq (window-buffer win) buf)))))))

;; Each path, with noselect on and off: the returned window shows the buffer, and noselect keeps the selection.
(defmacro mmt--direction-case (name setup)
  "Define tests NAME-noselect and NAME-select. SETUP gets (origin buf old) bound and returns the selected window to expect."
  (declare (indent 1))
  `(dolist (noselect '(t nil))
     (ert-set-test
      (intern (format "mod-magit/direction-returns-window-%s-%s" ',name (if noselect "noselect" "select")))
      (make-ert-test
       :name (intern (format "mod-magit/direction-returns-window-%s-%s" ',name (if noselect "noselect" "select")))
       :body (lambda ()
               (mmt--keeping-windows
                 (mmt--with-buffers ((buf magit-revision-mode) (old fundamental-mode))
                   (let* ((magit-display-buffer-noselect noselect)
                          (+magit-open-windows-in-direction 'right)
                          (origin (selected-window))
                          (selected-before (funcall ,setup origin old))
                          (win (+magit--display-buffer-in-direction buf nil)))
                     (should (windowp win))
                     (should (eq (window-buffer win) buf))
                     (when noselect
                       (should (eq (selected-window) selected-before)))))))))))

(mmt--direction-case existing
  (lambda (origin old)
    (set-window-buffer (split-window origin nil 'right) old)
    origin))

(mmt--direction-case opposite
  (lambda (origin old)
    (let ((right (split-window origin nil 'right)))
      (select-window right)
      (set-window-buffer origin old)
      right)))

(mmt--direction-case split
  (lambda (origin _old) origin))

(ert-deftest mod-magit/direction-noselect-reuse-records-the-window-for-quit ()
  (mmt--keeping-windows
    (mmt--with-buffers ((buf magit-revision-mode) (old fundamental-mode))
      (let* ((origin (selected-window))
             (right (split-window origin nil 'right))
             (magit-display-buffer-noselect t)
             (+magit-open-windows-in-direction 'right))
        (set-window-buffer right old)
        (+magit--display-buffer-in-direction buf nil)
        (should (window-parameter right 'quit-restore))))))

;;; +magit--revertable-buffer-p

(ert-deftest mod-magit/revertable-t-accepts-any-live-buffer ()
  (let ((+magit-auto-revert t))
    (mmt--with-buffers ((b fundamental-mode))
      (should (+magit--revertable-buffer-p b)))))

(ert-deftest mod-magit/revertable-nil-accepts-nothing ()
  (let ((+magit-auto-revert nil))
    (mmt--with-buffers ((b fundamental-mode))
      (should-not (+magit--revertable-buffer-p b)))))

(ert-deftest mod-magit/revertable-rejects-dead-buffers ()
  (let ((+magit-auto-revert t)
        (b (mmt--buffer 'fundamental-mode)))
    (kill-buffer b)
    (should-not (+magit--revertable-buffer-p b))))

(ert-deftest mod-magit/revertable-local-skips-remote-files ()
  (let ((+magit-auto-revert 'local))
    (mmt--with-buffers ((local fundamental-mode) (remote fundamental-mode))
      (with-current-buffer local (setq buffer-file-name "/tmp/mmt-local.txt"))
      (with-current-buffer remote (setq buffer-file-name "/ssh:host:/tmp/mmt-remote.txt"))
      (should (+magit--revertable-buffer-p local))
      (should-not (+magit--revertable-buffer-p remote))
      (with-current-buffer local (setq buffer-file-name nil))
      (with-current-buffer remote (setq buffer-file-name nil)))))

(ert-deftest mod-magit/revertable-local-checks-the-directory-of-file-less-buffers ()
  (let ((+magit-auto-revert 'local))
    (mmt--with-buffers ((local fundamental-mode) (remote fundamental-mode))
      (with-current-buffer remote (setq default-directory "/ssh:host:/tmp/"))
      (should (+magit--revertable-buffer-p local))
      (should-not (+magit--revertable-buffer-p remote)))))

(ert-deftest mod-magit/revertable-function-decides ()
  (mmt--with-buffers ((yes fundamental-mode) (no fundamental-mode))
    (let ((+magit-auto-revert (lambda (b) (eq b yes))))
      (should (+magit--revertable-buffer-p yes))
      (should-not (+magit--revertable-buffer-p no)))))

;;; Reverting

(defmacro mmt--with-file-buffer (var &rest body)
  "Bind VAR to a buffer visiting a temp file that changed on disk afterwards."
  (declare (indent 1))
  `(let* ((file (make-temp-file "mmt-file" nil ".txt" "old\n"))
          (,var (find-file-noselect file)))
     (unwind-protect
         (progn
           (write-region "new\n" nil file nil 'silent)
           (set-file-times file (time-add (current-time) 60))
           ,@body)
       (with-current-buffer ,var (set-buffer-modified-p nil))
       (kill-buffer ,var)
       (delete-file file))))

(defun mmt--text (buf) (with-current-buffer buf (buffer-string)))

(ert-deftest mod-magit/revert-buffer-reloads-a-stale-repo-buffer ()
  (mmt--with-file-buffer buf
    (let ((mmt--repo-buffers (list buf))
          (magit-auto-revert-counter 0))
      (mmt--with-magit
        (with-current-buffer buf (setq-local +magit--stale-p t))
        (+magit--revert-buffer buf)
        (should (equal (mmt--text buf) "new\n"))
        (should (= magit-auto-revert-counter 1))
        (should-not (buffer-local-value '+magit--stale-p buf))))))

(ert-deftest mod-magit/revert-buffer-ignores-buffers-outside-the-repo ()
  (mmt--with-file-buffer buf
    (let ((mmt--repo-buffers nil)
          (magit-auto-revert-counter 0))
      (mmt--with-magit
        (with-current-buffer buf (setq-local +magit--stale-p t))
        (+magit--revert-buffer buf)
        (should (equal (mmt--text buf) "old\n"))
        (should (= magit-auto-revert-counter 0))
        (should-not (buffer-local-value '+magit--stale-p buf))))))

(ert-deftest mod-magit/revert-buffer-leaves-fresh-buffers-alone ()
  (let ((file (make-temp-file "mmt-file" nil ".txt" "same\n")))
    (let ((buf (find-file-noselect file))
          (mmt--repo-buffers nil)
          reverted)
      (unwind-protect
          (progn
            (setq mmt--repo-buffers (list buf))
            (mmt--with-magit
              (cl-letf (((symbol-function 'revert-buffer) (lambda (&rest _) (setq reverted t))))
                (+magit--revert-buffer buf)))
            (should-not reverted))
        (kill-buffer buf)
        (delete-file file)))))

(ert-deftest mod-magit/revert-buffer-refreshes-vc-with-symlink-following ()
  (mmt--with-file-buffer buf
    (let ((mmt--repo-buffers (list buf))
          (vc-follow-symlinks nil)
          follow gutter)
      (mmt--with-magit
        (with-current-buffer buf (setq-local vc-mode " Git"))
        (cl-letf (((symbol-function 'vc-refresh-state) (lambda () (setq follow vc-follow-symlinks)))
                  ((symbol-function '+vc-gutter-update-h) (lambda () (setq gutter t))))
          (+magit--revert-buffer buf))
        (should (eq follow t))
        (should gutter)
        (should-not vc-follow-symlinks)))))

(ert-deftest mod-magit/revert-buffer-tolerates-a-missing-gutter ()
  (mmt--with-file-buffer buf
    (let ((mmt--repo-buffers (list buf)))
      (mmt--with-magit
        (with-current-buffer buf (setq-local vc-mode " Git"))
        (cl-letf (((symbol-function 'vc-refresh-state) #'ignore)
                  ((symbol-function '+vc-gutter-update-h) nil))
          (+magit--revert-buffer buf))
        (should (equal (mmt--text buf) "new\n"))))))

(ert-deftest mod-magit/revert-buffer-skips-buffers-with-a-process ()
  (mmt--with-file-buffer buf
    (let ((mmt--repo-buffers (list buf)))
      (mmt--with-magit
        (cl-letf (((symbol-function 'get-buffer-process) (lambda (_) 'fake)))
          (+magit--revert-buffer buf))
        (should (equal (mmt--text buf) "old\n"))))))

(ert-deftest mod-magit/revert-maybe-reverts-only-stale-buffers ()
  (mmt--with-file-buffer buf
    (let ((mmt--repo-buffers (list buf)))
      (mmt--with-magit
        (with-current-buffer buf
          (+magit-revert-buffer-maybe-h)
          (should (equal (buffer-string) "old\n"))
          (setq-local +magit--stale-p t)
          (+magit-revert-buffer-maybe-h)
          (should (equal (buffer-string) "new\n"))
          (should-not +magit--stale-p))))))

;;; +magit-mark-stale-buffers-h

(ert-deftest mod-magit/mark-stale-does-nothing-when-auto-revert-is-off ()
  (mmt--with-file-buffer buf
    (let ((+magit-auto-revert nil)
          (mmt--repo-buffers (list buf)))
      (mmt--with-magit
        (+magit-mark-stale-buffers-h)
        (should (equal (mmt--text buf) "old\n"))
        (should-not (buffer-local-value '+magit--stale-p buf))))))

(ert-deftest mod-magit/mark-stale-reverts-visible-and-marks-hidden-buffers ()
  (mmt--keeping-windows
    (mmt--with-file-buffer shown
      (mmt--with-file-buffer hidden
        (let* ((mmt--repo-buffers (list shown hidden))
               (+magit-auto-revert (lambda (b) (memq b (list shown hidden)))))
          (set-window-buffer (selected-window) shown)
          (mmt--with-magit
            (+magit-mark-stale-buffers-h)
            (should (equal (mmt--text shown) "new\n"))
            (should-not (buffer-local-value '+magit--stale-p shown))
            (should (equal (mmt--text hidden) "old\n"))
            (should (buffer-local-value '+magit--stale-p hidden))))))))

(ert-deftest mod-magit/stale-buffer-reverts-when-switched-to ()
  (mmt--with-file-buffer hidden
    (let* ((mmt--repo-buffers (list hidden))
           (+magit-auto-revert (lambda (b) (eq b hidden))))
      (mmt--with-magit
        (+magit-mark-stale-buffers-h)
        (with-current-buffer hidden (+magit-revert-buffer-maybe-h))
        (should (equal (mmt--text hidden) "new\n"))))))

;;; Quitting

(ert-deftest mod-magit/quit-passes-the-kill-flag-to-the-bury-function ()
  (mmt--with-magit
    (let ((mmt--toplevel "/repo/") args)
      (let ((magit-bury-buffer-function (lambda (k) (push k args))))
        (cl-letf (((symbol-function '+magit/quit-all) #'ignore))
          (+magit/quit)
          (+magit/quit t)))
      (should (equal args '(t nil))))))

(defmacro mmt--with-quit-fixture (other-dir &rest body)
  "Select a magit buffer for /repo/ beside a window showing a magit buffer in OTHER-DIR.
BODY runs with `quit-all-called' set when `+magit/quit-all' ran; OTHER-DIR nil shows a plain buffer."
  (declare (indent 1))
  `(mmt--keeping-windows
     (mmt--with-buffers ((current magit-status-mode) (other magit-diff-mode) (plain fundamental-mode))
       (with-current-buffer current (setq magit--default-directory "/repo/"))
       (with-current-buffer other (setq magit--default-directory ,other-dir))
       (set-window-buffer (selected-window) current)
       (set-window-buffer (split-window) (if ,other-dir other plain))
       (let ((mmt--toplevel "/repo/")
             (magit-bury-buffer-function ; like quit-window: the window stops showing the magit buffer
              (lambda (_k) (set-window-buffer (selected-window) (get-scratch-buffer-create))))
             (quit-all-called nil))
         (mmt--with-magit
           (cl-letf (((symbol-function '+magit/quit-all) (lambda () (setq quit-all-called t))))
             ,@body))))))

(ert-deftest mod-magit/quit-keeps-buffers-while-another-window-shows-the-repo ()
  (mmt--with-quit-fixture "/repo/"
    (+magit/quit)
    (should-not quit-all-called)))

(ert-deftest mod-magit/quit-kills-all-when-no-window-shows-the-repo ()
  (mmt--with-quit-fixture nil
    (+magit/quit)
    (should quit-all-called)))

(ert-deftest mod-magit/quit-ignores-windows-of-other-repositories ()
  (mmt--with-quit-fixture "/other/"
    (+magit/quit)
    (should quit-all-called)))

(ert-deftest mod-magit/quit-all-kills-every-repo-buffer ()
  (let ((+magit-auto-revert nil))
    (let ((a (mmt--buffer 'magit-status-mode)) (b (mmt--buffer 'magit-diff-mode)))
      (let ((mmt--magit-buffers (list a b)))
        (mmt--with-magit
          (+magit/quit-all))
        (should-not (buffer-live-p a))
        (should-not (buffer-live-p b))))))

(ert-deftest mod-magit/quit-all-marks-stale-buffers-afterwards ()
  (let ((mmt--magit-buffers nil) called)
    (mmt--with-magit
      (cl-letf (((symbol-function '+magit-mark-stale-buffers-h) (lambda () (setq called t))))
        (+magit/quit-all)))
    (should called)))

;;; +magit--kill-buffer

(ert-deftest mod-magit/kill-buffer-ignores-non-buffers-and-dead-buffers ()
  (should-not (+magit--kill-buffer nil))
  (should-not (+magit--kill-buffer "name"))
  (let ((b (mmt--buffer 'fundamental-mode)))
    (kill-buffer b)
    (should-not (+magit--kill-buffer b))))

(ert-deftest mod-magit/kill-buffer-kills-buffers-without-a-process ()
  (let ((b (mmt--buffer 'fundamental-mode)))
    (+magit--kill-buffer b)
    (should-not (buffer-live-p b))))

(ert-deftest mod-magit/kill-buffer-waits-for-a-live-process ()
  (let ((b (mmt--buffer 'fundamental-mode)) timer)
    (unwind-protect
        (cl-letf (((symbol-function 'get-buffer-process) (lambda (_) 'fake-proc))
                  ((symbol-function 'processp) (lambda (p) (eq p 'fake-proc)))
                  ((symbol-function 'process-live-p) (lambda (_) t))
                  ((symbol-function 'run-with-timer)
                   (lambda (secs repeat fn &rest args) (setq timer (list secs repeat fn args)))))
          (+magit--kill-buffer b)
          (should (buffer-live-p b))
          (should (equal timer (list 5 nil #'+magit--kill-buffer (list b)))))
      (kill-buffer b))))

(ert-deftest mod-magit/kill-buffer-kills-the-process-then-the-buffer-once-dead ()
  (let ((b (mmt--buffer 'fundamental-mode)) killed)
    (cl-letf (((symbol-function 'get-buffer-process) (lambda (_) (and (not killed) 'fake-proc)))
              ((symbol-function 'processp) (lambda (p) (eq p 'fake-proc)))
              ((symbol-function 'process-live-p) (lambda (_) nil))
              ((symbol-function 'kill-process) (lambda (p) (setq killed p))))
      (+magit--kill-buffer b))
    (should (eq killed 'fake-proc))
    (should-not (buffer-live-p b))))

;;; mod-magit-tests.el ends here
