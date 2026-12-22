;;; comint-output-tests.el --- protect-output advice on comint-output-filter -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'comint)
(require 'seq)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(defconst cot--root th-root)

(th-load-core)

(defun cot--install-advice ()
  "Eval the comint block of lisp/doom-emacs.el, which installs `protect-output'."
  (unless (get 'cot--install-advice 'done)
    (with-temp-buffer
      (insert-file-contents (expand-file-name "lisp/doom-emacs.el" cot--root))
      (goto-char (point-min))
      (re-search-forward "^(with-eval-after-load 'comint" nil nil)
      (goto-char (match-beginning 0))
      (eval (read (current-buffer)) t))
    (put 'cot--install-advice 'done t)))

(defconst cot--text
  (mapconcat (lambda (n) (format "\e[3%dmline %02d of coloured output\e[0m\n" (mod n 7) n))
             (number-sequence 1 40) ""))

(defmacro cot--with-cat (proc &rest body)
  "Run BODY with PROC bound to a `cat' comint process in a fresh buffer."
  (declare (indent 1))
  `(let* ((buf (make-comint-in-buffer "cot-cat" (generate-new-buffer " *cot-cat*") "cat"))
          (,proc (get-buffer-process buf)))
     (unwind-protect (progn ,@body)
       (when (process-live-p ,proc) (delete-process ,proc))
       (kill-buffer buf))))

(defun cot--unprotected (proc)
  "Positions from the last input start up to the process mark that lack `read-only'."
  (with-current-buffer (process-buffer proc)
    (cl-loop with end = (1- (marker-position (process-mark proc)))
             for p from (marker-position comint-last-input-start) below end
             unless (get-text-property p 'read-only) collect p)))

(cot--install-advice)

(ert-deftest cot/protect-output-marks-prior-output-read-only-per-chunk ()
  (dolist (size '(1 7 100))
    (cot--with-cat proc
      (dolist (chunk (seq-partition cot--text size))
        (comint-output-filter proc chunk)
        (should-not (cot--unprotected proc))))))

(ert-deftest cot/protect-output-protects-sent-input-after-next-chunk ()
  (cot--with-cat proc
    (comint-output-filter proc "prompt> ")
    (with-current-buffer (process-buffer proc)
      (goto-char (point-max))
      (insert "x")
      (comint-send-input))
    (comint-output-filter proc "out\n")
    (should-not (cot--unprotected proc))
    (with-current-buffer (process-buffer proc)
      (should (get-text-property (marker-position comint-last-input-start) 'read-only)))))

;;; comint-output-tests.el ends here
