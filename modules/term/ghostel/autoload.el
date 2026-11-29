;;; term/ghostel/autoload.el -*- lexical-binding: t; -*-
;;; Commentary:
;;; Code:

(defun +ghostel--buffer-name (&optional prefix suffix project?)
  (format "*%sghostel%s%s<%s>*"
          (or prefix "")
          (or suffix "")
          (if project?
              (concat
               ":" (if (doom-project-root)
                       (doom-project-name)
                     (file-name-nondirectory
                      (directory-file-name default-directory))))
            "")
          (if (fboundp '+workspace-current-name)
              (+workspace-current-name)
            "main")))

;;;###autoload
(defun +ghostel/toggle (&optional arg)
  "Toggle a persistent terminal popup window at project root.

If prefix ARG is non-nil, recreate the ghostel buffer in the current project's
root.

Returns the ghostel buffer."
  (interactive "P")
  (dlet ((default-directory (or (doom-project-root) default-directory)))
    (dlet ((ghostel-buffer-name (+ghostel--buffer-name "doom:" "-popup" t))
           ghostel-buffer-name-function
           confirm-kill-processes
           current-prefix-arg)
      (when arg
        (let ((buffer (get-buffer ghostel-buffer-name))
              (window (get-buffer-window ghostel-buffer-name)))
          (when (buffer-live-p buffer)
            (kill-buffer buffer))
          (when (and (window-live-p window) (not (one-window-p)))
            (delete-window window))))
      (if-let* ((win (get-buffer-window ghostel-buffer-name)))
          (delete-window win)
        (with-current-buffer (ghostel)
          ;; Don't rename the buffer or the popup manager may lose track of it.
          (setq-local ghostel-buffer-name-function nil)
          (set-window-dedicated-p (get-buffer-window) t)
          (current-buffer))))))

;;;###autoload
(defun +ghostel/here (arg)
  "Open a new ghostel buffer in the current window.

If prefix ARG is non-nil, cd into `default-directory' instead of project root.

Returns the ghostel buffer."
  (interactive "P")
  (let ((default-directory
         (if arg default-directory
           (or (doom-project-root) default-directory))))
    (ghostel-new)))

;;; autoload.el ends here
