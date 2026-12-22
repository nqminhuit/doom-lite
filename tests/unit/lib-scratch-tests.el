;;; lib-scratch-tests.el --- lisp/lib/scratch.el -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(defconst lsc--root th-root)

(defvar doom-profile-data-dir (expand-file-name "lsc-data-unused/" temporary-file-directory))
(defvar doom-switch-buffer-hook nil)
(defvar doom-switch-window-hook nil)
(defvar doom-scratch-buffer-created-hook nil)

(th-load-core)
(load (expand-file-name "lisp/lib/scratch.el" lsc--root) nil t)

(defconst lsc--default-name "*doom:scratch*")
(defconst lsc--project-name "*doom:scratch (proj)*")

(defvar lsc--dir nil "Scratch dir of the running test.")

(defmacro lsc--with-env (&rest body)
  "Run BODY with a fresh scratch dir, clean hooks and window layout; kill scratch buffers after."
  (declare (indent 0))
  `(let* ((lsc--dir (file-name-as-directory (make-temp-file "lsc-scratch" t)))
          (doom-scratch-dir (expand-file-name "scratch/" lsc--dir))
          (doom-scratch-buffers nil)
          (doom-scratch-initial-major-mode nil)
          (doom-scratch-buffer-created-hook nil)
          (doom-switch-buffer-hook nil)
          (doom-switch-window-hook nil)
          (default-directory lsc--dir))
     (save-window-excursion
       (delete-other-windows)
       (unwind-protect (cl-letf (((symbol-function 'doom-project-name) (lambda (&rest _) "proj")))
                         ,@body)
         ;; Kill hooks would otherwise write into the (soon deleted) temp dir.
         (dolist (b (buffer-list))
           (when (string-prefix-p "*doom:scratch" (buffer-name b))
             (with-current-buffer b (remove-hook 'kill-buffer-hook #'doom-persist-scratch-buffer-h t))
             (kill-buffer b)))
         (delete-directory lsc--dir t)))))

(defun lsc--file (name)
  (expand-file-name (concat name ".el") doom-scratch-dir))

(defun lsc--write-saved (name content point mode)
  (make-directory doom-scratch-dir t)
  (with-temp-file (lsc--file name) (prin1 (list content point mode) (current-buffer))))

(defun lsc--read-saved (name)
  (with-temp-buffer
    (insert-file-contents (lsc--file name))
    (read (current-buffer))))

(defun lsc--messages (thunk)
  (let (msgs)
    (cl-letf (((symbol-function 'message)
               (lambda (fmt &rest args) (when fmt (push (apply #'format fmt args) msgs)))))
      (funcall thunk))
    (nreverse msgs)))

;;; initial major mode

(ert-deftest lsc/initial-mode-nil-and-symbol ()
  (let ((doom-scratch-initial-major-mode nil))
    (should-not (doom--scratch-buffer-initial-mode)))
  (let ((doom-scratch-initial-major-mode 'text-mode))
    (should (eq (doom--scratch-buffer-initial-mode) 'text-mode))))

(ert-deftest lsc/initial-mode-t-inherits-from-ordinary-buffer ()
  (let ((doom-scratch-initial-major-mode t))
    (with-temp-buffer
      (rename-buffer "lsc-code.el")
      (emacs-lisp-mode)
      (should (eq (doom--scratch-buffer-initial-mode) 'emacs-lisp-mode)))))

(ert-deftest lsc/initial-mode-t-skips-unsuitable-buffers ()
  (let ((doom-scratch-initial-major-mode t))
    (with-temp-buffer
      (rename-buffer "lsc-ro")
      (text-mode)
      (setq buffer-read-only t)
      (should-not (doom--scratch-buffer-initial-mode)))
    (with-temp-buffer
      (rename-buffer "lsc-special")
      (special-mode)
      (should-not (doom--scratch-buffer-initial-mode)))
    (dolist (name '("*Messages*" " *hidden*" "*lsc-star*"))
      (with-temp-buffer
        (rename-buffer name t)
        (text-mode)
        (should-not (doom--scratch-buffer-initial-mode))))))

;;; loading persisted state

(ert-deftest lsc/load-persistent-without-file-sets-default-project-and-creates-dir ()
  (lsc--with-env
    (with-temp-buffer
      (should-not (doom--load-persistent-scratch-buffer nil))
      (should (equal doom-scratch-current-project "__default"))
      (should (file-directory-p doom-scratch-dir)))))

(ert-deftest lsc/load-persistent-restores-content-point-and-mode ()
  (lsc--with-env
    (lsc--write-saved "proj" "(a b)\n(c)" 4 'emacs-lisp-mode)
    (with-temp-buffer
      (insert "stale")
      (should (eq (doom--load-persistent-scratch-buffer "proj") t))
      (should (equal doom-scratch-current-project "proj"))
      (should (equal (buffer-string) "(a b)\n(c)"))
      (should (= (point) 4))
      (should (eq major-mode 'emacs-lisp-mode)))))

(ert-deftest lsc/load-persistent-reads-only-its-own-project-file ()
  (lsc--with-env
    (lsc--write-saved "other" "other" 1 'text-mode)
    (with-temp-buffer
      (should-not (doom--load-persistent-scratch-buffer "proj"))
      (should (equal (buffer-string) "")))))

;;; doom-scratch-buffer

(ert-deftest lsc/scratch-buffer-creates-named-buffer-in-directory ()
  (lsc--with-env
    (let ((buf (doom-scratch-buffer nil nil lsc--dir)))
      (should (equal (buffer-name buf) lsc--default-name))
      (should (equal (buffer-local-value 'default-directory buf) lsc--dir))
      (should (memq buf doom-scratch-buffers))
      (should (equal (buffer-local-value 'doom-scratch-current-project buf) "__default")))))

(ert-deftest lsc/scratch-buffer-project-name-selects-buffer-and-file ()
  (lsc--with-env
    (lsc--write-saved "proj" "saved" 2 'text-mode)
    (let ((buf (doom-scratch-buffer nil nil lsc--dir "proj")))
      (should (equal (buffer-name buf) lsc--project-name))
      (with-current-buffer buf
        (should (equal (buffer-string) "saved"))
        (should (eq major-mode 'text-mode))))))

(ert-deftest lsc/scratch-buffer-applies-mode-only-to-fresh-fundamental-buffer ()
  (lsc--with-env
    (let ((buf (doom-scratch-buffer nil #'text-mode lsc--dir)))
      (should (eq (buffer-local-value 'major-mode buf) 'text-mode)))
    (kill-buffer lsc--default-name)
    ;; A saved mode wins over the requested one.
    (lsc--write-saved "__default" "x" 1 'emacs-lisp-mode)
    (let ((buf (doom-scratch-buffer nil #'text-mode lsc--dir)))
      (should (eq (buffer-local-value 'major-mode buf) 'emacs-lisp-mode)))))

(ert-deftest lsc/scratch-buffer-existing-buffer-is-not-reloaded ()
  (lsc--with-env
    (lsc--write-saved "__default" "disk" 1 'text-mode)
    (with-current-buffer (doom-scratch-buffer nil nil lsc--dir)
      (erase-buffer)
      (insert "live edit"))
    (let ((buf (doom-scratch-buffer nil nil lsc--dir)))
      (should (equal (with-current-buffer buf (buffer-string)) "live edit"))
      (should (= (cl-count buf doom-scratch-buffers) 1)))))

(ert-deftest lsc/scratch-buffer-dont-restore-erases-content ()
  (lsc--with-env
    (with-current-buffer (doom-scratch-buffer nil nil lsc--dir)
      (insert "something"))
    (let ((buf (doom-scratch-buffer t nil lsc--dir)))
      (should (equal (with-current-buffer buf (buffer-string)) "")))))

(ert-deftest lsc/scratch-buffer-runs-created-hook-in-buffer ()
  (lsc--with-env
    (let (seen)
      (add-hook 'doom-scratch-buffer-created-hook (lambda () (push (buffer-name) seen)))
      (doom-scratch-buffer nil nil lsc--dir)
      (should (equal seen (list lsc--default-name))))))

(ert-deftest lsc/scratch-buffer-persists-on-kill ()
  (lsc--with-env
    (with-current-buffer (doom-scratch-buffer nil #'text-mode lsc--dir "proj")
      (insert "hello")
      (goto-char 3))
    (kill-buffer lsc--project-name)
    (should (equal (lsc--read-saved "proj") '("hello" 3 text-mode)))))

(ert-deftest lsc/scratch-buffer-roundtrips-through-disk ()
  (lsc--with-env
    (with-current-buffer (doom-scratch-buffer nil #'emacs-lisp-mode lsc--dir)
      (insert "(+ 1 2)\n;; note")
      (goto-char 5))
    (kill-buffer lsc--default-name)
    (let ((buf (doom-scratch-buffer nil nil lsc--dir)))
      (with-current-buffer buf
        (should (equal (buffer-string) "(+ 1 2)\n;; note"))
        (should (= (point) 5))
        (should (eq major-mode 'emacs-lisp-mode))))))

(ert-deftest lsc/scratch-buffer-kill-works-when-scratch-dir-is-missing ()
  (lsc--with-env
    (with-current-buffer (doom-scratch-buffer t nil lsc--dir)
      (insert "x"))
    (kill-buffer lsc--default-name)
    (should (file-exists-p (lsc--file "__default")))))

(ert-deftest lsc/scratch-buffer-switch-hooks-persist-once ()
  (lsc--with-env
    (with-current-buffer (doom-scratch-buffer nil nil lsc--dir)
      (insert "v1"))
    (run-hooks 'doom-switch-buffer-hook)
    (should (equal (car (lsc--read-saved "__default")) "v1"))
    ;; Transient: the hook removed itself, so a later edit is not saved by it.
    (with-current-buffer lsc--default-name (insert "+v2"))
    (run-hooks 'doom-switch-buffer-hook)
    (should (equal (car (lsc--read-saved "__default")) "v1"))
    (run-hooks 'doom-switch-window-hook)
    (should (equal (car (lsc--read-saved "__default")) "v1+v2"))))

(ert-deftest lsc/scratch-buffer-hook-not-added-in-batch-for-kill-emacs ()
  (should-not (memq #'doom-persist-scratch-buffers-h kill-emacs-hook)))

;;; persisting all

(ert-deftest lsc/persist-buffer-uses-default-file-without-project ()
  (lsc--with-env
    (make-directory doom-scratch-dir t)
    (with-temp-buffer
      (insert "body")
      (let ((doom-scratch-current-project nil))
        (doom-persist-scratch-buffer-h)))
    (should (equal (car (lsc--read-saved "__default")) "body"))))

(ert-deftest lsc/persist-buffers-drops-dead-buffers-and-saves-live-ones ()
  (lsc--with-env
    (let ((live (doom-scratch-buffer nil nil lsc--dir "a"))
          (dead (doom-scratch-buffer nil nil lsc--dir "b")))
      (with-current-buffer live (insert "A"))
      (with-current-buffer dead (remove-hook 'kill-buffer-hook #'doom-persist-scratch-buffer-h t))
      (kill-buffer dead)
      (doom-persist-scratch-buffers-h)
      (should (equal doom-scratch-buffers (list live)))
      (should (equal (car (lsc--read-saved "a")) "A"))
      (should-not (file-exists-p (lsc--file "b"))))))

(ert-deftest lsc/after-switch-keeps-visible-scratch-buffers ()
  (lsc--with-env
    (let ((buf (doom-scratch-buffer nil nil lsc--dir)))
      (switch-to-buffer buf)
      (add-hook 'doom-switch-buffer-hook #'doom-persist-scratch-buffers-after-switch-h)
      (doom-persist-scratch-buffers-after-switch-h)
      (should (buffer-live-p buf))
      (should (memq #'doom-persist-scratch-buffers-after-switch-h doom-switch-buffer-hook)))))

(ert-deftest lsc/after-switch-kills-hidden-scratch-buffers-and-saves-them ()
  (lsc--with-env
    (let ((buf (doom-scratch-buffer nil nil lsc--dir)))
      (with-current-buffer buf (insert "kept"))
      (switch-to-buffer "*scratch*")
      (add-hook 'doom-switch-buffer-hook #'doom-persist-scratch-buffers-after-switch-h)
      (doom-persist-scratch-buffers-after-switch-h)
      (should-not (buffer-live-p buf))
      (should-not (memq #'doom-persist-scratch-buffers-after-switch-h doom-switch-buffer-hook))
      (should (equal (car (lsc--read-saved "__default")) "kept")))))

;;; commands

(ert-deftest lsc/open-scratch-buffer-pops-it-up ()
  (lsc--with-env
    (let ((buf (doom/open-scratch-buffer)))
      (should (equal (buffer-name buf) lsc--default-name))
      (should (get-buffer-window buf))
      (should (equal (buffer-local-value 'default-directory buf) lsc--dir)))))

(ert-deftest lsc/open-scratch-buffer-project-uses-project-name ()
  (lsc--with-env
    (let ((buf (doom/open-scratch-buffer nil t)))
      (should (equal (buffer-name buf) lsc--project-name))
      (should (get-buffer-window buf)))))

(ert-deftest lsc/open-scratch-buffer-prefix-arg-does-not-restore ()
  (lsc--with-env
    (lsc--write-saved "__default" "old" 1 'text-mode)
    (let ((buf (doom/open-scratch-buffer t)))
      (should (equal (with-current-buffer buf (buffer-string)) "")))))

(ert-deftest lsc/open-scratch-buffer-honours-initial-mode ()
  (lsc--with-env
    (let* ((doom-scratch-initial-major-mode 'text-mode)
           (buf (doom/open-scratch-buffer)))
      (should (eq (buffer-local-value 'major-mode buf) 'text-mode)))))

(ert-deftest lsc/switch-to-scratch-buffer-reuses-the-selected-window ()
  (lsc--with-env
    (let ((win (selected-window))
          (buf (doom/switch-to-scratch-buffer)))
      (should (eq (window-buffer win) buf))
      (should (one-window-p)))))

(ert-deftest lsc/project-scratch-variants-use-project-buffer ()
  (lsc--with-env
    (let ((buf (doom/open-project-scratch-buffer)))
      (should (equal (buffer-name buf) lsc--project-name)))
    (kill-buffer lsc--project-name)
    (let ((win (selected-window))
          (buf (doom/switch-to-project-scratch-buffer)))
      (should (equal (buffer-name buf) lsc--project-name))
      (should (eq (window-buffer win) buf)))))

(ert-deftest lsc/toggle-scratch-buffer-opens-then-closes-window ()
  (lsc--with-env
    (split-window-below)
    (let ((buf (progn (doom/toggle-scratch-buffer nil nil 'same-window)
                      (get-buffer lsc--default-name))))
      (should (get-buffer-window buf))
      (doom/toggle-scratch-buffer nil nil 'same-window)
      (should-not (get-buffer-window buf))
      (should (= (length (window-list)) 1))
      (doom/toggle-scratch-buffer nil nil 'same-window)
      (should (get-buffer-window buf)))))

(ert-deftest lsc/toggle-scratch-buffer-prefix-arg-closes-window-keeps-text ()
  (lsc--with-env
    (split-window-below)
    (doom/toggle-scratch-buffer nil nil 'same-window)
    (let ((buf (get-buffer lsc--default-name)))
      (with-current-buffer buf (insert "keep me"))
      (doom/toggle-scratch-buffer '(4) nil 'same-window)
      (should-not (get-buffer-window buf))
      (should (equal (with-current-buffer buf (buffer-string)) "keep me")))))

(ert-deftest lsc/toggle-scratch-buffer-only-window-closes-without-error ()
  (lsc--with-env
    (doom/toggle-scratch-buffer nil nil 'same-window)
    (let ((buf (get-buffer lsc--default-name)))
      (with-current-buffer buf (insert "keep me"))
      (doom/toggle-scratch-buffer nil nil 'same-window)
      (should-not (eq (window-buffer (selected-window)) buf))
      (should (buffer-live-p buf))
      (should (equal (with-current-buffer buf (buffer-string)) "keep me")))))

(ert-deftest lsc/toggle-project-scratch-buffer-targets-project-buffer ()
  (lsc--with-env
    (split-window-below)
    (doom/toggle-project-scratch-buffer nil 'same-window)
    (should (get-buffer-window lsc--project-name))
    (should-not (get-buffer lsc--default-name))
    (doom/toggle-project-scratch-buffer nil 'same-window)
    (should-not (get-buffer-window lsc--project-name))))

(ert-deftest lsc/revert-scratch-buffer-reloads-saved-state ()
  (lsc--with-env
    (lsc--write-saved "__default" "saved" 1 'text-mode)
    (with-current-buffer (doom-scratch-buffer nil nil lsc--dir)
      (insert " + junk")
      (let ((msgs (lsc--messages #'doom/revert-scratch-buffer)))
        (should (member "Reloaded scratch buffer" msgs)))
      (should (equal (buffer-string) "saved")))))

(ert-deftest lsc/revert-scratch-buffer-without-saved-file-keeps-content ()
  (lsc--with-env
    (with-current-buffer (doom-scratch-buffer t nil lsc--dir)
      (insert "fresh")
      (should-not (member "Reloaded scratch buffer" (lsc--messages #'doom/revert-scratch-buffer)))
      (should (equal (buffer-string) "fresh")))))

(ert-deftest lsc/revert-scratch-buffer-rejects-other-buffers ()
  (with-temp-buffer
    (should-error (doom/revert-scratch-buffer) :type 'user-error)))

(ert-deftest lsc/delete-persistent-file-removes-chosen-file-only ()
  (lsc--with-env
    (lsc--write-saved "a" "A" 1 'text-mode)
    (lsc--write-saved "b" "B" 1 'text-mode)
    (let (args)
      (cl-letf (((symbol-function 'read-file-name)
                 (lambda (&rest a) (setq args a) (lsc--file "a"))))
        (let ((msgs (lsc--messages #'doom/delete-persistent-scratch-file)))
          (should (cl-some (lambda (m) (string-prefix-p "Successfully deleted" m)) msgs))))
      (should (equal (nth 1 args) doom-scratch-dir)))
    (should-not (file-exists-p (lsc--file "a")))
    (should (file-exists-p (lsc--file "b")))))

(ert-deftest lsc/delete-persistent-file-reports-missing-file ()
  (lsc--with-env
    (lsc--write-saved "b" "B" 1 'text-mode)
    (cl-letf (((symbol-function 'read-file-name) (lambda (&rest _) (lsc--file "nope"))))
      (let ((msgs (lsc--messages #'doom/delete-persistent-scratch-file)))
        (should (cl-some (lambda (m) (string-match-p "does not exist" m)) msgs))))
    (should (file-exists-p (lsc--file "b")))))

(ert-deftest lsc/delete-persistent-file-creates-missing-dir-before-prompting ()
  (lsc--with-env
    (cl-letf (((symbol-function 'read-file-name)
               (lambda (&rest _) (should (file-directory-p doom-scratch-dir)) (lsc--file "x"))))
      (lsc--messages #'doom/delete-persistent-scratch-file))))

(ert-deftest lsc/delete-persistent-file-with-arg-clears-directory ()
  (lsc--with-env
    (lsc--write-saved "a" "A" 1 'text-mode)
    (lsc--write-saved "b" "B" 1 'text-mode)
    (let ((msgs (lsc--messages (lambda () (doom/delete-persistent-scratch-file t)))))
      (should (cl-some (lambda (m) (string-prefix-p "Cleared" m)) msgs)))
    (should-not (file-exists-p doom-scratch-dir))))

(ert-deftest lsc/delete-persistent-file-prefix-arg-clears-directory-interactively ()
  (lsc--with-env
    (lsc--write-saved "a" "A" 1 'text-mode)
    (cl-letf (((symbol-function 'read-file-name) (lambda (&rest _) (lsc--file "nope"))))
      (let ((current-prefix-arg '(4)))
        (lsc--messages (lambda () (call-interactively #'doom/delete-persistent-scratch-file)))))
    (should-not (file-exists-p doom-scratch-dir))))

;;; lib-scratch-tests.el ends here
