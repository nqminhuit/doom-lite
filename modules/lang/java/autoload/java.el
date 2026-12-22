;;; lang/java/autoload/java.el -*- lexical-binding: t; -*-

;; Helper used by the abbrev templates
;;;###autoload
(defun +java-current-class ()
  "Get the class name for the current file."
  (cond ((doom-special-buffer-p (current-buffer))
         "{ClassName}")
        ((and (not (eq major-mode 'java-mode))
              (not (eq major-mode 'java-ts-mode))
              (user-error "Not in java-mode or java-ts-mode")))
        (buffer-file-name
         (file-name-sans-extension (file-name-base (buffer-file-name))))
        ((user-error "Can't deduce the class name"))))
