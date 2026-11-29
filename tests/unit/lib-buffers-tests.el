;;; lib-buffers-tests.el --- lisp/lib/buffers.el -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'project)
(require 'subr-x)

(defconst lbt--root
  (expand-file-name "../../" (file-name-directory (or load-file-name buffer-file-name))))

(load (expand-file-name "lisp/doom-lib.el" lbt--root) nil t)
(load (expand-file-name "lisp/lib/buffers.el" lbt--root) nil t)

(defconst lbt--prefix "lbt-test-")

(defmacro lbt--with-buffers (specs &rest body)
  "Bind each var in SPECS to a fresh buffer named after it; kill them after BODY.
A spec is VAR or (VAR NAME)."
  (declare (indent 1))
  (let ((vars (mapcar (lambda (s) (if (consp s) (car s) s)) specs)))
    `(let ,(mapcar (lambda (s)
                     (if (consp s)
                         `(,(car s) (generate-new-buffer ,(cadr s)))
                       `(,s (generate-new-buffer ,(format "%s%s" lbt--prefix s)))))
                   specs)
       (unwind-protect (progn ,@body)
         (dolist (b (list ,@vars)) (when (buffer-live-p b) (kill-buffer b)))))))

(defmacro lbt--isolated (&rest body)
  "Run BODY with the real-buffer hooks and window layout restored afterwards."
  `(let ((doom-real-buffer-functions doom-real-buffer-functions)
         (doom-unreal-buffer-functions doom-unreal-buffer-functions)
         (doom-real-buffer-modes doom-real-buffer-modes))
     (save-window-excursion ,@body)))

;;; Name classification

(ert-deftest lbt/special-buffer-by-name ()
  (lbt--with-buffers ((star "*lbt-star*") (plain "lbt-plain"))
    (should (doom-special-buffer-p star))
    (should-not (doom-special-buffer-p plain))))

(ert-deftest lbt/special-buffer-by-mode ()
  (lbt--with-buffers (b)
    (with-current-buffer b (special-mode))
    (should-not (doom-special-buffer-p b))
    (should (doom-special-buffer-p b t))))

(ert-deftest lbt/special-buffer-mode-ignored-for-text-mode ()
  (lbt--with-buffers (b)
    (with-current-buffer b (text-mode))
    (should-not (doom-special-buffer-p b t))))

(ert-deftest lbt/temp-buffer ()
  (lbt--with-buffers ((hidden " lbt-hidden") (plain "lbt-plain"))
    (should (doom-temp-buffer-p hidden))
    (should-not (doom-temp-buffer-p plain))))

(ert-deftest lbt/non-file-visiting ()
  (lbt--with-buffers (b)
    (should (doom-non-file-visiting-buffer-p b))
    (with-current-buffer b (setq buffer-file-name "/nonexistent/lbt-file"))
    (should-not (doom-non-file-visiting-buffer-p b))
    (with-current-buffer b (setq buffer-file-name nil))))

(ert-deftest lbt/non-file-visiting-uses-base-buffer ()
  (lbt--with-buffers (base)
    (with-current-buffer base (setq buffer-file-name "/nonexistent/lbt-file"))
    (let ((indirect (make-indirect-buffer base (concat lbt--prefix "indirect"))))
      (unwind-protect
          (should-not (doom-non-file-visiting-buffer-p indirect))
        (kill-buffer indirect)
        (with-current-buffer base (setq buffer-file-name nil))))))

(ert-deftest lbt/visible-buffer-p ()
  (lbt--with-buffers (b)
    (save-window-excursion
      (switch-to-buffer b)
      (should (doom-visible-buffer-p b)))
    (should-not (doom-visible-buffer-p b))))

;;; Real vs unreal

(ert-deftest lbt/real-buffer-rejects-bad-argument ()
  (should-error (doom-real-buffer-p 42) :type 'wrong-type-argument)
  (should-error (doom-real-buffer-p nil) :type 'wrong-type-argument))

(ert-deftest lbt/real-buffer-missing-name-is-nil ()
  (should-not (doom-real-buffer-p "lbt-no-such-buffer")))

(ert-deftest lbt/real-buffer-accepts-name-string ()
  (lbt--isolated
   (lbt--with-buffers ((b "lbt-named"))
     (should-not (doom-real-buffer-p "lbt-named"))
     (with-current-buffer b (setq-local doom-real-buffer-p t))
     (should (doom-real-buffer-p "lbt-named")))))

(ert-deftest lbt/plain-nonfile-buffer-is-unreal ()
  ;; The default unreal functions reject minibuffer, special and non-file buffers.
  (lbt--isolated
   (lbt--with-buffers (b)
     (should-not (doom-real-buffer-p b))
     (should (doom-unreal-buffer-p b)))))

(ert-deftest lbt/file-buffer-is-real ()
  (lbt--isolated
   (lbt--with-buffers (b)
     (with-current-buffer b (setq buffer-file-name "/nonexistent/lbt-file"))
     (unwind-protect (should (doom-real-buffer-p b))
       (with-current-buffer b (setq buffer-file-name nil))))))

(ert-deftest lbt/special-file-buffer-is-unreal ()
  (lbt--isolated
   (lbt--with-buffers ((b "*lbt-special-file*"))
     (with-current-buffer b (setq buffer-file-name "/nonexistent/lbt-file"))
     (unwind-protect (should (doom-unreal-buffer-p b))
       (with-current-buffer b (setq buffer-file-name nil))))))

(ert-deftest lbt/temp-buffer-never-real ()
  (lbt--isolated
   (lbt--with-buffers ((b " lbt-hidden"))
     (with-current-buffer b (setq-local doom-real-buffer-p t))
     (should-not (doom-real-buffer-p b)))))

(ert-deftest lbt/buffer-local-flag-forces-real ()
  (lbt--isolated
   (lbt--with-buffers ((b "*lbt-flagged*"))
     (should-not (doom-real-buffer-p b))
     (with-current-buffer b (setq-local doom-real-buffer-p t))
     (should (doom-real-buffer-p b)))))

(ert-deftest lbt/real-buffer-modes ()
  (lbt--isolated
   (lbt--with-buffers ((b "*lbt-moded*"))
     (with-current-buffer b (fundamental-mode))
     (should-not (doom-real-buffer-p b))
     (setq doom-real-buffer-modes '(text-mode))
     (with-current-buffer b (text-mode))
     (should (doom-real-buffer-p b)))))

(ert-deftest lbt/real-buffer-modes-honour-derived-modes ()
  (lbt--isolated
   (lbt--with-buffers ((b "*lbt-derived*"))
     (setq doom-real-buffer-modes '(text-mode))
     (with-current-buffer b (outline-mode))
     (should (doom-real-buffer-p b)))))

(ert-deftest lbt/real-buffer-functions-win ()
  (lbt--isolated
   (lbt--with-buffers ((b "*lbt-hooked*"))
     (setq doom-real-buffer-functions
           (list (lambda (buf) (string-prefix-p "*lbt-hooked" (buffer-name buf)))))
     (should (doom-real-buffer-p b)))))

(ert-deftest lbt/unreal-buffer-functions-reject ()
  (lbt--isolated
   (lbt--with-buffers (b)
     (with-current-buffer b (setq buffer-file-name "/nonexistent/lbt-file"))
     (unwind-protect
         (progn (should (doom-real-buffer-p b))
                (setq doom-unreal-buffer-functions (list (lambda (_) t)))
                (should (doom-unreal-buffer-p b)))
       (with-current-buffer b (setq buffer-file-name nil))))))

(ert-deftest lbt/indirect-buffer-follows-base ()
  (lbt--isolated
   (lbt--with-buffers (base)
     (with-current-buffer base (setq-local doom-real-buffer-p t))
     (let ((indirect (make-indirect-buffer base (concat lbt--prefix "indirect"))))
       (unwind-protect (should (doom-real-buffer-p indirect))
         (kill-buffer indirect))))))

(ert-deftest lbt/dead-buffer-is-unreal ()
  (lbt--isolated
   (let ((b (generate-new-buffer (concat lbt--prefix "dead"))))
     (kill-buffer b)
     (should-not (doom-real-buffer-p b))
     (should (doom-unreal-buffer-p b)))))

(ert-deftest lbt/minibuffer-is-unreal ()
  (lbt--isolated
   (lbt--with-buffers ((b " *Minibuf-9*"))
     (with-current-buffer b (setq-local doom-real-buffer-p t))
     (should-not (doom-real-buffer-p b)))))

(ert-deftest lbt/real-buffer-list ()
  (lbt--isolated
   (lbt--with-buffers (a b c)
     (dolist (x (list a c)) (with-current-buffer x (setq-local doom-real-buffer-p t)))
     (should (equal (doom-real-buffer-list (list a b c)) (list a c)))
     (should (null (doom-real-buffer-list (list b)))))))

(ert-deftest lbt/real-buffer-list-defaults-to-all-buffers ()
  (lbt--isolated
   (lbt--with-buffers (a)
     (with-current-buffer a (setq-local doom-real-buffer-p t))
     (should (memq a (doom-real-buffer-list))))))

(ert-deftest lbt/frame-predicate ()
  (lbt--isolated
   (lbt--with-buffers (a b)
     (with-current-buffer a (setq-local doom-real-buffer-p t))
     (should (doom-buffer-frame-predicate a))
     (should-not (doom-buffer-frame-predicate b))
     (should (doom-buffer-frame-predicate (doom-fallback-buffer))))))

;;; Lists

(ert-deftest lbt/matching-buffers ()
  (lbt--with-buffers ((a "lbt-match-one") (b "lbt-match-two") (c "lbt-other"))
    (should (equal (doom-matching-buffers "\\`lbt-match-" (list a b c)) (list a b)))
    (should (null (doom-matching-buffers "\\`nothing-" (list a b c))))
    (should (equal (doom-matching-buffers "other" (list a b c)) (list c)))))

(ert-deftest lbt/matching-buffers-default-list ()
  (lbt--with-buffers ((a "lbt-default-list"))
    (should (memq a (doom-matching-buffers "\\`lbt-default-list\\'")))))

(ert-deftest lbt/buried-buffers ()
  (lbt--with-buffers (a b)
    (save-window-excursion
      (switch-to-buffer a)
      (should (equal (doom-buried-buffers (list a b)) (list b))))
    (should (equal (doom-buried-buffers (list a b)) (list a b)))))

(ert-deftest lbt/visible-buffers-lists-window-buffers ()
  (lbt--with-buffers (a)
    (save-window-excursion
      (switch-to-buffer a)
      (should (memq a (doom-visible-buffers)))
      (should (equal (doom-visible-buffers)
                     (delete-dups (mapcar #'window-buffer (window-list))))))))

(ert-deftest lbt/visible-buffers-all-frames ()
  (lbt--with-buffers (a)
    (save-window-excursion
      (switch-to-buffer a)
      (should (memq a (doom-visible-buffers nil t))))))

(ert-deftest lbt/visible-buffers-filtered-by-buffer-list ()
  ;; Expected: only visible buffers that are in BUFFER-LIST; the loop collects the whole list.
  :expected-result :failed
  (lbt--with-buffers (a b)
    (save-window-excursion
      (switch-to-buffer a)
      (should (equal (doom-visible-buffers (list a b)) (list a))))))

(ert-deftest lbt/fallback-buffer-does-not-run-list-update-hook ()
  (let ((ran nil)
        (existing (get-buffer doom-fallback-buffer-name))
        (buffer-list-update-hook (list (lambda () (setq ran t)))))
    (when existing (kill-buffer existing))
    (unwind-protect
        (progn (doom-fallback-buffer) (should-not ran))
      (unless existing (kill-buffer doom-fallback-buffer-name)))))

(ert-deftest lbt/fallback-buffer-name-is-configurable ()
  (let ((doom-fallback-buffer-name "*lbt-fallback*"))
    (unwind-protect
        (let ((b (doom-fallback-buffer)))
          (should (equal (buffer-name b) "*lbt-fallback*"))
          (should (eq b (doom-fallback-buffer))))
      (when (get-buffer "*lbt-fallback*") (kill-buffer "*lbt-fallback*")))))

;;; Projects

(defmacro lbt--with-project (var dir &rest body)
  "Run BODY with a transient project rooted at DIR, bound as VAR."
  (declare (indent 2))
  `(let* ((,var (file-name-as-directory (expand-file-name ,dir)))
          (project-find-functions
           (list (lambda (d)
                   (when (file-in-directory-p (expand-file-name d) ,var)
                     (cons 'transient ,var))))))
     ,@body))

(ert-deftest lbt/project-buffer-list-without-project-returns-all ()
  (let ((project-find-functions nil))
    (lbt--with-buffers (a)
      (should (memq a (doom-project-buffer-list))))))

(ert-deftest lbt/project-buffer-list-filters-and-keeps-order ()
  (let* ((root (make-temp-file "lbt-proj" t))
         (outside (make-temp-file "lbt-out" t))
         (a (generate-new-buffer "lbt-p1"))
         (b (generate-new-buffer "lbt-p2"))
         (c (generate-new-buffer "lbt-p3")))
    (unwind-protect
        (lbt--with-project proot root
          (with-current-buffer a (setq default-directory proot))
          (with-current-buffer b (setq default-directory outside))
          (with-current-buffer c (setq default-directory proot))
          (let ((got (doom-project-buffer-list root)))
            (should (memq a got))
            (should (memq c got))
            (should-not (memq b got))
            (should (equal got (cl-remove-if-not (lambda (x) (memq x (list a c)))
                                                 (buffer-list))))))
      (mapc #'kill-buffer (list a b c))
      (delete-directory root t)
      (delete-directory outside t))))

(ert-deftest lbt/open-projects ()
  (let* ((root (make-temp-file "lbt-open" t))
         (a (generate-new-buffer "lbt-o1"))
         (b (generate-new-buffer "lbt-o2"))
         (dead (generate-new-buffer "lbt-o3")))
    (unwind-protect
        (cl-letf (((symbol-function 'doom-project-root)
                   (lambda (&rest _) (and (equal default-directory root) root))))
          (lbt--isolated
           (dolist (x (list a b)) (with-current-buffer x (setq-local doom-real-buffer-p t)))
           (with-current-buffer a (setq default-directory root))
           (with-current-buffer dead (setq default-directory root))
           (kill-buffer dead)
           ;; Two real buffers (one with a root) collapse to a single entry.
           (should (equal (doom-open-projects) (list (abbreviate-file-name root))))))
      (mapc (lambda (x) (when (buffer-live-p x) (kill-buffer x))) (list a b dead))
      (delete-directory root t))))

(ert-deftest lbt/open-projects-skips-unreal-buffers ()
  (let* ((root (make-temp-file "lbt-open" t))
         (a (generate-new-buffer "*lbt-unreal*")))
    (unwind-protect
        (cl-letf (((symbol-function 'doom-project-root)
                   (lambda (&rest _) (and (eq (current-buffer) a) root))))
          (lbt--isolated
           (with-current-buffer a (setq default-directory root))
           (should-not (member (abbreviate-file-name root) (doom-open-projects))))
          (kill-buffer a))
      (when (buffer-live-p a) (kill-buffer a))
      (delete-directory root t))))

;;; Killing

(ert-deftest lbt/message-or-count ()
  (let (msg)
    (cl-letf (((symbol-function 'message)
               (lambda (fmt &rest args) (setq msg (apply #'format fmt args)))))
      (should (= (doom--message-or-count nil "Killed %d" 3) 3))
      (should-not msg)
      (doom--message-or-count t "Killed %d" 3)
      (should (equal msg "Killed 3")))))

(ert-deftest lbt/fixup-windows-falls-back-when-previous-buffer-is-unreal ()
  (lbt--isolated
   (lbt--with-buffers (a b)
     (setq doom-unreal-buffer-functions (list (lambda (_) t)))
     (delete-other-windows)
     (switch-to-buffer b)
     (switch-to-buffer a)
     (doom-fixup-windows (list (selected-window)))
     (should (eq (window-buffer) (doom-fallback-buffer))))))

(ert-deftest lbt/kill-matching-buffers-returns-count ()
  (lbt--with-buffers ((a "lbt-kill-1") (b "lbt-kill-2") (c "lbt-keep"))
    (should (= (doom-kill-matching-buffers "\\`lbt-kill-") 2))
    (should-not (buffer-live-p a))
    (should-not (buffer-live-p b))
    (should (buffer-live-p c))
    (should (= (doom-kill-matching-buffers "\\`lbt-kill-") 0))))

(ert-deftest lbt/kill-matching-buffers-restricted-to-list ()
  (lbt--with-buffers ((a "lbt-kill-1") (b "lbt-kill-2"))
    (should (= (doom-kill-matching-buffers "\\`lbt-kill-" (list a)) 1))
    (should-not (buffer-live-p a))
    (should (buffer-live-p b))))

(ert-deftest lbt/kill-buffer-and-windows ()
  (lbt--with-buffers (a b)
    (save-window-excursion
      (delete-other-windows)
      (switch-to-buffer a)
      (let ((w2 (split-window)))
        (set-window-buffer w2 a)
        (should (= (length (get-buffer-window-list a)) 2))
        (doom-kill-buffer-and-windows a)
        (should-not (buffer-live-p a))
        (should (= (length (window-list)) 1))))))

(ert-deftest lbt/kill-buffer-and-windows-keeps-last-window ()
  (lbt--with-buffers (a)
    (save-window-excursion
      (delete-other-windows)
      (switch-to-buffer a)
      (doom-kill-buffer-and-windows a)
      (should-not (buffer-live-p a))
      (should (window-live-p (selected-window))))))

(ert-deftest lbt/fixup-windows-switches-unreal-to-fallback ()
  (lbt--isolated
   (lbt--with-buffers (a)
     (delete-other-windows)
     (switch-to-buffer a)
     (doom-fixup-windows (list (selected-window)))
     (should-not (eq (window-buffer) a))
     (should (doom-buffer-frame-predicate (window-buffer))))))

(ert-deftest lbt/fixup-windows-leaves-real-buffer-alone ()
  (lbt--isolated
   (lbt--with-buffers (a)
     (with-current-buffer a (setq-local doom-real-buffer-p t))
     (delete-other-windows)
     (switch-to-buffer a)
     (doom-fixup-windows (list (selected-window)))
     (should (eq (window-buffer) a)))))

(ert-deftest lbt/kill-buffer-fixup-windows ()
  (lbt--isolated
   (lbt--with-buffers (a)
     (delete-other-windows)
     (switch-to-buffer a)
     (doom-kill-buffer-fixup-windows a)
     (should-not (buffer-live-p a))
     (should (window-live-p (selected-window)))
     (should-not (eq (window-buffer) a)))))

(ert-deftest lbt/kill-buffers-fixup-windows ()
  (lbt--isolated
   (lbt--with-buffers (a b)
     (delete-other-windows)
     (switch-to-buffer a)
     (set-window-buffer (split-window) b)
     (doom-kill-buffers-fixup-windows (list a b))
     (should-not (buffer-live-p a))
     (should-not (buffer-live-p b))
     (dolist (w (window-list))
       (should (buffer-live-p (window-buffer w)))))))

(ert-deftest lbt/kill-this-buffer-in-all-windows-discards-changes ()
  (lbt--isolated
   (lbt--with-buffers (a)
     (switch-to-buffer a)
     (insert "unsaved")
     (should (buffer-modified-p a))
     (doom/kill-this-buffer-in-all-windows a t)
     (should-not (buffer-live-p a)))))

(ert-deftest lbt/kill-this-buffer-in-all-windows-rejects-non-buffer ()
  (should-error (doom/kill-this-buffer-in-all-windows "not-a-buffer")))

(ert-deftest lbt/kill-other-buffers-returns-count ()
  (lbt--isolated
   (lbt--with-buffers (a b)
     (should (= (doom/kill-other-buffers (list a b)) 2))
     (should-not (buffer-live-p a))
     (should-not (buffer-live-p b)))))

(ert-deftest lbt/kill-other-buffers-empty-list ()
  (should (= (doom/kill-other-buffers nil) 0)))

(ert-deftest lbt/kill-buried-buffers-returns-count ()
  (lbt--isolated
   (lbt--with-buffers (a b)
     (should (= (doom/kill-buried-buffers (list a b)) 2))
     (should-not (or (buffer-live-p a) (buffer-live-p b))))))

(ert-deftest lbt/kill-matching-buffers-command-interactive-flag ()
  (lbt--with-buffers ((a "lbt-cmd-1"))
    (let (msg)
      (cl-letf (((symbol-function 'message)
                 (lambda (fmt &rest args) (setq msg (apply #'format fmt args)))))
        (doom/kill-matching-buffers "\\`lbt-cmd-" (list a) t))
      (should-not (buffer-live-p a))
      (should (equal msg "Killed 1 buffer(s)")))))

(ert-deftest lbt/kill-all-buffers-empty-list-only-messages ()
  (let (msg)
    (cl-letf (((symbol-function 'message)
               (lambda (fmt &rest args) (setq msg (apply #'format fmt args)))))
      (doom/kill-all-buffers nil t))
    (should (equal msg "No buffers to kill"))))

(ert-deftest lbt/kill-all-buffers-kills-given-list ()
  (lbt--isolated
   (lbt--with-buffers (a b)
     (should (= (doom/kill-all-buffers (list a b)) 2))
     (should-not (or (buffer-live-p a) (buffer-live-p b))))))

(ert-deftest lbt/kill-all-buffers-switches-away-from-current ()
  (lbt--isolated
   (lbt--with-buffers (a b)
     (let ((orig (current-buffer)))
       (switch-to-buffer a)
       (doom/kill-all-buffers (list a b))
       (should-not (buffer-live-p a))
       (should (equal (buffer-name (window-buffer)) doom-fallback-buffer-name))
       (set-buffer orig)))))

(ert-deftest lbt/kill-project-buffers-nil-project-is-noop ()
  (should-not (doom/kill-project-buffers nil)))

(ert-deftest lbt/kill-project-buffers-kills-only-project ()
  (let* ((root (make-temp-file "lbt-kp" t))
         (inside (generate-new-buffer "lbt-in"))
         (outside (generate-new-buffer "lbt-out")))
    (unwind-protect
        (lbt--isolated
         (lbt--with-project proot root
           (with-current-buffer inside (setq default-directory proot))
           (should (= (doom/kill-project-buffers root) 1))
           (should-not (buffer-live-p inside))
           (should (buffer-live-p outside))))
      (mapc (lambda (x) (when (buffer-live-p x) (kill-buffer x))) (list inside outside))
      (delete-directory root t))))

(ert-deftest lbt/save-and-kill-buffer ()
  (let* ((file (make-temp-file "lbt-save"))
         (b (find-file-noselect file)))
    (unwind-protect
        (save-window-excursion
          (switch-to-buffer b)
          (insert "saved text")
          (doom/save-and-kill-buffer)
          (should-not (buffer-live-p b))
          (should (equal (with-temp-buffer (insert-file-contents file) (buffer-string))
                         "saved text")))
      (when (buffer-live-p b) (with-current-buffer b (set-buffer-modified-p nil)) (kill-buffer b))
      (delete-file file))))

;;; lib-buffers-tests.el ends here
