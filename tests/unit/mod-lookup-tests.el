;;; mod-lookup-tests.el --- tools/lookup handler dispatch and backends -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'xref)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(defconst mlt--root th-root)

(defun mlt--path (rel) (expand-file-name rel mlt--root))

(th-load-core)
(unless (boundp 'doom-profile-state-dir)
  (defvar doom-profile-state-dir (make-temp-file "mlt-state" t)))
(dolist (f '("text" "strings" "files" "buffers" "projects"))
  (load (mlt--path (format "lisp/lib/%s.el" f)) nil t))
(load (mlt--path "lisp/doom-projects.el") nil t)

;; The module's config.el only defines the handler variables and a few remaps; the
;; use-package! block needs a package that is not installed, so it is skipped.
(defmacro use-package! (&rest _) (declare (debug t)) nil)
(load (mlt--path "modules/tools/lookup/autoload/lookup.el") nil t)
;; Loaded first: its defvars make the handler lists dynamic for the tests' `let' bindings.
(load (mlt--path "modules/tools/lookup/config.el") nil t)

(defconst mlt--id "ident")
(defconst mlt--text "alpha beta gamma\n")
(defvar mlt--calls nil "Identifiers received by the fake handlers, newest first.")

;;; Fake handlers

(defun mlt--h-nil (id) (push (cons 'nil-h id) mlt--calls) nil)
(defun mlt--h-ok (id) (push (cons 'ok-h id) mlt--calls) t)
(defun mlt--h-error (id) (push (cons 'error-h id) mlt--calls) (error "boom"))
(defun mlt--h-deferred (id) (push (cons 'deferred-h id) mlt--calls) 'deferred)
(defun mlt--h-never (id) (push (cons 'never-h id) mlt--calls) t)
(defun mlt--h-move (id)
  "Moves point without returning non-nil."
  (push (cons 'move-h id) mlt--calls)
  (goto-char (point-max))
  nil)
(defun mlt--h-other-buffer (id)
  "Switches to another buffer at the same position, returning nil."
  (push (cons 'other-h id) mlt--calls)
  (switch-to-buffer (get-buffer-create " *mlt-other*"))
  nil)
(defun mlt--h-split-fail (id)
  "Splits the window, then fails."
  (push (cons 'split-h id) mlt--calls)
  (split-window)
  (error "boom"))
(defun mlt--h-command ()
  (interactive)
  (push (cons 'command-h 'interactive) mlt--calls)
  t)

(defmacro mlt--keeping-windows (&rest body)
  "Run BODY, then restore the window configuration."
  (declare (indent 0))
  `(let ((wc (current-window-configuration)))
     (unwind-protect (progn ,@body) (set-window-configuration wc))))

(defmacro mlt--with-buffer (&rest body)
  "Run BODY in a fresh selected buffer holding `mlt--text', restoring windows and calls."
  (declare (indent 0))
  `(mlt--keeping-windows
     (let ((mlt--calls nil)
           (buf (generate-new-buffer " *mlt*")))
       (unwind-protect
           (progn (switch-to-buffer buf)
                  (insert mlt--text)
                  (goto-char (point-min))
                  ,@body)
         (kill-buffer buf)
         (when-let* ((o (get-buffer " *mlt-other*"))) (kill-buffer o))))))

(defmacro mlt--quiet (&rest body)
  "Run BODY with `message' silenced."
  (declare (indent 0))
  `(cl-letf (((symbol-function 'message) #'ignore)) ,@body))

(defun mlt--called (&optional calls)
  "Names of the handlers called, oldest first."
  (nreverse (mapcar #'car (or calls mlt--calls))))

;;; +lookup--run-handlers

(ert-deftest mod-lookup/run-handlers-success-returns-marker ()
  (mlt--with-buffer
    (let ((r (+lookup--run-handlers #'mlt--h-ok mlt--id (point-marker))))
      (should (markerp r))
      (should (= (marker-position r) 1)))))

(ert-deftest mod-lookup/run-handlers-nil-without-movement-is-failure ()
  (mlt--with-buffer
    (should-not (+lookup--run-handlers #'mlt--h-nil mlt--id (point-marker)))))

(ert-deftest mod-lookup/run-handlers-moving-point-counts-as-success ()
  (mlt--with-buffer
    (let ((origin (point-marker)))
      (let ((r (+lookup--run-handlers #'mlt--h-move mlt--id origin)))
        (should (markerp r))
        (should (= (marker-position r) (point-max)))))))

(ert-deftest mod-lookup/run-handlers-without-origin-succeeds ()
  (mlt--with-buffer
    (should (markerp (+lookup--run-handlers #'mlt--h-nil mlt--id nil)))))

(ert-deftest mod-lookup/run-handlers-error-is-failure-and-restores-windows ()
  (mlt--with-buffer
    (let ((n (length (window-list))))
      (should-not (+lookup--run-handlers #'mlt--h-split-fail mlt--id (point-marker)))
      (should (= n (length (window-list)))))))

(ert-deftest mod-lookup/run-handlers-deferred-is-success ()
  (mlt--with-buffer
    (should (eq t (+lookup--run-handlers #'mlt--h-deferred mlt--id (point-marker))))))

(ert-deftest mod-lookup/run-handlers-async-property-is-success ()
  (mlt--with-buffer
    (unwind-protect
        (progn (put 'mlt--h-nil '+lookup-async t)
               (should (eq t (+lookup--run-handlers #'mlt--h-nil mlt--id (point-marker)))))
      (put 'mlt--h-nil '+lookup-async nil))))

(ert-deftest mod-lookup/run-handlers-calls-commands-interactively ()
  (mlt--with-buffer
    (should (+lookup--run-handlers #'mlt--h-command mlt--id (point-marker)))
    (should (equal (mlt--called) '(command-h)))))

(ert-deftest mod-lookup/run-handlers-buffer-change-counts-as-success ()
  (mlt--with-buffer
    (should (+lookup--run-handlers #'mlt--h-other-buffer mlt--id (point-marker)))))

;;; +lookup--jump-to

(ert-deftest mod-lookup/jump-to-stops-at-first-success ()
  (mlt--with-buffer
    (let ((+lookup-definition-functions '(mlt--h-nil mlt--h-ok mlt--h-never)))
      (should (+lookup--jump-to :definition mlt--id))
      (should (equal (mlt--called) '(nil-h ok-h)))
      (should (equal (cdar mlt--calls) mlt--id)))))

(ert-deftest mod-lookup/jump-to-falls-through-errors ()
  (mlt--with-buffer
    (let ((+lookup-definition-functions '(mlt--h-error mlt--h-ok)))
      (should (+lookup--jump-to :definition mlt--id))
      (should (equal (mlt--called) '(error-h ok-h))))))

(ert-deftest mod-lookup/jump-to-reports-when-nothing-found ()
  (mlt--with-buffer
    (let ((+lookup-references-functions '(mlt--h-nil mlt--h-error)))
      (let (msgs)
        (cl-letf (((symbol-function 'message)
                   (lambda (fmt &rest args) (push (apply #'format fmt args) msgs))))
          (should-not (+lookup--jump-to :references mlt--id)))
        (should (cl-some (lambda (m) (string-match-p "No lookup handler could find \"ident\"" m))
                         msgs)))
      (should (equal (mlt--called) '(nil-h error-h))))))

(ert-deftest mod-lookup/jump-to-no-handlers-is-failure ()
  (mlt--with-buffer
    (let ((+lookup-implementations-functions nil))
      (mlt--quiet (should-not (+lookup--jump-to :implementations mlt--id))))))

(ert-deftest mod-lookup/jump-to-deferred-stops-chain ()
  (mlt--with-buffer
    (let ((+lookup-definition-functions '(mlt--h-nil mlt--h-deferred mlt--h-never)))
      (should (eq t (+lookup--jump-to :definition mlt--id)))
      (should (equal (mlt--called) '(nil-h deferred-h))))))

(ert-deftest mod-lookup/jump-to-moves-to-handler-position ()
  (mlt--with-buffer
    (let ((+lookup-definition-functions '(mlt--h-move)))
      (should (markerp (+lookup--jump-to :definition mlt--id)))
      (should (= (point) (point-max))))))

(ert-deftest mod-lookup/jump-to-uses-display-fn ()
  (mlt--with-buffer
    (let ((+lookup-documentation-functions '(mlt--h-move))
          shown)
      (+lookup--jump-to :documentation mlt--id (lambda (b) (setq shown b) (set-buffer b)))
      (should (eq shown (current-buffer))))))

(ert-deftest mod-lookup/jump-to-sets-evil-jump-at-origin ()
  (mlt--with-buffer
    (let ((+lookup-definition-functions '(mlt--h-move))
          jumps)
      (cl-letf (((symbol-function 'evil-set-jump) (lambda (&optional pos) (push pos jumps))))
        (+lookup--jump-to :definition mlt--id))
      (should (equal jumps '(1))))))

(ert-deftest mod-lookup/jump-to-no-evil-jump-on-failure ()
  (mlt--with-buffer
    (let ((+lookup-definition-functions '(mlt--h-nil))
          jumps)
      (cl-letf (((symbol-function 'evil-set-jump) (lambda (&optional pos) (push pos jumps))))
        (mlt--quiet (+lookup--jump-to :definition mlt--id)))
      (should-not jumps))))

(ert-deftest mod-lookup/jump-to-with-arg-runs-selected-handler-only ()
  (mlt--with-buffer
    (let ((+lookup-definition-functions '(mlt--h-nil mlt--h-ok))
          offered)
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_p coll &rest _) (setq offered coll) "mlt--h-ok")))
        (should (+lookup--jump-to :definition mlt--id nil t)))
      (should (equal offered '(mlt--h-nil mlt--h-ok)))
      (should (equal (mlt--called) '(ok-h))))))

(ert-deftest mod-lookup/jump-to-with-arg-needs-a-selection ()
  (mlt--with-buffer
    (let ((+lookup-definition-functions '(mlt--h-ok)))
      (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "")))
        (should-error (+lookup--jump-to :definition mlt--id nil t) :type 'user-error))
      (should-not mlt--calls))))

;;; Commands

(ert-deftest mod-lookup/commands-need-an-identifier ()
  (dolist (cmd '(+lookup/definition +lookup/implementations +lookup/type-definition +lookup/references))
    (should-error (funcall cmd nil) :type 'user-error)))

(ert-deftest mod-lookup/commands-succeed-via-their-handler-list ()
  (mlt--with-buffer
    (let ((+lookup-definition-functions '(mlt--h-ok))
          (+lookup-implementations-functions '(mlt--h-ok))
          (+lookup-type-definition-functions '(mlt--h-ok))
          (+lookup-references-functions '(mlt--h-ok)))
      (dolist (cmd '(+lookup/definition +lookup/implementations
                     +lookup/type-definition +lookup/references))
        (should (funcall cmd mlt--id)))
      (should (= 4 (length mlt--calls))))))

(ert-deftest mod-lookup/commands-signal-when-no-handler-finds-it ()
  (mlt--with-buffer
    (let ((+lookup-definition-functions '(mlt--h-nil))
          (+lookup-implementations-functions nil)
          (+lookup-type-definition-functions nil)
          (+lookup-references-functions nil))
      (mlt--quiet
        (dolist (cmd '(+lookup/definition +lookup/implementations
                       +lookup/type-definition +lookup/references))
          (let ((err (should-error (funcall cmd (propertize mlt--id 'face 'bold))
                                   :type 'user-error)))
            (should (string-match-p "\"ident\"" (cadr err)))))))))

(ert-deftest mod-lookup/documentation-uses-pop-to-buffer ()
  (mlt--with-buffer
    (let ((+lookup-documentation-functions '(mlt--h-move))
          popped)
      (cl-letf (((symbol-function 'pop-to-buffer)
                 (lambda (b &rest _) (setq popped b) (set-buffer b))))
        (should (+lookup/documentation mlt--id)))
      (should (eq popped (current-buffer))))))

(ert-deftest mod-lookup/documentation-signals-when-not-found ()
  (mlt--with-buffer
    (let ((+lookup-documentation-functions '(mlt--h-nil)))
      (mlt--quiet
        (should-error (+lookup/documentation mlt--id) :type 'user-error)))))

(ert-deftest mod-lookup/documentation-without-identifier-is-a-user-error ()
  (mlt--with-buffer
    (let ((+lookup-documentation-functions nil))
      (mlt--quiet
        (should-error (+lookup/documentation nil) :type 'user-error)))))

(ert-deftest mod-lookup/file-refuses-the-current-file ()
  (let ((file (make-temp-file "mlt-file")))
    (unwind-protect
        (mlt--with-buffer
          (setq buffer-file-name file)
          (let ((+lookup-file-functions '(mlt--h-ok)))
            (should-error (+lookup/file file) :type 'user-error)
            (should-not mlt--calls)))
      (delete-file file))))

(ert-deftest mod-lookup/file-refuses-the-current-file-despite-atime-changes ()
  ;; Each stat returns a new atime, as when another process reads the file between stats.
  (let ((file (make-temp-file "mlt-file"))
        (orig (symbol-function 'file-attributes))
        (tick 0))
    (unwind-protect
        (cl-letf (((symbol-function 'file-attributes)
                   (lambda (&rest args)
                     (let ((attrs (apply orig args)))
                       (when attrs (setf (nth 4 attrs) (list 0 (cl-incf tick) 0 0)))
                       attrs))))
          (mlt--with-buffer
            (setq buffer-file-name file)
            (let ((+lookup-file-functions '(mlt--h-ok)))
              (should-error (+lookup/file file) :type 'user-error)
              (should-not mlt--calls))))
      (delete-file file))))

(ert-deftest mod-lookup/file-dispatches-with-nil-path ()
  (mlt--with-buffer
    (let ((+lookup-file-functions '(mlt--h-nil mlt--h-ok)))
      (should (+lookup/file))
      (should (equal (mlt--called) '(nil-h ok-h)))
      (should (null (cdar mlt--calls))))))

(ert-deftest mod-lookup/file-signals-when-no-handler-finds-it ()
  (mlt--with-buffer
    (let ((+lookup-file-functions '(mlt--h-nil)))
      (mlt--quiet
        (should-error (+lookup/file "/nowhere") :type 'user-error)))))

;;; set-lookup-handlers!

(define-derived-mode mlt-major-mode fundamental-mode "Mlt")
(define-derived-mode mlt-extra-mode fundamental-mode "MltX")
(define-minor-mode mlt-minor-mode "Test minor mode.")

(defmacro mlt--with-registered (mode plist &rest body)
  "Register PLIST for MODE, run BODY, then unregister."
  (declare (indent 2))
  `(unwind-protect
       (progn (apply #'set-lookup-handlers! ,mode ,plist) ,@body)
     (set-lookup-handlers! ,mode nil)))

(defun mlt--local-handlers (var)
  "Buffer-local members of VAR in the current buffer, ignoring the global part."
  (and (local-variable-p var) (remq t (symbol-value var))))

(ert-deftest mod-lookup/register-adds-handlers-only-in-the-mode-buffer ()
  (mlt--with-registered 'mlt-major-mode
      '(:definition mlt--h-ok :references mlt--h-nil :documentation mlt--h-move
        :implementations mlt--h-error :type-definition mlt--h-never)
    (with-temp-buffer
      (mlt-major-mode)
      (should (equal (mlt--local-handlers '+lookup-definition-functions) '(mlt--h-ok)))
      (should (equal (mlt--local-handlers '+lookup-references-functions) '(mlt--h-nil)))
      (should (equal (mlt--local-handlers '+lookup-documentation-functions) '(mlt--h-move)))
      (should (equal (mlt--local-handlers '+lookup-implementations-functions) '(mlt--h-error)))
      (should (equal (mlt--local-handlers '+lookup-type-definition-functions) '(mlt--h-never))))
    (with-temp-buffer
      (should-not (mlt--local-handlers '+lookup-definition-functions)))
    (should-not (memq 'mlt--h-ok (default-value '+lookup-definition-functions)))))

(ert-deftest mod-lookup/register-keeps-the-default-handlers ()
  (mlt--with-registered 'mlt-major-mode '(:definition mlt--h-ok)
    (with-temp-buffer
      (mlt-major-mode)
      (let (order)
        (run-hook-wrapped '+lookup-definition-functions
                          (lambda (fn) (push fn order) nil))
        (should (equal (nreverse order)
                       (cons 'mlt--h-ok (default-value '+lookup-definition-functions))))))))

(ert-deftest mod-lookup/register-file-handler ()
  (mlt--with-registered 'mlt-major-mode '(:file mlt--h-ok)
    (with-temp-buffer
      (mlt-major-mode)
      (should (memq 'mlt--h-ok (mlt--local-handlers '+lookup-file-functions))))))

(ert-deftest mod-lookup/register-xref-backend ()
  (mlt--with-registered 'mlt-major-mode '(:xref-backend mlt--h-ok)
    (with-temp-buffer
      (mlt-major-mode)
      (should (memq 'mlt--h-ok (mlt--local-handlers 'xref-backend-functions))))))

(ert-deftest mod-lookup/register-replaces-previous-handlers ()
  (mlt--with-registered 'mlt-major-mode '(:definition mlt--h-ok)
    (set-lookup-handlers! 'mlt-major-mode :definition #'mlt--h-nil)
    (with-temp-buffer
      (mlt-major-mode)
      (should (equal (mlt--local-handlers '+lookup-definition-functions) '(mlt--h-nil))))))

(ert-deftest mod-lookup/register-nil-unsets ()
  (set-lookup-handlers! 'mlt-major-mode :definition #'mlt--h-ok)
  (set-lookup-handlers! 'mlt-major-mode nil)
  (should-not (intern-soft "+lookup--init-mlt-major-mode-handlers-h"))
  (should-not (cl-some (lambda (f) (string-match-p "mlt-major-mode-handlers" (format "%s" f)))
                        mlt-major-mode-hook))
  (with-temp-buffer
    (mlt-major-mode)
    (should-not (mlt--local-handlers '+lookup-definition-functions))))

(ert-deftest mod-lookup/register-accepts-a-list-of-modes ()
  (mlt--with-registered '(mlt-major-mode mlt-extra-mode) '(:definition mlt--h-ok)
    (dolist (mode '(mlt-major-mode mlt-extra-mode))
      (with-temp-buffer
        (funcall mode)
        (should (equal (mlt--local-handlers '+lookup-definition-functions) '(mlt--h-ok)))))))

(ert-deftest mod-lookup/register-minor-mode-stacks-and-unstacks ()
  (mlt--with-registered 'mlt-minor-mode '(:definition mlt--h-ok)
    (with-temp-buffer
      (mlt-major-mode)
      (should-not (mlt--local-handlers '+lookup-definition-functions))
      (mlt-minor-mode 1)
      (should (equal (mlt--local-handlers '+lookup-definition-functions) '(mlt--h-ok)))
      (mlt-minor-mode -1)
      (should-not (mlt--local-handlers '+lookup-definition-functions)))))

(ert-deftest mod-lookup/register-extra-parent-modes ()
  (mlt--with-registered 'mlt-major-mode '(:definition mlt--h-ok)
    (unwind-protect
        (progn
          (put 'mlt-extra-mode 'derived-mode-extra-parents '(mlt-major-mode))
          (set-lookup-handlers! 'mlt-major-mode :definition #'mlt--h-ok)
          (with-temp-buffer
            (mlt-extra-mode)
            (run-hooks 'mlt-major-mode-hook)
            (should (equal (mlt--local-handlers '+lookup-definition-functions) '(mlt--h-ok)))))
      (put 'mlt-extra-mode 'derived-mode-extra-parents nil))))

(ert-deftest mod-lookup/set-handler-async-flag ()
  (unwind-protect
      (with-temp-buffer
        (+lookup--set-handler '(mlt--h-ok :async t) '+lookup-definition-functions nil t)
        (should (get 'mlt--h-ok '+lookup-async))
        (+lookup--set-handler #'mlt--h-nil '+lookup-definition-functions t t)
        (should (get 'mlt--h-nil '+lookup-async))
        (+lookup--set-handler #'mlt--h-ok '+lookup-definition-functions nil nil)
        (should-not (memq 'mlt--h-ok (mlt--local-handlers '+lookup-definition-functions))))
    (put 'mlt--h-ok '+lookup-async nil)
    (put 'mlt--h-nil '+lookup-async nil)))

(ert-deftest mod-lookup/set-handler-ignores-nil-spec ()
  (with-temp-buffer
    (+lookup--set-handler nil '+lookup-definition-functions nil t)
    (should-not (local-variable-p '+lookup-definition-functions))))

;;; xref backends

(defvar mlt--xrefs nil "Xrefs returned by the `mlt-xref' backend.")

(cl-defmethod xref-backend-definitions ((_ (eql mlt-xref)) _id) mlt--xrefs)
(cl-defmethod xref-backend-references ((_ (eql mlt-xref)) _id) mlt--xrefs)

(defun mlt--xref (n)
  (xref-make (format "x%d" n) (xref-make-bogus-location "nowhere")))

(ert-deftest mod-lookup/xref-show-without-results-is-nil ()
  (let ((xref-backend-functions (list (lambda () 'mlt-xref)))
        (mlt--xrefs nil)
        shown)
    (should-not (+lookup--xref-show #'xref-backend-definitions mlt--id (lambda (&rest _) (setq shown t))))
    (should-not shown)))

(ert-deftest mod-lookup/xref-show-single-result-reports-whether-it-jumped ()
  (let ((xref-backend-functions (list (lambda () 'mlt-xref)))
        (mlt--xrefs (list (mlt--xref 1))))
    (should (+lookup--xref-show #'xref-backend-definitions mlt--id
                                (lambda (&rest _) (funcall (car xref-after-jump-hook)))))
    (should-not (+lookup--xref-show #'xref-backend-definitions mlt--id #'ignore))))

(ert-deftest mod-lookup/xref-show-several-results-is-deferred ()
  (let ((xref-backend-functions (list (lambda () 'mlt-xref)))
        (mlt--xrefs (list (mlt--xref 1) (mlt--xref 2)))
        got)
    (should (eq 'deferred
                (+lookup--xref-show #'xref-backend-definitions mlt--id
                                    (lambda (fn _) (setq got (funcall fn))))))
    (should (= 2 (length got)))))

(ert-deftest mod-lookup/xref-show-restores-after-jump-hook ()
  (let ((xref-backend-functions (list (lambda () 'mlt-xref)))
        (mlt--xrefs (list (mlt--xref 1)))
        (xref-after-jump-hook nil))
    (+lookup--xref-show #'xref-backend-definitions mlt--id #'ignore)
    (should-not xref-after-jump-hook)))

(ert-deftest mod-lookup/xref-without-any-backend-falls-through-the-chain ()
  (mlt--with-buffer
    (let ((xref-backend-functions (list #'ignore)))
      (mlt--quiet
        (should-not (+lookup--run-handlers #'+lookup-xref-definitions-backend-fn
                                           mlt--id (point-marker)))))))

(ert-deftest mod-lookup/xref-definitions-backend-jumps-to-a-file ()
  (let* ((file (make-temp-file "mlt-xref" nil ".txt" mlt--text))
         (xref-backend-functions (list (lambda () 'mlt-xref)))
         (mlt--xrefs (list (xref-make "loc" (xref-make-file-location file 1 6))))
         (xref-show-definitions-function #'xref-show-definitions-buffer-at-bottom))
    (unwind-protect
        (mlt--keeping-windows
          (cl-letf (((symbol-function 'xref-show-definitions-buffer-at-bottom)
                     (lambda (fetcher _alist)
                       (xref-pop-to-location (car (funcall fetcher)))))
                    ((symbol-function 'xref-show-xrefs) #'ignore))
            (should (+lookup-xref-definitions-backend-fn mlt--id))
            (should (equal (buffer-file-name) file))
            (should (= (point) 7))
            (kill-buffer (current-buffer))))
      (delete-file file))))

;;; Other backends

(ert-deftest mod-lookup/project-search-quotes-the-identifier ()
  (let (query)
    (cl-letf (((symbol-function '+vertico-file-search)
               (lambda (&rest args) (setq query (plist-get args :query)))))
      (should (+lookup-project-search-backend-fn "a.b(c)"))
      (should (equal query (doom-pcre-quote "a.b(c)"))))))

(ert-deftest mod-lookup/project-search-needs-an-identifier ()
  (let (called)
    (cl-letf (((symbol-function '+vertico-file-search) (lambda (&rest _) (setq called t))))
      (should-not (+lookup-project-search-backend-fn nil))
      (should-not called))))

(ert-deftest mod-lookup/project-search-failure-is-nil ()
  (cl-letf (((symbol-function '+vertico-file-search) (lambda (&rest _) (error "no rg"))))
    (should-not (+lookup-project-search-backend-fn mlt--id))))

(ert-deftest mod-lookup/evil-goto-definition-needs-evil ()
  (mlt--with-buffer
    (when (fboundp 'evil-goto-definition) (ert-skip "evil loaded"))
    (should-not (+lookup-evil-goto-definition-backend-fn mlt--id))))

(ert-deftest mod-lookup/evil-goto-definition-succeeds-when-point-leaves-the-symbol ()
  (mlt--with-buffer
    (cl-letf (((symbol-function 'evil-goto-definition) (lambda () (goto-char (point-max)))))
      (should (+lookup-evil-goto-definition-backend-fn mlt--id)))))

(ert-deftest mod-lookup/evil-goto-definition-fails-when-point-stays-on-the-symbol ()
  (mlt--with-buffer
    (cl-letf (((symbol-function 'evil-goto-definition) #'ignore))
      (should-not (+lookup-evil-goto-definition-backend-fn mlt--id)))))

(ert-deftest mod-lookup/evil-goto-definition-without-symbol-is-nil ()
  (with-temp-buffer
    (insert "   ")
    (cl-letf (((symbol-function 'evil-goto-definition) (lambda () (error "unreachable"))))
      (should-not (+lookup-evil-goto-definition-backend-fn mlt--id)))))

;;; ffap backend

(defmacro mlt--with-dir (&rest body)
  "Run BODY with `dir' a temp project (marked by .project) inside `outer', as `default-directory'."
  (declare (indent 0))
  `(let* ((outer (file-name-as-directory (file-truename (make-temp-file "mlt-dir" t))))
          (dir (file-name-as-directory (expand-file-name "proj" outer)))
          (temporary-file-directory (file-truename (make-temp-file "mlt-tmp" t)))
          (project-list-file (expand-file-name "projects" temporary-file-directory))
          (default-directory dir))
     (unwind-protect
         (mlt--keeping-windows
           (require 'ffap)
           (make-directory dir)
           (write-region "" nil (expand-file-name ".project" dir))
           ,@body)
       (dolist (b (buffer-list))
         (when (and (buffer-file-name b) (string-prefix-p dir (buffer-file-name b)))
           (kill-buffer b)))
       (delete-directory outer t)
       (delete-directory temporary-file-directory t))))

(ert-deftest mod-lookup/ffap-opens-an-existing-file ()
  (mlt--with-dir
    (let ((file (expand-file-name "a.txt" dir)))
      (write-region mlt--text nil file)
      (let ((before (current-buffer)))
        (should (+lookup-ffap-backend-fn file))
        (should-not (eq before (current-buffer)))
        (should (equal (buffer-file-name) file))))))

(ert-deftest mod-lookup/ffap-resolves-relative-paths-from-the-project-root ()
  (mlt--with-dir
    (make-directory (expand-file-name "sub/deep" dir) t)
    (make-directory (expand-file-name "other" dir) t)
    (let ((file (expand-file-name "sub/a.txt" dir))
          (default-directory (expand-file-name "other/" dir)))
      (write-region mlt--text nil file)
      (should (+lookup-ffap-backend-fn "sub/a.txt"))
      (should (equal (buffer-file-name) file)))))

(ert-deftest mod-lookup/ffap-ignores-relative-paths-above-the-project ()
  (mlt--with-dir
    (let ((rel "up/x.txt")
          (default-directory dir)
          prompted)
      (make-directory (expand-file-name "up" outer))
      (write-region "" nil (expand-file-name rel outer))
      (cl-letf (((symbol-function '+vertico/consult-fd-or-find)
                 (lambda (&rest a) (setq prompted a))))
        (should-not (+lookup-ffap-backend-fn rel))
        (should (equal prompted (list (doom-project-root) rel)))))))

(ert-deftest mod-lookup/ffap-relative-path-outside-a-project ()
  (let* ((outer (file-name-as-directory (file-truename (make-temp-file "mlt-np" t))))
         (default-directory (expand-file-name "a/" outer))
         (project-list-file (expand-file-name "projects" outer)))
    (unwind-protect
        (progn
          (make-directory default-directory)
          (make-directory (expand-file-name "up" outer))
          (write-region "" nil (expand-file-name "up/x.txt" outer))
          (require 'ffap)
          (cl-letf (((symbol-function 'ffap-prompter) (lambda (_) "unused"))
                    ((symbol-function 'find-file-at-point) #'ignore))
            (should-not (+lookup-ffap-backend-fn "up/x.txt"))))
      (delete-directory outer t))))

(ert-deftest mod-lookup/ffap-with-identifier-loads-ffap ()
  (when (featurep 'ffap) (unload-feature 'ffap t))
  ;; Stub the project check and fallbacks, so the run does not depend on the cwd; only the missing `ffap-url-p' could fail.
  (cl-letf (((symbol-function 'doom-project-p) (lambda () t))
            ((symbol-function '+vertico/consult-fd-or-find) #'ignore)
            ((symbol-function 'ffap-prompter) (lambda (_) "unused"))
            ((symbol-function 'find-file-at-point) #'ignore))
    (should (condition-case nil
                (progn (+lookup-ffap-backend-fn "/nonexistent/mlt-file") t)
              (void-function nil)))))

(ert-deftest mod-lookup/ffap-falls-back-to-project-file-search ()
  (mlt--with-dir
    (let (args)
      (cl-letf (((symbol-function '+vertico/consult-fd-or-find) (lambda (&rest a) (setq args a))))
        (should-not (+lookup-ffap-backend-fn "missing-file"))
        (should (equal args (list (doom-project-root) "missing-file")))))))

(ert-deftest mod-lookup/ffap-outside-a-project-prompts ()
  (let ((default-directory (file-name-as-directory (file-truename (make-temp-file "mlt-plain" t))))
        (project-list-file (expand-file-name "projects" (make-temp-file "mlt-pl" t)))
        prompted opened)
    (cl-letf (((symbol-function 'ffap-prompter) (lambda (g) (setq prompted g) "picked"))
              ((symbol-function 'find-file-at-point) (lambda (f) (setq opened f))))
      (unwind-protect
          (progn (should-not (+lookup-ffap-backend-fn "missing-file"))
                 (should (equal prompted "missing-file"))
                 (should (equal opened "picked")))
        (delete-directory default-directory t)))))

(ert-deftest mod-lookup/ffap-uses-the-active-region ()
  (mlt--with-dir
    (let ((file (expand-file-name "r.txt" dir)))
      (write-region "" nil file)
      (with-temp-buffer
        (insert file)
        (transient-mark-mode 1)
        (set-mark (point-min))
        (goto-char (point-max))
        (activate-mark)
        (should (+lookup-ffap-backend-fn nil))
        (should (equal (buffer-file-name) file))))))

(ert-deftest mod-lookup/ffap-guesses-the-file-at-point ()
  (mlt--with-dir
    (let ((file (expand-file-name "p.txt" dir)))
      (write-region "" nil file)
      (with-temp-buffer
        (insert "see " file " here")
        (goto-char 8)
        (should (+lookup-ffap-backend-fn nil))
        (should (equal (buffer-file-name) file))))))

;;; bug-reference backend

(defconst mlt--remote "https://github.com/acme/widget.git")

(ert-deftest mod-lookup/bug-reference-opens-the-issue-url ()
  (unless (executable-find "git") (ert-skip "git missing"))
  (mlt--with-dir
    (let ((default-directory dir)
          (file (expand-file-name "n.txt" dir))
          opened)
      (dolist (args `(("init" "-q") ("remote" "add" "origin" ,mlt--remote)))
        (apply #'call-process "git" nil nil nil args))
      (write-region "fix #42 now\n" nil file)
      (find-file-noselect file)
      (with-current-buffer (find-file-noselect file)
        (goto-char 6)
        (cl-letf (((symbol-function 'browse-url) (lambda (url &rest _) (setq opened url))))
          (+lookup-bug-reference-backend-fn nil))
        (should (equal opened "https://github.com/acme/widget/issues/42"))))))

(ert-deftest mod-lookup/bug-reference-without-reference-does-nothing ()
  (unless (executable-find "git") (ert-skip "git missing"))
  (mlt--with-dir
    (let ((default-directory dir)
          (file (expand-file-name "n.txt" dir))
          opened)
      (dolist (args `(("init" "-q") ("remote" "add" "origin" ,mlt--remote)))
        (apply #'call-process "git" nil nil nil args))
      (write-region "no reference\n" nil file)
      (with-current-buffer (find-file-noselect file)
        (goto-char 4)
        (cl-letf (((symbol-function 'browse-url) (lambda (url &rest _) (setq opened url))))
          (should-not (+lookup-bug-reference-backend-fn nil)))
        (should-not opened)))))

;;; config.el

(ert-deftest mod-lookup/config-defaults-and-remaps ()
  (should (equal (default-value '+lookup-definition-functions)
                 '(+lookup-xref-definitions-backend-fn
                   +lookup-project-search-backend-fn
                   +lookup-evil-goto-definition-backend-fn)))
  (should (equal (default-value '+lookup-references-functions)
                 '(+lookup-xref-references-backend-fn +lookup-project-search-backend-fn)))
  (should (equal (default-value '+lookup-file-functions)
                 '(+lookup-bug-reference-backend-fn +lookup-ffap-backend-fn)))
  (should-not (default-value '+lookup-implementations-functions))
  (should-not (default-value '+lookup-type-definition-functions))
  (should-not (default-value '+lookup-documentation-functions))
  (should (eq (key-binding [remap xref-find-definitions]) #'+lookup/definition))
  (should (eq (key-binding [remap xref-find-references]) #'+lookup/references)))

;;; mod-lookup-tests.el ends here
