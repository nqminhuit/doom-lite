;;; mod-lsp-tests.el --- tools/lsp eglot glue -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'eglot)

(defconst mlsp--root
  (expand-file-name "../../" (file-name-directory (or load-file-name buffer-file-name))))

(defun mlsp--path (rel) (expand-file-name rel mlsp--root))

(load (mlsp--path "lisp/doom-lib.el") nil t)
(dolist (f '("debug" "popup"))
  (load (mlsp--path (format "lisp/lib/%s.el" f)) nil t))

;; Stand-in for use-package!: runs :init and :config at once for eglot, the only package
;; that is installed; other blocks (consult-eglot) are skipped.
(defmacro use-package! (pkg &rest args)
  (declare (debug t))
  (when (eq pkg 'eglot)
    (let (forms)
      (while args
        (let ((key (pop args)))
          (if (memq key '(:init :config))
              (while (and args (not (keywordp (car args))))
                (push (pop args) forms))
            (when (keywordp key) (pop args)))))
      `(progn ,@(nreverse forms)))))

(dolist (f '("text" "strings" "files" "buffers"))
  (load (mlsp--path (format "lisp/lib/%s.el" f)) nil t))
(load (mlsp--path "modules/tools/lookup/autoload/lookup.el") nil t)
(load (mlsp--path "modules/tools/lookup/config.el") nil t)
(load (mlsp--path "modules/tools/lsp/autoload/common.el") nil t)
(load (mlsp--path "modules/tools/lsp/autoload/eglot.el") nil t)

;; Eglot's settings and the global minor mode are restored after the config is evaluated.
(defvar mlsp--saved-eglot-config nil)
(let ((eglot-events-buffer-config (copy-sequence eglot-events-buffer-config))
      (eglot-sync-connect eglot-sync-connect)
      (eglot-autoshutdown eglot-autoshutdown)
      (eglot-max-file-watches eglot-max-file-watches)
      (eglot-code-action-indications eglot-code-action-indications)
      (display-buffer-alist display-buffer-alist))
  (load (mlsp--path "modules/tools/lsp/config.el") nil t)
  (setq mlsp--saved-eglot-config
        (list :events-size (plist-get eglot-events-buffer-config :size)
              :sync eglot-sync-connect
              :autoshutdown eglot-autoshutdown
              :watches eglot-max-file-watches
              :indications eglot-code-action-indications
              :popup (cl-some (lambda (e) (and (stringp (car e)) (string-match-p "eglot-help" (car e))))
                              display-buffer-alist))))

(defconst mlsp--hover "doc text")

;;; lsp!

(define-derived-mode mlsp-lang-mode fundamental-mode "MlspLang")
(define-derived-mode mlsp-unknown-mode fundamental-mode "MlspNone")

(ert-deftest mod-lsp/lsp-starts-eglot-when-a-client-exists ()
  (let ((eglot-server-programs '((mlsp-lang-mode "fake-server")))
        ensured)
    (cl-letf (((symbol-function 'eglot-ensure) (lambda () (setq ensured t))))
      (with-temp-buffer
        (mlsp-lang-mode)
        (lsp!)))
    (should ensured)))

(ert-deftest mod-lsp/lsp-reports-modes-without-a-client ()
  (let ((eglot-server-programs '((mlsp-lang-mode "fake-server")))
        ensured msgs)
    (cl-letf (((symbol-function 'eglot-ensure) (lambda () (setq ensured t)))
              ((symbol-function 'message) (lambda (fmt &rest a) (push (apply #'format fmt a) msgs))))
      (with-temp-buffer
        (mlsp-unknown-mode)
        (lsp!)))
    (should-not ensured)
    (should (cl-some (lambda (m) (string-match-p "No client defined for mlsp-unknown-mode" m)) msgs))))

(ert-deftest mod-lsp/lsp-is-a-noop-without-eglot ()
  (let (ensured)
    (cl-letf (((symbol-function 'require) (lambda (feature &rest _) (not (eq feature 'eglot))))
              ((symbol-function 'eglot-ensure) (lambda () (setq ensured t))))
      (should-not (lsp!)))
    (should-not ensured)))

;;; +eglot-lookup-documentation

(defmacro mlsp--with-hover (hover &rest body)
  "Run BODY with the language server answering HOVER (a plist) to hover requests."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'jsonrpc-request) (lambda (&rest _) ,hover))
             ((symbol-function 'eglot--current-server-or-lose) (lambda () 'server))
             ((symbol-function 'eglot--TextDocumentPositionParams) (lambda () nil))
             ((symbol-function 'eglot--hover-info) (lambda (contents _range) contents)))
     (let ((+eglot--help-buffer nil))
       (unwind-protect (save-window-excursion ,@body)
         (when (buffer-live-p +eglot--help-buffer) (kill-buffer +eglot--help-buffer))))))

(ert-deftest mod-lsp/documentation-shows-the-hover-text ()
  (mlsp--with-hover (list :contents mlsp--hover)
    (with-temp-buffer
      (insert "symbol")
      (goto-char 2)
      (should (eq 'deferred (+eglot-lookup-documentation nil)))
      (should (buffer-live-p +eglot--help-buffer))
      (should (equal (buffer-name +eglot--help-buffer) "*eglot-help for symbol*"))
      (should (string-match-p mlsp--hover (with-current-buffer +eglot--help-buffer (buffer-string)))))))

(ert-deftest mod-lsp/documentation-reuses-its-help-buffer ()
  (mlsp--with-hover (list :contents mlsp--hover)
    (with-temp-buffer
      (insert "symbol")
      (goto-char 2)
      (+eglot-lookup-documentation nil)
      (let ((first +eglot--help-buffer))
        (+eglot-lookup-documentation nil)
        (should (eq first +eglot--help-buffer))))))

(ert-deftest mod-lsp/documentation-falls-back-to-local-help ()
  (let (local-help)
    (cl-letf (((symbol-function 'display-local-help) (lambda () (setq local-help t))))
      (mlsp--with-hover (list :contents [])
        (with-temp-buffer
          (should (eq 'deferred (+eglot-lookup-documentation nil)))
          (should local-help)
          (should-not +eglot--help-buffer))))))

;;; +lsp-optimization-mode

(defmacro mlsp--with-clean-optimization (&rest body)
  "Run BODY with the optimization mode off and its tracked globals restored after."
  (declare (indent 0))
  `(let ((rpom (default-value 'read-process-output-max))
         (gc (default-value 'gc-cons-threshold)))
     (unwind-protect
         (progn (+lsp-optimization-mode -1)
                (setq +lsp--optimization-init-p nil)
                ,@body)
       (+lsp-optimization-mode -1)
       (setq-default read-process-output-max rpom gc-cons-threshold gc)
       (setq +lsp--optimization-init-p nil))))

(ert-deftest mod-lsp/optimization-raises-and-restores-process-output-max ()
  (mlsp--with-clean-optimization
    (let ((before (default-value 'read-process-output-max)))
      (+lsp-optimization-mode 1)
      (should (= (default-value 'read-process-output-max) (* 1024 1024)))
      (+lsp-optimization-mode -1)
      (should (= (default-value 'read-process-output-max) before)))))

(ert-deftest mod-lsp/optimization-doubles-and-restores-gc-threshold ()
  (skip-unless (not (fboundp 'igc-info)))
  (mlsp--with-clean-optimization
    (let ((before (default-value 'gc-cons-threshold)))
      (+lsp-optimization-mode 1)
      (should (= (default-value 'gc-cons-threshold) (* 2 before)))
      (+lsp-optimization-mode -1)
      (should (= (default-value 'gc-cons-threshold) before)))))

(ert-deftest mod-lsp/optimization-keeps-gc-threshold-under-igc ()
  (skip-unless (fboundp 'igc-info))
  (mlsp--with-clean-optimization
    (let ((before (default-value 'gc-cons-threshold)))
      (+lsp-optimization-mode 1)
      (should (= (default-value 'gc-cons-threshold) before)))))

(ert-deftest mod-lsp/optimization-enabling-twice-keeps-the-original-defaults ()
  (mlsp--with-clean-optimization
    (let ((before (default-value 'read-process-output-max))
          (gc (default-value 'gc-cons-threshold)))
      (+lsp-optimization-mode 1)
      (+lsp-optimization-mode 1)
      (+lsp-optimization-mode -1)
      (should (= (default-value 'read-process-output-max) before))
      (should (= (default-value 'gc-cons-threshold) gc)))))

(ert-deftest mod-lsp/optimization-disabling-when-never-enabled-changes-nothing ()
  (mlsp--with-clean-optimization
    (let ((before (default-value 'read-process-output-max))
          (gc (default-value 'gc-cons-threshold)))
      (+lsp-optimization-mode -1)
      (should (= (default-value 'read-process-output-max) before))
      (should (= (default-value 'gc-cons-threshold) gc)))))

;;; +eglot.el configuration

(ert-deftest mod-lsp/config-sets-eglot-options ()
  (should (eql (plist-get mlsp--saved-eglot-config :sync) 0))
  (should (plist-get mlsp--saved-eglot-config :autoshutdown))
  (should (= (plist-get mlsp--saved-eglot-config :watches) 5000))
  (should (equal (plist-get mlsp--saved-eglot-config :indications) '(eldoc-hint)))
  (should (eql (plist-get mlsp--saved-eglot-config :events-size) 0)))

(ert-deftest mod-lsp/config-eglot-options-exist ()
  (dolist (opt '(eglot-sync-connect eglot-autoshutdown eglot-max-file-watches
                 eglot-code-action-indications eglot-events-buffer-config))
    (should (boundp opt))))

(ert-deftest mod-lsp/config-type-definition-handler-is-defined ()
  (should (fboundp 'eglot-find-typeDefinition)))

(ert-deftest mod-lsp/config-adds-a-help-popup-rule ()
  (should (plist-get mlsp--saved-eglot-config :popup)))

(ert-deftest mod-lsp/config-registers-lookup-handlers-for-managed-buffers ()
  (with-temp-buffer
    ;; Same effect as enabling `eglot--managed-mode' without starting a server.
    (setq-local eglot--managed-mode t)
    (funcall '+lookup--init-eglot--managed-mode-handlers-h)
    (should (equal (remq t +lookup-definition-functions) '(xref-find-definitions)))
    (should (equal (remq t +lookup-references-functions) '(xref-find-references)))
    (should (equal (remq t +lookup-implementations-functions) '(eglot-find-implementation)))
    (should (equal (remq t +lookup-type-definition-functions) '(eglot-find-typeDefinition)))
    (should (equal (remq t +lookup-documentation-functions) '(+eglot-lookup-documentation)))))

(ert-deftest mod-lsp/config-handlers-do-not-apply-outside-managed-buffers ()
  (with-temp-buffer
    (funcall '+lookup--init-eglot--managed-mode-handlers-h)
    (should-not (local-variable-p '+lookup-definition-functions))))

;;; +lsp--other-live-servers-p

(defun mlsp--servers (&rest pairs)
  "Return a fresh `eglot--servers-by-project' hash built from PAIRS (project server...)."
  (let ((table (make-hash-table :test 'equal)))
    (while pairs
      (puthash (pop pairs) (pop pairs) table))
    table))

(ert-deftest mod-lsp/other-live-servers-ignores-the-server-itself ()
  (let ((eglot--servers-by-project (mlsp--servers "proj" '(srv))))
    (cl-letf (((symbol-function 'jsonrpc-running-p) (lambda (_) t)))
      (should-not (+lsp--other-live-servers-p 'srv)))))

(ert-deftest mod-lsp/other-live-servers-finds-a-running-peer ()
  (let ((eglot--servers-by-project (mlsp--servers "proj" '(srv) "other" '(peer))))
    (cl-letf (((symbol-function 'jsonrpc-running-p) (lambda (s) (memq s '(srv peer)))))
      (should (+lsp--other-live-servers-p 'srv)))))

(ert-deftest mod-lsp/other-live-servers-skips-a-stopped-peer ()
  (let ((eglot--servers-by-project (mlsp--servers "proj" '(srv) "other" '(peer))))
    (cl-letf (((symbol-function 'jsonrpc-running-p) (lambda (s) (eq s 'srv))))
      (should-not (+lsp--other-live-servers-p 'srv)))))

;;; Deferred shutdown advice

(defmacro mlsp--with-shutdown-recorder (&rest body)
  "Run BODY with `eglot-shutdown' replaced by a recorder (`shutdowns') and timers captured.
`eglot--servers-by-project' is bound to an empty table (no other servers)."
  (declare (indent 0))
  `(let (shutdowns timers (modes nil)
         (eglot--servers-by-project (mlsp--servers)))
     (cl-letf (((symbol-function 'eglot-shutdown) (lambda (server) (push server shutdowns)))
               ((symbol-function 'eglot--managed-buffers) (lambda (_) nil))
               ((symbol-function '+lsp-optimization-mode) (lambda (&optional arg) (push arg modes)))
               ((symbol-function 'run-at-time)
                (lambda (delay _repeat fn &rest args) (push (list delay fn args) timers))))
       ,@body)))

(defun mlsp--advised-shutdown ()
  (+lsp--defer-server-shutdown-a (lambda (&optional server) (eglot-shutdown server)) 'srv))

(ert-deftest mod-lsp/shutdown-is-immediate-without-a-delay ()
  (dolist (delay '(nil 0))
    (mlsp--with-shutdown-recorder
      (let ((+lsp-defer-shutdown delay))
        (mlsp--advised-shutdown)
        (should (equal shutdowns '(srv)))
        (should (equal modes '(-1)))
        (should-not timers)))))

(ert-deftest mod-lsp/shutdown-is-deferred-by-the-configured-seconds ()
  (mlsp--with-shutdown-recorder
    (let ((+lsp-defer-shutdown 7))
      (mlsp--advised-shutdown)
      (should-not shutdowns)
      (should (= 1 (length timers)))
      (should (= 7 (car (car timers)))))))

(ert-deftest mod-lsp/shutdown-defaults-to-three-seconds-for-non-numbers ()
  (mlsp--with-shutdown-recorder
    (let ((+lsp-defer-shutdown t))
      (mlsp--advised-shutdown)
      (should (= 3 (car (car timers)))))))

(ert-deftest mod-lsp/deferred-shutdown-runs-once-no-buffers-remain ()
  (mlsp--with-shutdown-recorder
    (let ((+lsp-defer-shutdown 3))
      (mlsp--advised-shutdown)
      (pcase-let ((`(,_ ,fn ,args) (car timers)))
        (apply fn args))
      (should (equal shutdowns '(srv)))
      (should (equal modes '(-1))))))

(ert-deftest mod-lsp/deferred-shutdown-is-skipped-when-buffers-reopened ()
  (mlsp--with-shutdown-recorder
    (let ((+lsp-defer-shutdown 3))
      (cl-letf (((symbol-function 'eglot--managed-buffers) (lambda (_) (list (current-buffer)))))
        (mlsp--advised-shutdown)
        (pcase-let ((`(,_ ,fn ,args) (car timers)))
          (apply fn args))
        (should-not shutdowns)
        (should-not modes)))))

(ert-deftest mod-lsp/shutdown-advice-does-not-leak ()
  (mlsp--with-shutdown-recorder
    (let ((+lsp-defer-shutdown 0))
      (mlsp--advised-shutdown)
      (should-not (advice--p (symbol-function 'eglot-shutdown))))))

(ert-deftest mod-lsp/shutdown-keeps-optimization-while-another-server-runs ()
  (mlsp--with-shutdown-recorder
    (let ((+lsp-defer-shutdown 0))
      (puthash "proj" '(srv) eglot--servers-by-project)
      (puthash "other" '(peer) eglot--servers-by-project)
      (cl-letf (((symbol-function 'jsonrpc-running-p) (lambda (s) (eq s 'peer))))
        (mlsp--advised-shutdown))
      (should (equal shutdowns '(srv)))
      (should-not modes))))

(ert-deftest mod-lsp/shutdown-disables-optimization-when-no-other-server-runs ()
  (mlsp--with-shutdown-recorder
    (let ((+lsp-defer-shutdown 0))
      (puthash "proj" '(srv) eglot--servers-by-project)
      (cl-letf (((symbol-function 'jsonrpc-running-p) (lambda (_) t)))
        (mlsp--advised-shutdown))
      (should (equal shutdowns '(srv)))
      (should (equal modes '(-1))))))

;;; mod-lsp-tests.el ends here
