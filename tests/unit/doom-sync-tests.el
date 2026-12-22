;;; doom-sync-tests.el --- `doom sync' rebuild prompt, -b/-B and exit codes -*- lexical-binding: t; -*-

;; Stubs the heavy steps (package ensure, profile generation, gc) and the process
;; table; what is asserted is the order and conditions of those calls.

(require 'ert)
(require 'cl-lib)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(defconst dsync-root th-root)

(defvar doom-emacs-dir dsync-root)
(defvar doom-core-dir (expand-file-name "lisp/" dsync-root))
(defvar doom-user-dir (file-name-as-directory (make-temp-file "dsync-user" t)))
(defvar doom-data-dir (file-name-as-directory (make-temp-file "dsync-data" t)))
(defvar doom-local-dir (file-name-as-directory (make-temp-file "dsync-local" t)))
(defvar doom-state-dir (file-name-as-directory (make-temp-file "dsync-state" t)))
(defvar doom-module-load-path nil)

(add-hook 'kill-emacs-hook
          (lambda ()
            (dolist (dir (list doom-user-dir doom-data-dir doom-local-dir doom-state-dir))
              (delete-directory dir t))))

(load (expand-file-name "lisp/doom.el" dsync-root) nil t)
(th-load-core)
(load (expand-file-name "lisp/doom-cli.el" dsync-root) nil t)
(load (expand-file-name "lisp/doom-modules.el" dsync-root) nil t)
(load (expand-file-name "lisp/doom-packages.el" dsync-root) nil t)
(load (expand-file-name "lisp/doom-profiles.el" dsync-root) nil t)
(setq doom-profile (make-doom-profile :name "default" :active-p t))
(cl-letf (((symbol-function 'run!) #'ignore))
  (load (expand-file-name "bin/doom-sync" dsync-root) nil t))

(defvar dsync--calls nil "The steps the stubs saw, newest first.")
(defvar dsync--failed nil "What the stubbed `doom-packages-ensure' reports as failed.")
(defvar dsync--answer t "What the stubbed rebuild prompt answers.")
(defvar dsync--prompts 0 "How many times the rebuild prompt was shown.")

(defun dsync--sync-file ()
  (doom-profile-data-dir t "sync"))

(defun dsync--write-sync (version hash)
  "Record VERSION and HASH as the last sync, as `doom sync' does."
  (make-directory (file-name-directory (dsync--sync-file)) t)
  (with-temp-file (dsync--sync-file)
    (prin1 (cons version hash) (current-buffer))))

(defun dsync--read-sync ()
  (with-temp-buffer
    (insert-file-contents (dsync--sync-file))
    (read (current-buffer))))

(defun dsync--current-record ()
  (cons emacs-version (doom-sync--system-hash)))

