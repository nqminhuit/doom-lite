;;; minh-commands.el --- names of the minh commands the config binds -*- lexical-binding: t; -*-
;; Usage: emacs --batch -Q -l tests/minh-commands.el --eval '(minh-commands-print-bound "config/")'
;; Shared by tests/unit/minh-autoload-tests.el and tests/smoke.sh, which must not load ert.

(require 'cl-lib)

(defun minh-commands-autoload-file-p (file)
  "Whether FILE is a module's autoload.el or one of its autoload/*.el parts."
  (string-match-p "/autoload\\(\\.el\\|/[^/]+\\.el\\)\\'" file))

(defun minh-commands-files (config-dir regexp)
  (directory-files-recursively (expand-file-name config-dir) regexp))

(defun minh-commands-autoload-files (config-dir)
  (cl-remove-if-not #'minh-commands-autoload-file-p
                    (minh-commands-files config-dir "\\.el\\'")))

(defun minh-commands-defuns (config-dir)
  "Every `defun' and `transient-define-prefix' name in the minh autoload.el files."
  (let (names)
    (dolist (f (minh-commands-autoload-files config-dir))
      (with-temp-buffer
        (insert-file-contents f)
        (while (re-search-forward "^(\\(?:defun\\|transient-define-prefix\\) \\([^ ()]+\\)" nil t)
          (push (match-string 1) names))))
    names))

(defun minh-commands-config-symbols (config-dir)
  "Names of every symbol read from the non-autoload config files, comments and strings excluded."
  (let (names)
    (cl-labels ((walk (form)
                  (cond ((consp form) (walk (car form)) (walk (cdr form)))
                        ((and (symbolp form) form) (push (symbol-name form) names))
                        ((vectorp form) (mapc #'walk form)))))
      (dolist (f (cl-remove-if #'minh-commands-autoload-file-p
                               (minh-commands-files config-dir "\\.el\\'")))
        (with-temp-buffer
          (insert-file-contents f)
          (goto-char (point-min))
          (condition-case nil
              (while t (walk (read (current-buffer))))
            (end-of-file nil)))))
    names))

(defun minh-commands-quoted (config-dir)
  "Names the non-autoload config files quote with ' or #'."
  (let (names)
    (dolist (f (cl-remove-if #'minh-commands-autoload-file-p
                             (minh-commands-files config-dir "\\.el\\'")))
      (with-temp-buffer
        (insert-file-contents f)
        (while (re-search-forward "#?'\\([^][:space:]()\"']+\\)" nil t)
          (push (match-string 1) names))))
    names))

(defun minh-commands-bound (config-dir)
  "Sorted, unique command names from the autoload files that the config uses.
A name counts if quoted, or if mentioned and public (no `--')."
  (let* ((quoted (minh-commands-quoted config-dir))
         (mentioned (minh-commands-config-symbols config-dir))
         (used (lambda (n)
                 (or (member n quoted)
                     (and (member n mentioned) (not (string-match-p "--" n)))))))
    (sort (delete-dups (cl-remove-if-not used (minh-commands-defuns config-dir))) #'string<)))

(defun minh-commands-print-bound (config-dir)
  "Print the bound commands of CONFIG-DIR as one Lisp list of symbols."
  (prin1 (mapcar #'intern (minh-commands-bound config-dir))))

;;; minh-commands.el ends here
