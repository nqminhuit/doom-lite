;;; lisp/cli/loaddefs.el -*- lexical-binding: t; -*-
;;; Commentary:
;;
;; Doom's spin on loaddefs.el, which isn't extensible enough for us to build on
;; top of. This library, on top of regular ;;;###autoload cookies, adds support
;; for:
;;
;;   - Autoloading `defcli!'s (converting them in to `defcli-autoload!' calls)
;;   - Reading ;;;###autodef cookies (autoloaded functions/macros that are
;;     always defined, even if their containing module is disabled — they're
;;     replaced with a no-op).
;;   - Cleaning up extra, unneeded work done in autoloads files.
;;   - Expanding paths in package autoloads to reduce load-path lookups.
;;
;;; Code:

(defvar doom-loaddefs-excluded-vars
  '(load-path
    auto-mode-alist
    interpreter-mode-alist
    magic-mode-alist
    magic-fallback-mode-alist)
  "A list of variables to remove `add-to-list' calls for in autoloads.

These are removed because Doom's profiles batch these calls in their init
file.")

(defvar doom-loaddefs--path-cache nil)


;;
;;; * Helpers

(defun doom-loaddefs--locate-file (path)
  (or (cdr (assoc path doom-loaddefs--path-cache))
      (when-let* ((libpath (locate-library path))
                  (libpath (file-name-sans-extension libpath))
                  (libpath (abbreviate-file-name libpath)))
        (push (cons path libpath) doom-loaddefs--path-cache)
        libpath)
      (and (stringp path) (abbreviate-file-name path))
      path))

