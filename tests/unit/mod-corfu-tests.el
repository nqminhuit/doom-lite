;;; mod-corfu-tests.el --- completion/corfu commands that carry doom-lite's own logic -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)

(defconst mcf--root
  (expand-file-name "../../" (file-name-directory (or load-file-name buffer-file-name))))

(load (expand-file-name "lisp/doom-lib.el" mcf--root) nil t)

;; Corfu and cape are absent in CI; declare the state the module reads.
(defvar corfu-separator ?\s)
(defvar corfu-auto nil)
(defvar corfu--candidates nil)
(defvar corfu--total 0)
(defvar-local corfu-mode nil)
(defvar cape-dabbrev-buffer-function nil)
(defvar evil-complete-all-buffers nil)
;; The commands `require' cape before use; pretend it is loaded (every cape call is stubbed below).
(provide 'cape)

(load (expand-file-name "modules/completion/corfu/autoload.el" mcf--root) nil t)

(defvar mcf--log nil "Calls made to stubbed corfu/cape functions, newest first.")

(defmacro mcf--with-stubs (&rest body)
  "Run BODY with the corfu/cape entry points replaced by recorders."
  (declare (indent 0))
  `(let ((mcf--log nil))
     (cl-letf (((symbol-function 'cape-dabbrev)
                (lambda (&optional arg)
                  (push (list 'cape-dabbrev arg cape-dabbrev-buffer-function) mcf--log)))
               ((symbol-function 'cape-same-mode-buffers) #'ignore)
               ((symbol-function 'corfu-next) (lambda (n) (push (list 'next n) mcf--log)))
               ((symbol-function 'corfu-previous) (lambda (n) (push (list 'previous n) mcf--log)))
               ((symbol-function 'corfu--goto) (lambda (i) (push (list 'goto i) mcf--log)))
               ((symbol-function 'corfu-insert-separator)
                (lambda () (interactive) (push 'insert-separator mcf--log))))
       ,@body)))

;;; +corfu/smart-sep-toggle-escape

(ert-deftest mod-corfu/separator-inserted-when-none-before-point ()
  (mcf--with-stubs
    (with-temp-buffer
      (insert "foo")
      (+corfu/smart-sep-toggle-escape)
      (should (equal mcf--log '(insert-separator))))))

(ert-deftest mod-corfu/separator-gets-escaped ()
  (mcf--with-stubs
    (with-temp-buffer
      (insert "foo ")
      (+corfu/smart-sep-toggle-escape)
      (should (equal (buffer-string) "foo\\ "))
      (should (= (point) (point-max)))
      (should-not mcf--log))))

(ert-deftest mod-corfu/escaped-separator-gets-unescaped ()
  (mcf--with-stubs
    (with-temp-buffer
      (insert "foo\\ ")
      (+corfu/smart-sep-toggle-escape)
      (should (equal (buffer-string) "foo"))
      (should-not mcf--log))))

(ert-deftest mod-corfu/separator-honours-custom-separator-char ()
  (mcf--with-stubs
    (let ((corfu-separator ?_))
      (with-temp-buffer
        (insert "a_")
        (+corfu/smart-sep-toggle-escape)
        (should (equal (buffer-string) "a\\_"))))))

;;; +corfu/toggle-auto-complete

(defun mcf--post-command-local-p (buf)
  (with-current-buffer buf
    (and (memq 'corfu-auto--post-command (buffer-local-value 'post-command-hook buf)) t)))

(ert-deftest mod-corfu/toggle-auto-flips-the-flag-and-reports-when-interactive ()
  (let ((corfu-auto nil) msgs)
    (cl-letf (((symbol-function 'message) (lambda (fmt &rest a) (push (apply #'format fmt a) msgs))))
      (should (eq (+corfu/toggle-auto-complete 'interactive) t))
      (should (eq corfu-auto t))
      (should (equal (car msgs) "Corfu auto-complete enabled"))
      (+corfu/toggle-auto-complete 'interactive)
      (should-not corfu-auto)
      (should (equal (car msgs) "Corfu auto-complete disabled"))
      (setq msgs nil)
      (+corfu/toggle-auto-complete)
      (should-not msgs))))

(ert-deftest mod-corfu/toggle-auto-adds-hook-only-in-corfu-buffers ()
  (let ((corfu-auto nil)
        (on (generate-new-buffer " mcf-on"))
        (off (generate-new-buffer " mcf-off")))
    (unwind-protect
        (progn
          (with-current-buffer on (setq corfu-mode t))
          (+corfu/toggle-auto-complete)
          (should (mcf--post-command-local-p on))
          (should-not (mcf--post-command-local-p off))
          (+corfu/toggle-auto-complete)
          (should-not (mcf--post-command-local-p on)))
      (kill-buffer on)
      (kill-buffer off))))

;;; +corfu/move-to-minibuffer

(ert-deftest mod-corfu/move-to-minibuffer-needs-active-completion ()
  (let ((completion-in-region--data nil))
    (should-error (+corfu/move-to-minibuffer) :type 'user-error)))

(ert-deftest mod-corfu/move-to-minibuffer-without-ui-errors ()
  (let ((completion-in-region--data '(1 3 tbl nil nil)))
    (should-error (+corfu/move-to-minibuffer) :type 'user-error)))

(ert-deftest mod-corfu/move-to-minibuffer-hands-region-to-consult ()
  (let ((completion-in-region--data '(1 3 "table" "pred" (:annotation-function ann)))
        seen)
    (cl-letf (((symbol-function 'consult-completion-in-region)
               (lambda (&rest args)
                 (setq seen (list args completion-extra-properties completion-cycle-threshold)))))
      (let ((completion-cycle-threshold 3))
        (+corfu/move-to-minibuffer)
        (should (equal seen '((1 3 "table" "pred") (:annotation-function ann) nil)))
        (should (= completion-cycle-threshold 3))))))

;;; +corfu/dabbrev-*

(ert-deftest mod-corfu/dabbrev-this-buffer-scans-current-buffer-only ()
  (mcf--with-stubs
    (+corfu/dabbrev-this-buffer)
    (should (equal mcf--log '((cape-dabbrev t current-buffer))))))

(ert-deftest mod-corfu/dabbrev-or-next-moves-in-open-popup ()
  (mcf--with-stubs
    (let ((corfu--candidates '("a" "b")))
      (+corfu/dabbrev-or-next 2)
      (should (equal mcf--log '((next 2)))))))

(ert-deftest mod-corfu/dabbrev-or-next-opens-popup-on-first-candidate ()
  (mcf--with-stubs
    (let ((corfu--candidates nil) (corfu--total 3))
      (+corfu/dabbrev-or-next nil)
      (should (equal (reverse mcf--log) '((cape-dabbrev t current-buffer) (goto 0)))))))

(ert-deftest mod-corfu/dabbrev-or-next-skips-goto-without-candidates ()
  (mcf--with-stubs
    (let ((corfu--candidates nil) (corfu--total 0))
      (+corfu/dabbrev-or-next 1)
      (should (equal mcf--log '((cape-dabbrev t current-buffer)))))))

(ert-deftest mod-corfu/dabbrev-or-next-follows-evil-all-buffers-setting ()
  (mcf--with-stubs
    (let ((corfu--candidates nil) (corfu--total 0) (evil-complete-all-buffers t))
      (+corfu/dabbrev-or-next 1)
      (should (equal mcf--log '((cape-dabbrev t cape-same-mode-buffers)))))))

(ert-deftest mod-corfu/dabbrev-or-last-moves-in-open-popup ()
  (mcf--with-stubs
    (let ((corfu--candidates '("a" "b")))
      (+corfu/dabbrev-or-last 1)
      (should (equal mcf--log '((previous 1)))))))

(ert-deftest mod-corfu/dabbrev-or-last-wraps-to-the-end ()
  (mcf--with-stubs
    (let ((corfu--candidates nil) (corfu--total 5))
      (+corfu/dabbrev-or-last 1)
      (should (equal (car mcf--log) '(goto 4)))
      (+corfu/dabbrev-or-last nil)
      (should (equal (car mcf--log) '(goto 4)))
      (+corfu/dabbrev-or-last 2)
      (should (equal (car mcf--log) '(goto 3))))))

(ert-deftest mod-corfu/dabbrev-or-last-follows-evil-all-buffers-setting ()
  (mcf--with-stubs
    (let ((corfu--candidates nil) (corfu--total 0) (evil-complete-all-buffers t))
      (+corfu/dabbrev-or-last 1)
      (should (equal mcf--log '((cape-dabbrev t cape-same-mode-buffers)))))))

;;; mod-corfu-tests.el ends here
