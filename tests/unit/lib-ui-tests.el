;;; lib-ui-tests.el --- lisp/lib/ui.el -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'display-line-numbers)

(defconst lui--root
  (expand-file-name "../../" (file-name-directory (or load-file-name buffer-file-name))))

(load (expand-file-name "lisp/doom-lib.el" lui--root) nil t)
(load (expand-file-name "lisp/lib/buffers.el" lui--root) nil t)
(load (expand-file-name "lisp/lib/ui.el" lui--root) nil t)

(defvar doom--line-number-style)
(defvar doom-switch-window-hook nil)
(defvar posframe--frame nil)
(defvar lui--deleted nil)

(defmacro lui--with-clean-windows (&rest body)
  "Run BODY in one window of a fresh buffer, then restore the window layout."
  (declare (indent 0))
  `(save-window-excursion
     (delete-other-windows)
     (switch-to-buffer (generate-new-buffer " *lui-main*"))
     (unwind-protect (progn ,@body)
       (let ((buf (current-buffer)))
         (delete-other-windows)
         (switch-to-buffer "*scratch*")
         (kill-buffer buf)))))

(defmacro lui--capture-messages (&rest body)
  "Run BODY; return the formatted `message' outputs as a list, oldest first."
  (declare (indent 0))
  `(let (lui--msgs)
     (cl-letf (((symbol-function 'message)
                (lambda (fmt &rest args)
                  (when fmt (setq lui--msgs (append lui--msgs (list (apply #'format fmt args))))))))
       ,@body)
     lui--msgs))

;;; doom-quit-p

(ert-deftest lui/quit-p-no-real-buffers-never-prompts ()
  (cl-letf (((symbol-function 'doom-buffer-list) (lambda () nil))
            ((symbol-function 'yes-or-no-p) (lambda (&rest _) (error "prompted"))))
    (should (eq (doom-quit-p) t))))

(ert-deftest lui/quit-p-real-buffer-prompts-with-given-text ()
  (let (asked)
    (cl-letf (((symbol-function 'doom-buffer-list) (lambda () (list (current-buffer))))
              ((symbol-function 'doom-real-buffer-p) #'always)
              ((symbol-function 'yes-or-no-p) (lambda (p) (setq asked p) t)))
      (let ((use-dialog-box nil))
        (should (eq (doom-quit-p "Close frame?") t))
        (should (equal asked "Close frame?"))
        (doom-quit-p)
        (should (equal asked "Really quit Emacs?"))))))

(ert-deftest lui/quit-p-declined-returns-nil-and-says-aborted ()
  (let ((use-dialog-box nil))
    (cl-letf (((symbol-function 'doom-buffer-list) (lambda () (list (current-buffer))))
              ((symbol-function 'doom-real-buffer-p) #'always)
              ((symbol-function 'yes-or-no-p) (lambda (&rest _) nil)))
      (let ((msgs (lui--capture-messages (should-not (doom-quit-p)))))
        (should (equal msgs '("Aborted")))))))

(ert-deftest lui/quit-p-uses-dialog-when-enabled ()
  (let ((use-dialog-box t) dialog)
    (cl-letf (((symbol-function 'doom-buffer-list) (lambda () (list (current-buffer))))
              ((symbol-function 'doom-real-buffer-p) #'always)
              ((symbol-function 'x-popup-dialog)
               (lambda (_pos contents &rest _) (setq dialog contents) t))
              ((symbol-function 'yes-or-no-p) (lambda (&rest _) (error "wrong prompt"))))
      (should (eq (doom-quit-p) t))
      (should (equal (car dialog) "Really quit Emacs?")))))

(ert-deftest lui/quit-p-ignores-unreal-buffers ()
  (let ((buf (generate-new-buffer " *lui-hidden*")))
    (unwind-protect
        (cl-letf (((symbol-function 'doom-buffer-list) (lambda () (list buf)))
                  ((symbol-function 'yes-or-no-p) (lambda (&rest _) (error "prompted"))))
          (should (eq (doom-quit-p) t)))
      (kill-buffer buf))))

;;; doom-shut-up-a

(ert-deftest lui/shut-up-a-passes-args-and-returns-value ()
  (should (equal (doom-shut-up-a #'list 1 2 3) '(1 2 3))))

(ert-deftest lui/shut-up-a-keeps-messages-out-of-the-log ()
  (with-current-buffer (get-buffer-create "*Messages*")
    (let ((before (buffer-size)))
      (doom-shut-up-a (lambda () (message "lui-noisy-%d" 1) (princ "lui-stdout")))
      (should (= before (buffer-size))))))

;;; line numbers

(ert-deftest lui/disable-line-numbers-turns-the-mode-off ()
  (with-temp-buffer
    (display-line-numbers-mode 1)
    (should display-line-numbers-mode)
    (doom-disable-line-numbers-h)
    (should-not display-line-numbers-mode)))

(ert-deftest lui/disable-line-numbers-noop-when-already-off ()
  (with-temp-buffer
    (should-not (bound-and-true-p display-line-numbers))
    (doom-disable-line-numbers-h)
    (should-not display-line-numbers-mode)))

(defun lui--cycle-styles (type n &optional visual)
  "Call `doom/toggle-line-numbers' N times with TYPE; return `display-line-numbers' after each."
  (let ((old (and (boundp 'doom--line-number-style) doom--line-number-style))
        (display-line-numbers-type type)
        out)
    (setq doom--line-number-style type)
    (unwind-protect
        (with-temp-buffer
          (when visual (visual-line-mode 1))
          (dotimes (_ n)
            (lui--capture-messages (doom/toggle-line-numbers))
            (push display-line-numbers out))
          (nreverse out))
      (setq doom--line-number-style old))))

(ert-deftest lui/toggle-line-numbers-cycles-from-absolute ()
  (should (equal (lui--cycle-styles t 4) '(relative nil t relative))))

(ert-deftest lui/toggle-line-numbers-cycles-from-relative-default ()
  (should (equal (lui--cycle-styles 'relative 4) '(t nil relative t))))

(ert-deftest lui/toggle-line-numbers-uses-visual-with-visual-line-mode ()
  (should (equal (lui--cycle-styles t 3 t) '(visual nil t))))

(ert-deftest lui/toggle-line-numbers-from-disabled-style ()
  (should (equal (lui--cycle-styles nil 3) '(t relative nil))))

(ert-deftest lui/toggle-line-numbers-announces-style ()
  (let ((display-line-numbers-type t)
        (doom--line-number-style t))
    (with-temp-buffer
      (should (equal (lui--capture-messages (doom/toggle-line-numbers))
                     '("Switched to relative line numbers")))
      (should (equal (lui--capture-messages (doom/toggle-line-numbers))
                     '("Switched to disabled line numbers"))))))

;;; childframes

(defmacro lui--with-fake-frames (frames params &rest body)
  "Run BODY with `frame-list' = FRAMES and `frame-parameter' read from alist PARAMS.
PARAMS maps (FRAME . PARAM) to a value, FRAME nil meaning the selected frame.
Afterwards `lui--deleted' holds (FRAME . `delete-frame-functions') per deletion."
  (declare (indent 2))
  `(progn
     (setq lui--deleted nil)
     (cl-letf (((symbol-function 'frame-list) (lambda () ,frames))
               ((symbol-function 'frame-parameter)
                (lambda (f p) (cdr (assoc (cons f p) ,params))))
               ((symbol-function 'delete-frame)
                (lambda (f &optional _force)
                  (push (cons f delete-frame-functions) lui--deleted))))
       ,@body)
     (setq lui--deleted (nreverse lui--deleted))))

(ert-deftest lui/kill-childframes-deletes-posframes ()
  (lui--with-fake-frames '(main pf) '(((pf . posframe-buffer) . " *pf*"))
    (doom-kill-childframes-h))
  (should (equal (mapcar #'car lui--deleted) '(pf)))
  ;; `delete-frame-functions' is bound to nil so hooks cannot resurrect them.
  (should-not (cdr (car lui--deleted))))

(ert-deftest lui/kill-childframes-keeps-plain-frames ()
  (lui--with-fake-frames '(a b) nil
    (doom-kill-childframes-h))
  (should-not lui--deleted))

(ert-deftest lui/kill-childframes-accepts-hook-args ()
  (lui--with-fake-frames '(a) nil
    (should-not (doom-kill-childframes-h 'x 'y))))

;; The parent-frame check reads the selected frame instead of the loop's frame.
(ert-deftest lui/kill-childframes-checks-each-frame-not-the-selected-one ()
  :expected-result :failed
  (lui--with-fake-frames '(a b) '(((nil . parent-frame) . child))
    (doom-kill-childframes-h))
  (should-not lui--deleted))

(ert-deftest lui/kill-childframes-kills-posframe-buffers ()
  (let ((buf (generate-new-buffer " *lui-pf*"))
        killed)
    (unwind-protect
        (progn
          (provide 'posframe)
          (with-current-buffer buf (setq-local posframe--frame 'some-frame))
          (cl-letf (((symbol-function 'posframe--kill-buffer)
                     (lambda (b) (push b killed))))
            (lui--with-fake-frames '(main) nil
              (doom-kill-childframes-h)))
          (should (equal killed (list buf))))
      (setq features (delq 'posframe features))
      (kill-buffer buf))))

;;; frames

(ert-deftest lui/delete-frame-with-prompt-confirms-with-several-frames ()
  (let (deleted prompt)
    (cl-letf (((symbol-function 'frame-list) (lambda () '(a b)))
              ((symbol-function 'doom-quit-p) (lambda (p) (setq prompt p) t))
              ((symbol-function 'delete-frame) (lambda (&rest _) (setq deleted t)))
              ((symbol-function 'save-buffers-kill-emacs) (lambda (&rest _) (error "quit"))))
      (doom/delete-frame-with-prompt)
      (should deleted)
      (should (equal prompt "Close frame?")))))

(ert-deftest lui/delete-frame-with-prompt-keeps-frame-when-declined ()
  (cl-letf (((symbol-function 'frame-list) (lambda () '(a b)))
            ((symbol-function 'doom-quit-p) (lambda (_) nil))
            ((symbol-function 'delete-frame) (lambda (&rest _) (error "deleted")))
            ((symbol-function 'save-buffers-kill-emacs) (lambda (&rest _) (error "quit"))))
    (doom/delete-frame-with-prompt)))

(ert-deftest lui/delete-frame-with-prompt-quits-on-last-frame ()
  (let (quit)
    (cl-letf (((symbol-function 'frame-list) (lambda () '(a)))
              ((symbol-function 'doom-quit-p) (lambda (_) (error "prompted")))
              ((symbol-function 'save-buffers-kill-emacs) (lambda (&rest _) (setq quit t))))
      (doom/delete-frame-with-prompt)
      (should quit))))

(ert-deftest lui/set-frame-opacity-applies-to-listed-frames ()
  (let ((frame (selected-frame))
        (old (frame-parameter nil 'alpha)))
    (unwind-protect
        (progn
          (doom/set-frame-opacity 70 (list frame))
          (should (equal (frame-parameter frame 'alpha) 70)))
      (modify-frame-parameters frame `((alpha . ,old))))))

(ert-deftest lui/set-frame-opacity-t-changes-all-frames-and-defaults ()
  (let ((default-frame-alist default-frame-alist)
        (old (frame-parameter nil 'alpha)))
    (unwind-protect
        (progn
          (doom/set-frame-opacity 55 t)
          (should (equal (alist-get 'alpha default-frame-alist) 55))
          (should (equal (frame-parameter nil 'alpha) 55)))
      (modify-frame-parameters nil `((alpha . ,old))))))

(ert-deftest lui/set-frame-opacity-interactive-reads-number ()
  (let ((old (frame-parameter nil 'alpha))
        (current-prefix-arg nil) asked)
    (unwind-protect
        (cl-letf (((symbol-function 'read-number)
                   (lambda (prompt default) (setq asked (list prompt default)) 42)))
          (call-interactively #'doom/set-frame-opacity)
          (should (equal (frame-parameter nil 'alpha) 42))
          (should (equal (car asked) "Opacity (0-100): ")))
      (modify-frame-parameters nil `((alpha . ,old))))))

(ert-deftest lui/set-frame-opacity-uses-alpha-background-on-pgtk ()
  (let ((window-system 'pgtk) applied)
    (cl-letf (((symbol-function 'modify-frame-parameters)
               (lambda (_f alist) (setq applied alist))))
      (doom/set-frame-opacity 80 (list (selected-frame)))
      (should (equal applied '((alpha-background . 80)))))))

;;; windows

(ert-deftest lui/window-maximize-buffer-leaves-one-window ()
  (lui--with-clean-windows
    (split-window-right)
    (split-window-below)
    (doom/window-maximize-buffer)
    (should (one-window-p))))

(ert-deftest lui/window-maximize-buffer-moves-side-window-buffer-to-main ()
  (lui--with-clean-windows
    (let* ((buf (generate-new-buffer " *lui-side*"))
           (win (display-buffer-in-side-window buf '((side . bottom)))))
      (unwind-protect
          (progn
            (should (window-parameter win 'window-side))
            (select-window win)
            (doom/window-maximize-buffer)
            (should (one-window-p))
            (should (eq (window-buffer) buf))
            (should-not (window-parameter (selected-window) 'window-side)))
        (switch-to-buffer "*scratch*")
        (kill-buffer buf)))))

(ert-deftest lui/window-enlargen-grows-window-and-restores-dedication ()
  (lui--with-clean-windows
    (let* ((top (selected-window))
           (bottom (split-window-below))
           (before (window-height top)))
      (set-window-dedicated-p top t)
      (set-window-parameter top 'window-preserved-size '(nil . nil))
      (doom/window-enlargen)
      (should (> (window-height top) before))
      (should (window-dedicated-p top))
      (should (equal (window-parameter top 'window-preserved-size) '(nil . nil)))
      (set-window-dedicated-p top nil)
      (should (window-live-p bottom)))))

(ert-deftest lui/window-enlargen-does-not-dedicate-ordinary-windows ()
  (lui--with-clean-windows
    (split-window-below)
    (doom/window-enlargen)
    (should-not (window-dedicated-p))))

(ert-deftest lui/window-maximize-horizontally-removes-side-by-side-windows ()
  (lui--with-clean-windows
    (let ((mid (split-window-right)))
      (select-window mid)
      (split-window-right)
      (select-window mid)
      (doom/window-maximize-horizontally)
      (should (one-window-p)))))

(ert-deftest lui/window-maximize-horizontally-keeps-windows-above-and-below ()
  (lui--with-clean-windows
    (let ((top (selected-window)))
      (split-window-below)
      (select-window top)
      (split-window-right)
      (doom/window-maximize-horizontally)
      (should (= (length (window-list)) 2)))))

(ert-deftest lui/window-maximize-vertically-removes-stacked-windows ()
  (lui--with-clean-windows
    (let ((mid (split-window-below)))
      (select-window mid)
      (split-window-below)
      (select-window mid)
      (doom/window-maximize-vertically)
      (should (one-window-p)))))

(ert-deftest lui/window-maximize-vertically-keeps-side-by-side-windows ()
  (lui--with-clean-windows
    (let ((left (selected-window)))
      (split-window-right)
      (select-window left)
      (split-window-below)
      (doom/window-maximize-vertically)
      (should (= (length (window-list)) 2)))))

(ert-deftest lui/enlargened-forget-clears-params-and-unhooks ()
  (let ((frame (selected-frame)))
    (set-frame-parameter frame 'doom--maximize-last-wconf 'a)
    (set-frame-parameter frame 'doom--enlargen-last-wconf 'b)
    (add-hook 'doom-switch-window-hook #'doom--enlargened-forget-last-wconf-h)
    (unwind-protect
        (progn
          (doom--enlargened-forget-last-wconf-h)
          (should-not (frame-parameter frame 'doom--maximize-last-wconf))
          (should-not (frame-parameter frame 'doom--enlargen-last-wconf))
          (should-not (memq #'doom--enlargened-forget-last-wconf-h
                            doom-switch-window-hook)))
      (remove-hook 'doom-switch-window-hook #'doom--enlargened-forget-last-wconf-h))))

;;; narrowing

(defun lui--sync ()
  "Make the selected window's buffer current, as the command loop would."
  (set-buffer (window-buffer (selected-window))))

(defmacro lui--with-text-buffer (&rest body)
  "Run BODY in a three-line buffer shown in a clean window; kill its clones after."
  (declare (indent 0))
  `(lui--with-clean-windows
     (let ((lui--base (current-buffer)))
       (insert "one\ntwo\nthree\n")
       (goto-char (point-min))
       (unwind-protect (progn ,@body)
         (dolist (b (buffer-list))
           (when (and (buffer-live-p b) (eq (buffer-base-buffer b) lui--base))
             (kill-buffer b)))))))

(ert-deftest lui/narrow-indirectly-leaves-base-buffer-untouched ()
  (lui--with-text-buffer
    (let ((base (current-buffer)))
      (doom/narrow-buffer-indirectly 5 8)
      (lui--sync)
      (should-not (eq (current-buffer) base))
      (should (eq (buffer-base-buffer) base))
      (should (equal (buffer-string) "two"))
      (should (eq doom--narrowed-base-buffer base))
      (should (buffer-narrowed-p))
      (should-not (with-current-buffer base (buffer-narrowed-p))))))

(ert-deftest lui/widen-indirectly-returns-to-base-and-kills-clone ()
  (lui--with-text-buffer
    (let ((base (current-buffer)))
      (doom/narrow-buffer-indirectly 5 8)
      (lui--sync)
      (let ((clone (current-buffer)))
        (doom/widen-indirectly-narrowed-buffer)
        (lui--sync)
        (should (eq (current-buffer) base))
        (should-not (buffer-live-p clone))))))

(ert-deftest lui/widen-indirectly-undoes-nested-narrowing-stepwise ()
  (lui--with-text-buffer
    (let ((base (current-buffer)))
      (doom/narrow-buffer-indirectly 1 8)
      (lui--sync)
      (let ((first (current-buffer)))
        (doom/narrow-buffer-indirectly 5 8)
        (lui--sync)
        (should (equal (buffer-string) "two"))
        (doom/widen-indirectly-narrowed-buffer)
        (lui--sync)
        (should (eq (current-buffer) first))
        (should (equal (buffer-string) "one\ntwo"))
        (doom/widen-indirectly-narrowed-buffer)
        (lui--sync)
        (should (eq (current-buffer) base))))))

(ert-deftest lui/widen-indirectly-with-arg-kills-every-clone ()
  (lui--with-text-buffer
    (let ((base (current-buffer)) clones)
      (doom/narrow-buffer-indirectly 1 8)
      (lui--sync)
      (push (current-buffer) clones)
      (doom/narrow-buffer-indirectly 5 8)
      (lui--sync)
      (push (current-buffer) clones)
      (doom/widen-indirectly-narrowed-buffer t)
      (lui--sync)
      (should (eq (current-buffer) base))
      (should-not (cl-some #'buffer-live-p clones)))))

(ert-deftest lui/widen-indirectly-requires-narrowing ()
  (with-temp-buffer
    (should-error (doom/widen-indirectly-narrowed-buffer) :type 'user-error)))

(ert-deftest lui/widen-indirectly-plain-widen-without-base-buffer ()
  (with-temp-buffer
    (insert "abc def")
    (narrow-to-region 1 4)
    (setq-local doom--narrowed-base-buffer nil)
    (doom/widen-indirectly-narrowed-buffer)
    (should-not (buffer-narrowed-p))))

(ert-deftest lui/widen-indirectly-widens-when-base-was-killed ()
  (with-temp-buffer
    (insert "abc def")
    (narrow-to-region 1 4)
    (let ((dead (generate-new-buffer " *lui-dead*")))
      (kill-buffer dead)
      (setq-local doom--narrowed-base-buffer dead))
    (doom/widen-indirectly-narrowed-buffer)
    (should-not (buffer-narrowed-p))))

(ert-deftest lui/toggle-narrow-buffer-narrows-then-widens ()
  (with-temp-buffer
    (insert "one\ntwo\nthree\n")
    (doom/toggle-narrow-buffer 5 8)
    (should (equal (buffer-string) "two"))
    (doom/toggle-narrow-buffer 1 3)
    (should-not (buffer-narrowed-p))
    (should (equal (buffer-string) "one\ntwo\nthree\n"))))

;;; lib-ui-tests.el ends here