(defun dsync--run (overrides &optional suppress-prompts?)
  "Run `sync' with the flag bindings OVERRIDES, returning t or the list `exit!' threw."
  (let* ((ctx (make-doom-cli-context :step 1))
         (base `((reload? . nil) (rebuild? . nil) (nobuild? . nil) (env . nil) (context . ,ctx)))
         (bindings (append overrides
                           (cl-remove-if (lambda (b) (assq (car b) overrides)) base))))
    (when suppress-prompts? (doom-cli-context-put ctx :suppress-prompts? t))
    (setq dsync--calls nil dsync--prompts 0)
    (unwind-protect
        (cl-letf (((symbol-function 'list-system-processes) (lambda () nil))
                  ((symbol-function 'doom-packages-ensure)
                   (lambda (rebuild?)
                     (push (list 'ensure rebuild?) dsync--calls)
                     dsync--failed))
                  ((symbol-function 'doom-profile-generate)
                   (lambda (&rest _) (push 'profile dsync--calls) t))
                  ((symbol-function 'call!)
                   (lambda (&rest command) (push (cons 'call command) dsync--calls)))
                  ((symbol-function 'y-or-n-p)
                   (lambda (_prompt) (cl-incf dsync--prompts) dsync--answer)))
          (let ((doom-cli--context ctx))
            (catch 'exit
              (doom-cli-execute (doom-cli-get '(sync)) bindings)
              t)))
      (kill-buffer (doom-cli-context-stdin ctx))
      (kill-buffer (doom-cli-context-stdout ctx))
      (kill-buffer (doom-cli-context-stderr ctx)))))

(defmacro dsync--with-fresh-state (&rest body)
  "Run BODY with no sync record, no envvar file, no failed packages and the prompt answering yes."
  (declare (indent 0))
  `(let ((dsync--failed nil) (dsync--answer t))
     (when (file-exists-p (dsync--sync-file)) (delete-file (dsync--sync-file)))
     (when (file-exists-p (doom-env-file)) (delete-file (doom-env-file)))
     ,@body))

(ert-deftest dsync-fresh-install-builds-without-asking ()
  (dsync--with-fresh-state
    (should (eq (dsync--run nil) t))
    (should (= dsync--prompts 0))
    (should (equal (reverse dsync--calls) '((ensure nil) (call (gc)) profile)))
    (should (equal (dsync--read-sync) (dsync--current-record)))))

(ert-deftest dsync-declined-rebuild-exits-1-and-changes-nothing ()
  (dsync--with-fresh-state
    (dsync--write-sync "30.2" (doom-sync--system-hash))
    (setq dsync--answer nil)
    (should (equal (dsync--run nil) '(1)))
    (should (= dsync--prompts 1))
    (should-not dsync--calls)
    (should (equal (dsync--read-sync) (cons "30.2" (doom-sync--system-hash))))))

(ert-deftest dsync-accepted-rebuild-rebuilds-and-records-the-new-version ()
  (dsync--with-fresh-state
    (dsync--write-sync "30.2" (doom-sync--system-hash))
    (should (eq (dsync--run nil) t))
    (should (= dsync--prompts 1))
    (should (equal (reverse dsync--calls) '((ensure t) (call (gc)) profile)))
    (should (equal (dsync--read-sync) (dsync--current-record)))))

(ert-deftest dsync-nobuild-skips-the-prompt-and-keeps-the-old-record ()
  (dsync--with-fresh-state
    (dsync--write-sync "30.2" (doom-sync--system-hash))
    (should (eq (dsync--run '((nobuild? . t))) t))
    (should (= dsync--prompts 0))
    (should (equal (reverse dsync--calls) '((ensure nil) (call (gc)) profile)))
    (should (equal (dsync--read-sync) (cons "30.2" (doom-sync--system-hash))))))

(ert-deftest dsync-rebuild-flag-rebuilds-without-asking-when-nothing-changed ()
  (dsync--with-fresh-state
    (dsync--write-sync emacs-version (doom-sync--system-hash))
    (should (eq (dsync--run '((rebuild? . t))) t))
    (should (= dsync--prompts 0))
    (should (equal (reverse dsync--calls) '((ensure t) (call (gc)) profile)))))

(ert-deftest dsync-suppressed-prompts-rebuild-without-asking ()
  (dsync--with-fresh-state
    (dsync--write-sync "30.2" (doom-sync--system-hash))
    (should (eq (dsync--run nil t) t))
    (should (= dsync--prompts 0))
    (should (equal (reverse dsync--calls) '((ensure t) (call (gc)) profile)))))

(ert-deftest dsync-changed-system-asks-to-rebuild ()
  (dsync--with-fresh-state
    (dsync--write-sync emacs-version "another-machine")
    (setq dsync--answer nil)
    (should (equal (dsync--run nil) '(1)))
    (should (= dsync--prompts 1))
    (should-not dsync--calls)))

(ert-deftest dsync-unchanged-sync-does-not-ask-or-rebuild ()
  (dsync--with-fresh-state
    (dsync--write-sync emacs-version (doom-sync--system-hash))
    (should (eq (dsync--run nil) t))
    (should (= dsync--prompts 0))
    (should (equal (reverse dsync--calls) '((ensure nil) (call (gc)) profile)))))

(ert-deftest dsync-failed-package-builds-exit-1-after-the-profile ()
  (dsync--with-fresh-state
    (dsync--write-sync emacs-version (doom-sync--system-hash))
    (setq dsync--failed '(some-package))
    (should (equal (dsync--run nil) '(1)))
    (should (member 'profile dsync--calls))))

;;; Envvar file: when `sync' regenerates it, keeps it or deletes it

(defun dsync--env-call-p (call)
  (and (consp call) (eq (car call) 'call) (eq (car (cadr call)) 'env)))

(defun dsync--file-string (file)
  (with-temp-buffer
    (insert-file-contents file)
    (buffer-string)))

(defun dsync--write-env ()
  (make-directory (file-name-directory (doom-env-file)) t)
  (with-temp-file (doom-env-file)
    (insert "(setq dsync-env t)\n")))

(ert-deftest dsync-env-file-kept-when-run-by-emacs ()
  ;; `doom/reload' compiles in comint mode, which reports itself as comint.
  (dolist (inside '("31.1,comint" "31.1,compile"))
    (dsync--with-fresh-state
      (dsync--write-env)
      (let ((before (dsync--file-string (doom-env-file))))
        (with-environment-variables (("INSIDE_EMACS" inside))
          (should (eq (dsync--run nil) t)))
        (should-not (cl-find-if #'dsync--env-call-p dsync--calls))
        (should (equal (dsync--file-string (doom-env-file)) before))))))

(ert-deftest dsync-env-file-regenerated-when-not-inside-emacs ()
  (dsync--with-fresh-state
    (dsync--write-env)
    (with-environment-variables (("INSIDE_EMACS" nil))
      (should (eq (dsync--run nil) t)))
    (should (member (list 'call (list 'env "--reload" (doom-env-file))) dsync--calls))))

(ert-deftest dsync-env-file-regenerated-in-a-terminal-inside-emacs ()
  (dsync--with-fresh-state
    (dsync--write-env)
    (with-environment-variables (("INSIDE_EMACS" "ghostel"))
      (should (eq (dsync--run nil) t)))
    (should (member (list 'call (list 'env "--reload" (doom-env-file))) dsync--calls))))

(ert-deftest dsync-env-file-regenerated-by-env-flag-inside-emacs ()
  (dsync--with-fresh-state
    (dsync--write-env)
    (with-environment-variables (("INSIDE_EMACS" "31.1,comint"))
      (should (eq (dsync--run '((env . :yes))) t)))
    (should (member (list 'call (list 'env "--reload" (doom-env-file))) dsync--calls))))

(ert-deftest dsync-env-file-created-with-env-flag-when-missing ()
  (dsync--with-fresh-state
    (with-environment-variables (("INSIDE_EMACS" nil))
      (should (eq (dsync--run '((env . :yes))) t)))
    (should (member (list 'call (list 'env "--reload" (doom-env-file))) dsync--calls))
    (should (file-directory-p (file-name-directory (doom-env-file))))))

(ert-deftest dsync-env-file-not-created-when-missing-and-no-flag ()
  (dsync--with-fresh-state
    (with-environment-variables (("INSIDE_EMACS" nil))
      (should (eq (dsync--run nil) t)))
    (should-not (cl-find-if #'dsync--env-call-p dsync--calls))))

(ert-deftest dsync-env-file-deleted-by-no-flag ()
  (dsync--with-fresh-state
    (dsync--write-env)
    (should (eq (dsync--run '((env . :no))) t))
    (should-not (file-exists-p (doom-env-file)))
    (should-not (cl-find-if #'dsync--env-call-p dsync--calls))))

(ert-deftest dsync-reload-skips-ensure-and-gc-and-keeps-sync-record ()
  (dsync--with-fresh-state
    (dsync--write-sync "30.2" (doom-sync--system-hash))
    (should (eq (dsync--run '((reload? . t))) t))
    (should (equal (reverse dsync--calls) '(profile)))
    (should (equal (dsync--read-sync) (cons "30.2" (doom-sync--system-hash))))))

;;; doom-sync-tests.el ends here