(defun doom-loaddefs--clean (file form &optional expand-autoloads?)
  (let ((f (car-safe form)))
    (cond ((memq f '(provide custom-autoload register-definition-prefixes))
           nil)

          ((and (eq f 'add-to-list)
                (memq (doom-unquote (cadr form))
                      doom-loaddefs-excluded-vars))
           nil)

          ((eq f 'defcli!)
           (setcar form 'defcli-autoload!)
           (setcdr form (list (cadr form) (doom-loaddefs--locate-file file)))
           form)

          ((and (eq f 'autoload)
                expand-autoloads?
                (not (file-name-absolute-p (nth 2 form))))
           (setf (nth 2 form) (doom-loaddefs--locate-file (nth 2 form)))
           form)

          (form))))

(defun doom-loaddefs--scan-autodefs (file buffer module &optional module-enabled-p)
  (require 'loaddefs-gen)
  (with-temp-buffer
    (insert-file-contents file)
    (while (re-search-forward "^;;;###autodef *\\([^\n]+\\)?\n" nil t)
      (let* ((standard-output buffer)
             (form    (read (current-buffer)))
             (altform (match-string 1))
             (definer (car-safe form))
             (symbol  (doom-unquote (cadr form))))
        (cond ((and (not module-enabled-p) altform)
               (print (read altform)))
              ((memq definer '(defun defmacro cl-defun cl-defmacro))
               (print
                (if module-enabled-p
                    (loaddefs-generate--make-autoload
                     form (abbreviate-file-name file))
                  (seq-let (_ _ arglist &rest body) form
                    (if altform
                        (read altform)
                      (append
                       (list (pcase definer
                               (`defun 'defmacro)
                               (`cl-defun `cl-defmacro)
                               (_ definer))
                             symbol arglist
                             (format "THIS FUNCTION DOES NOTHING BECAUSE %s IS DISABLED\n\n%s"
                                     module (if (stringp (car body))
                                                (pop body)
                                              "No documentation.")))
                       (cl-loop for arg in arglist
                                if (symbolp arg)
                                if (not (keywordp arg))
                                if (not (memq arg cl--lambda-list-keywords))
                                collect arg into syms
                                else if (listp arg)
                                collect (car arg) into syms
                                finally return (if syms `((ignore ,@syms)))))))))
               (print `(put ',symbol 'doom-module ',module)))
              ((eq definer 'defalias)
               (seq-let (_ _ target docstring) form
                 (unless module-enabled-p
                   (setq target #'ignore
                         docstring
                         (format "THIS FUNCTION DOES NOTHING BECAUSE %s IS DISABLED\n\n%s"
                                 module docstring)))
                 (print `(put ',symbol 'doom-module ',module))
                 (print `(defalias ',symbol #',(doom-unquote target) ,docstring))))
              (module-enabled-p (print form)))))))

(defun doom-loaddefs--scan-file (file)
  (require 'loaddefs-gen)
  (dlet (;; Don't crash on syntax errors in the scanned file.
         debug-on-error
         ;; Prefix registrations are stripped by `doom-loaddefs--clean' anyway.
         autoload-compute-prefixes
         (print-length nil)
         (print-level nil))
    (let* ((load-name (abbreviate-file-name (file-name-sans-extension file)))
           (module? (and (doom-config-locate 'modules file) t))
           (module (and module? (doom-module-from-path file)))
           (enabled? (and module? (doom-module-active-p (car module) (cdr module))))
           (skip? (or (and module?
                           (not enabled?))
                      (not (doom-file-cookie-p file "if" t))))
           (target-buffer (current-buffer)))
      (save-excursion
        (unless skip?
          ;; Pin the load name to the abbreviated absolute path (instead of one
          ;; relative to the outfile) so autoloads resolve without load-path.
          (cl-letf (((symbol-function 'loaddefs-generate--file-load-name)
                     (lambda (&rest _) load-name)))
            (dolist (def (reverse (loaddefs-generate--parse-file file file)))
              (dolist (form (nthcdr 2 def))
                (with-current-buffer target-buffer
                  (if (stringp form)
                      (insert form)
                    (prin1 form target-buffer))
                  (insert "\n"))))))
        (when module?
          (doom-loaddefs--scan-autodefs file target-buffer module (not skip?)))))))

(defun doom-loaddefs--read (files thunk &optional literal? relative-to)
  (let (seen forms)
    (dolist (file (thread-last files
                               (flatten-list)
                               (remq nil)
                               (mapcar #'file-truename)
                               (delete-dups)))
      (when (and (not (member file seen))
                 (file-readable-p file))
        (push file seen)
        (doom-log "loaddefs:read: %s (%s)"
                  (abbreviate-file-name file)
                  (if (symbolp thunk) thunk "<lambda>"))
        (with-temp-buffer
          (let (subautoloads)
            (funcall thunk file)
            ;; Make autoload paths relative so the file survives moving the install.
            (when relative-to
              (save-excursion
                (while (re-search-forward "(autoload [^ ]+ \\\"\\([^\"]+\\)\\\"" nil 'move)
                  (unless (ppss-string-terminator (save-match-data (syntax-ppss)))
                    (let ((path (match-string 1)))
                      (replace-match
                       (save-match-data
                         (file-relative-name (file-truename path)
                                             (file-truename relative-to)))
                       t t nil 1))))))
            (save-excursion
              ;; Fixup the special #$ reader form and throw away comments.
              (while (re-search-forward "#\\$\\|^;\\(.*\n\\)" nil 'move)
                (unless (ppss-string-terminator (save-match-data (syntax-ppss)))
                  (replace-match
                   (if (match-end 1) ""
                     (prin1-to-string (abbreviate-file-name file)))
                   t t))))
            (let ((load-file-name file)
                  (load-true-file-name load-file-name)
                  (load-path
                   (append (list doom-user-dir)
                           doom-module-load-path
                           load-path)))
              (condition-case _
                  (while t
                    (push (doom-loaddefs--clean
                           file (read (current-buffer)) (and (not literal?)
                                                             (not relative-to)))
                          subautoloads))
                (end-of-file)))
            (when (delq nil subautoloads)
              (push `(let* ((load-file-name ,(abbreviate-file-name file))
                            (load-true-file-name load-file-name))
                       ,@(nreverse subautoloads))
                    forms))))))
    `((let ((load-in-progress t)) ,@(nreverse (delq nil forms))))))


;;
;;; * Public functions

(defun doom-loaddefs-scan (&rest files)
  (doom-loaddefs--read
   files #'doom-loaddefs--scan-file))

(defun doom-loaddefs-scan-literal (&rest files)
  (doom-loaddefs--read
   files #'insert-file-contents t))

(provide 'doom-cli '(loaddefs))
;;; loaddefs.el end here
