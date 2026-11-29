;;; lib-text-tests.el --- lisp/lib/text.el -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'subr-x)

(defconst ltt--root
  (expand-file-name "../../" (file-name-directory (or load-file-name buffer-file-name))))

(load (expand-file-name "tests/packages-paths.el" ltt--root) nil t)
(dolist (pkg '("evil" "goto-chg"))
  (let ((dir (tpp-build-dir ltt--root pkg)))
    (when (file-directory-p dir) (add-to-list 'load-path dir))))

(load (expand-file-name "lisp/doom-lib.el" ltt--root) nil t)
(load (expand-file-name "lisp/lib/text.el" ltt--root) nil t)

(defmacro ltt--with-buffer (mode content &rest body)
  "Run BODY in a temp buffer in MODE holding CONTENT, point at the \"|\" marker.
Without a marker, point stays at the end."
  (declare (indent 2))
  `(with-temp-buffer
     (funcall #',mode)
     (insert ,content)
     (goto-char (point-min))
     (if (search-forward "|" nil t) (delete-char -1) (goto-char (point-max)))
     ,@body))

;;; syntax-ppss memoization

(ert-deftest ltt/syntax-ppss-matches-builtin ()
  (ltt--with-buffer emacs-lisp-mode "(a \"str|ing\" b)"
    ;; Elements 2 and 6 legitimately differ between cached and fresh `syntax-ppss' calls.
    (dolist (n '(0 3 4 8))
      (should (equal (nth n (doom-syntax-ppss)) (nth n (syntax-ppss)))))
    (should (equal (doom-syntax-ppss 1) (syntax-ppss 1)))))

(ert-deftest ltt/syntax-ppss-memoizes-same-point ()
  (ltt--with-buffer emacs-lisp-mode "(a b|)"
    (let ((calls 0))
      (cl-letf (((symbol-function 'syntax-ppss)
                 (lambda (&rest _) (cl-incf calls) (list 1))))
        (doom-syntax-ppss)
        (doom-syntax-ppss)
        (should (= calls 1))
        (doom-syntax-ppss (1- (point)))
        (should (= calls 2))))))

(ert-deftest ltt/syntax-ppss-memo-invalidated-by-narrowing ()
  (ltt--with-buffer emacs-lisp-mode "(a b|) (c d)"
    (let ((calls 0))
      (cl-letf (((symbol-function 'syntax-ppss)
                 (lambda (&rest _) (cl-incf calls) (list 0))))
        (doom-syntax-ppss)
        (save-restriction
          (narrow-to-region 1 4)
          (doom-syntax-ppss))
        (should (= calls 2))))))

(ert-deftest ltt/syntax-ppss-memo-reset-on-edit ()
  (ltt--with-buffer emacs-lisp-mode "(a b|)"
    (doom-syntax-ppss)
    (should doom--sppss-memo-last-point)
    (should (memq #'doom--sppss-memo-reset-h before-change-functions))
    (insert "x")
    (should-not doom--sppss-memo-last-point)
    (should-not doom--sppss-memo-last-result)))

(ert-deftest ltt/syntax-ppss-hook-installed-once ()
  (ltt--with-buffer emacs-lisp-mode "(a|)"
    (doom-syntax-ppss)
    (doom-syntax-ppss 1)
    (should (= 1 (cl-count #'doom--sppss-memo-reset-h before-change-functions)))))

;;; Comment and string detection

(ert-deftest ltt/in-comment-elisp ()
  (ltt--with-buffer emacs-lisp-mode "(a) ; hel|lo"
    (should (doom-point-in-comment-p))
    (should-not (doom-point-in-comment-p 2))))

(ert-deftest ltt/in-comment-not-in-code ()
  (ltt--with-buffer emacs-lisp-mode "(a b|)"
    (should-not (doom-point-in-comment-p))))

(ert-deftest ltt/in-comment-opener-counts ()
  (ltt--with-buffer emacs-lisp-mode "(a) |; hello"
    (should (doom-point-in-comment-p))))

(ert-deftest ltt/in-comment-trailing-newline-is-not-comment ()
  (ltt--with-buffer emacs-lisp-mode "; hello\n|(a)"
    (should (doom-point-in-comment-p 3))
    (should-not (doom-point-in-comment-p (point)))))

(ert-deftest ltt/in-comment-semicolon-inside-string ()
  (ltt--with-buffer emacs-lisp-mode "\"a ; b|\""
    (should-not (doom-point-in-comment-p))))

(ert-deftest ltt/in-comment-at-point-max-and-empty ()
  (ltt--with-buffer emacs-lisp-mode ""
    (should-not (doom-point-in-comment-p)))
  (ltt--with-buffer emacs-lisp-mode "; c"
    (should (doom-point-in-comment-p (point-max)))))

(ert-deftest ltt/in-comment-out-of-range-is-nil ()
  (ltt--with-buffer emacs-lisp-mode "(a)"
    (should-not (doom-point-in-comment-p 9999))))

(ert-deftest ltt/in-comment-c-two-char-delimiters ()
  ;; Exercises the two-character comment delimiter syntax flags.
  (ltt--with-buffer c-mode "int x; /* hi */\nint y; // bye\n"
    (goto-char (point-min))
    (search-forward "/*")
    (should (doom-point-in-comment-p (- (point) 2)))
    (should (doom-point-in-comment-p (- (point) 1)))
    (should (doom-point-in-comment-p (+ (point) 1)))
    (search-forward "*/")
    (should (doom-point-in-comment-p (- (point) 1)))
    (should-not (doom-point-in-comment-p (point)))
    (search-forward "//")
    (should (doom-point-in-comment-p (- (point) 2)))
    (should (doom-point-in-comment-p (- (point) 1)))
    (should-not (doom-point-in-comment-p (point-min)))))

(ert-deftest ltt/in-string ()
  (ltt--with-buffer emacs-lisp-mode "(a \"str|ing\" b)"
    (should (eq (doom-point-in-string-p) ?\"))
    (should-not (doom-point-in-string-p 2))
    (should-not (doom-point-in-string-p (point-max)))))

(ert-deftest ltt/in-string-before-opening-quote ()
  (ltt--with-buffer emacs-lisp-mode "|\"str\""
    (should-not (doom-point-in-string-p))
    (should (doom-point-in-string-p 3))))

(ert-deftest ltt/in-string-empty-buffer-and-bad-position ()
  (ltt--with-buffer emacs-lisp-mode ""
    (should-not (doom-point-in-string-p)))
  (ltt--with-buffer emacs-lisp-mode "\"abc\""
    (should-not (doom-point-in-string-p 9999))))

(ert-deftest ltt/in-string-respects-narrowing ()
  (ltt--with-buffer emacs-lisp-mode "(a \"str|ing\" b)"
    (let ((p (point)))
      (save-restriction
        (narrow-to-region p (point-max))
        ;; The opening quote is outside the restriction.
        (should-not (doom-point-in-string-p p))))))

;;; Region helpers

(defmacro ltt--with-region (content &rest body)
  "Run BODY in a temp buffer with CONTENT and the region set to 3..8."
  (declare (indent 1))
  `(with-temp-buffer
     (insert ,content)
     (let ((transient-mark-mode t))
       (goto-char 3)
       (push-mark 8 t t)
       (setq mark-active t)
       ,@body)))

(ert-deftest ltt/region-active-p ()
  (ltt--with-region "0123456789"
    (should (doom-region-active-p))
    (setq mark-active nil)
    (should-not (doom-region-active-p))))

(ert-deftest ltt/region-inactive-without-mark ()
  (with-temp-buffer
    (insert "abc")
    (should-not (doom-region-active-p))
    (should (equal (doom-region-bounds) '(nil . nil)))
    (should (equal (doom-region-bounds t) '(nil nil)))
    (should-not (doom-region))))

(ert-deftest ltt/region-bounds-and-contents ()
  (ltt--with-region "0123456789"
    (should (= (doom-region-beginning) 3))
    (should (= (doom-region-end) 8))
    (should (equal (doom-region-bounds) '(3 . 8)))
    (should (equal (doom-region-bounds t) '(3 8)))
    (should (equal (doom-region) "23456"))))

(ert-deftest ltt/region-no-properties ()
  (ltt--with-region "0123456789"
    (put-text-property 3 8 'face 'bold)
    (should (get-text-property 0 'face (doom-region)))
    (should-not (get-text-property 0 'face (doom-region t)))
    (should (equal (doom-region t) "23456"))))

(ert-deftest ltt/region-empty-selection ()
  (with-temp-buffer
    (insert "abc")
    (let ((transient-mark-mode t))
      (push-mark (point) t t)
      (setq mark-active t)
      ;; `use-region-p' is nil for an empty region.
      (should-not (doom-region-active-p))
      (should-not (doom-region)))))

(ert-deftest ltt/region-evil-visual-state ()
  (skip-unless (require 'evil nil t))
  (with-temp-buffer
    (insert "0123456789")
    (let ((evil-want-keybinding nil))
      (evil-local-mode 1)
      (unwind-protect
          (progn
            (evil-visual-select 3 6 'inclusive)
            (should (doom-region-active-p))
            (should (= (doom-region-beginning) 3))
            (should (= (doom-region-end) 6))
            (should (equal (doom-region t) "234"))
            (evil-exit-visual-state)
            (should-not (doom-region-active-p)))
        (evil-local-mode -1)))))

;;; thing-at-point

(ert-deftest ltt/thing-string-passthrough ()
  (with-temp-buffer
    (should (equal (doom-thing-at-point-or-region "literal") "literal"))))

(ert-deftest ltt/thing-prefers-region ()
  (ltt--with-region "0123456789"
    (should (equal (doom-thing-at-point-or-region) "23456"))
    (should (equal (doom-thing-at-point-or-region 'word) "23456"))))

(ert-deftest ltt/thing-named-thing ()
  (ltt--with-buffer text-mode "alpha be|ta gamma"
    (should (equal (doom-thing-at-point-or-region 'word) "beta"))))

(ert-deftest ltt/thing-named-thing-nothing-found ()
  (ltt--with-buffer text-mode "   |   "
    (should-not (doom-thing-at-point-or-region 'word))))

(ert-deftest ltt/thing-defaults-to-xref-identifier ()
  (ltt--with-buffer emacs-lisp-mode "(foo-bar| baz)"
    (should (equal (doom-thing-at-point-or-region) "foo-bar"))))

(ert-deftest ltt/thing-eglot-backend-falls-back-to-symbol ()
  (ltt--with-buffer emacs-lisp-mode "(foo-bar| baz)"
    (cl-letf (((symbol-function 'xref-find-backend) (lambda () 'eglot))
              ((symbol-function 'xref-backend-identifier-at-point)
               (lambda (_) "hardcoded")))
      (should (equal (doom-thing-at-point-or-region) "foo-bar")))))

;;; Line navigation

(defmacro ltt--lines (content &rest body)
  "Like `ltt--with-buffer' in `emacs-lisp-mode' with fixed indentation settings."
  (declare (indent 1))
  `(ltt--with-buffer emacs-lisp-mode ,content
     (setq-local indent-tabs-mode nil)
     ,@body))

(ert-deftest ltt/bol-bot-eot-eol-plain ()
  (ltt--lines "  foo bar|"
    (should (equal (doom--bol-bot-eot-eol) '(1 3 10 10)))))

(ert-deftest ltt/bol-bot-eot-eol-trailing-comment ()
  (ltt--lines "  (a) ; note|"
    (cl-destructuring-bind (bol bot eot eol) (doom--bol-bot-eot-eol)
      (should (= bol 1))
      (should (= bot 3))
      (should (= eot 6))
      (should (= eol (point-max))))))

(ert-deftest ltt/bol-bot-eot-eol-explicit-position ()
  (ltt--lines "aa\n  bb|\ncc"
    (should (equal (doom--bol-bot-eot-eol 1) '(1 1 3 3)))
    (should (= (point) 8))))

(ert-deftest ltt/bol-bot-eot-eol-empty-and-blank-lines ()
  (ltt--lines ""
    (should (equal (doom--bol-bot-eot-eol) '(1 1 1 1))))
  (ltt--lines "   |"
    (cl-destructuring-bind (bol bot _eot eol) (doom--bol-bot-eot-eol)
      (should (= bol 1))
      (should (= bot 4))
      (should (= eol 4)))))

(ert-deftest ltt/bol-bot-eot-eol-without-comment-syntax ()
  (ltt--with-buffer text-mode "  foo # x|"
    (let ((comment-use-syntax nil)
          (comment-start-skip "#+ *"))
      (cl-destructuring-bind (_bol bot eot eol) (doom--bol-bot-eot-eol)
        (should (= bot 3))
        (should (= eot 7))
        (should (= eol (point-max)))))))

(ert-deftest ltt/backward-to-bol-or-indent-cycles ()
  (ltt--lines "  foo bar|"
    (setq doom--last-backward-pt nil)
    (doom/backward-to-bol-or-indent)
    (should (= (point) 3))
    (doom/backward-to-bol-or-indent)
    (should (= (point) 1))
    (doom/backward-to-bol-or-indent)
    (should (= (point) 3))))

(ert-deftest ltt/backward-to-bol-from-inside-indentation ()
  (ltt--lines " | foo"
    (setq doom--last-backward-pt nil)
    (doom/backward-to-bol-or-indent)
    (should (= (point) 1))
    (doom/backward-to-bol-or-indent)
    (should (= (point) 2))))

(ert-deftest ltt/backward-to-bol-on-empty-buffer ()
  (ltt--lines ""
    (setq doom--last-backward-pt nil)
    (doom/backward-to-bol-or-indent)
    (should (= (point) 1))))

(ert-deftest ltt/backward-to-bol-explicit-point ()
  (ltt--lines "  foo bar\n  baz"
    (setq doom--last-backward-pt nil)
    (doom/backward-to-bol-or-indent 8)
    (should (= (point) 3))))

(ert-deftest ltt/forward-to-last-non-comment-or-eol ()
  (ltt--lines "(a) ; note"
    (setq doom--last-forward-pt nil)
    (goto-char (point-min))
    (doom/forward-to-last-non-comment-or-eol)
    (should (= (point) 4))
    (doom/forward-to-last-non-comment-or-eol)
    (should (= (point) (point-max)))))

(ert-deftest ltt/forward-to-last-without-comment-goes-to-eol ()
  (ltt--lines "foo bar"
    (goto-char (point-min))
    (doom/forward-to-last-non-comment-or-eol)
    (should (= (point) (point-max)))))

(ert-deftest ltt/forward-to-last-from-eol-returns ()
  (ltt--lines "(a) ; note"
    (setq doom--last-forward-pt nil)
    (goto-char (point-max))
    (doom/forward-to-last-non-comment-or-eol)
    (should (= (point) 4))))

;;; Editing commands

(ert-deftest ltt/backward-kill-to-bol-and-indent ()
  (ltt--lines "(a\n    foo|)"
    (let ((kill-ring nil))
      (doom/backward-kill-to-bol-and-indent)
      (should (equal (buffer-string) "(a\n )"))
      (should (= (point) 5)))))

(ert-deftest ltt/backward-kill-on-empty-line-keeps-it-empty ()
  (ltt--lines "foo\n   |"
    (doom/backward-kill-to-bol-and-indent)
    (should (equal (buffer-string) "foo\n"))))

(ert-deftest ltt/backward-kill-at-bol-is-noop ()
  (ltt--lines "foo\n|bar"
    (doom/backward-kill-to-bol-and-indent)
    (should (equal (buffer-string) "foo\nbar"))))

(ert-deftest ltt/delete-backward-word-keeps-kill-ring ()
  (ltt--with-buffer text-mode "one two|"
    (let ((kill-ring '("keep")) (kill-ring-yank-pointer nil))
      (doom/delete-backward-word 1)
      (should (equal (buffer-string) "one "))
      (should (equal kill-ring '("keep"))))))

(ert-deftest ltt/delete-backward-word-multiple-and-at-bob ()
  (ltt--with-buffer text-mode "one two three|"
    (doom/delete-backward-word 2)
    (should (equal (buffer-string) "one ")))
  (ltt--with-buffer text-mode "|word"
    (should-not (condition-case nil (progn (doom/delete-backward-word 1) nil) (error t)))
    (should (equal (buffer-string) "word"))))

(ert-deftest ltt/delete-backward-word-read-only-is-silent ()
  (ltt--with-buffer text-mode "one two|"
    (setq buffer-read-only t)
    (doom/delete-backward-word 1)
    (should (equal (buffer-string) "one two"))))

(ert-deftest ltt/delete-trailing-newlines ()
  (ltt--with-buffer text-mode "foo\n\n\n|"
    (let ((require-final-newline nil))
      (doom/delete-trailing-newlines))
    (should (equal (buffer-string) "foo\n"))))

(ert-deftest ltt/delete-trailing-newlines-edge-cases ()
  (ltt--with-buffer text-mode ""
    (doom/delete-trailing-newlines)
    (should (equal (buffer-string) "")))
  (ltt--with-buffer text-mode "foo"
    (doom/delete-trailing-newlines)
    (should (equal (buffer-string) "foo")))
  (ltt--with-buffer text-mode "\n\n\n"
    (doom/delete-trailing-newlines)
    (should (equal (buffer-string) ""))))

(ert-deftest ltt/delete-trailing-newlines-preserves-point ()
  (ltt--with-buffer text-mode "fo|o\n\n\n"
    (doom/delete-trailing-newlines)
    (should (= (point) 3))))

(ert-deftest ltt/dos2unix-and-unix2dos ()
  (with-temp-buffer
    (doom/unix2dos)
    (should (eq (coding-system-eol-type buffer-file-coding-system) 1))
    (doom/dos2unix)
    (should (eq (coding-system-eol-type buffer-file-coding-system) 0))))

(ert-deftest ltt/toggle-indent-style ()
  (with-temp-buffer
    (setq indent-tabs-mode nil)
    (cl-letf (((symbol-function 'message) #'ignore))
      (doom/toggle-indent-style)
      (should indent-tabs-mode)
      (doom/toggle-indent-style)
      (should-not indent-tabs-mode))))

(ert-deftest ltt/toggle-indent-style-announces-new-style ()
  (with-temp-buffer
    (setq indent-tabs-mode nil)
    (let (msg)
      (cl-letf (((symbol-function 'message)
                 (lambda (fmt &rest args) (setq msg (apply #'format fmt args)))))
        (doom/toggle-indent-style))
      (should (equal msg "Indent style changed to tabs")))))

(ert-deftest ltt/retab-spaces-to-tabs-and-back ()
  (with-temp-buffer
    (setq tab-width 4)
    (insert "        x")
    (setq indent-tabs-mode t)
    (doom/retab nil)
    (should (equal (buffer-string) "\t\tx"))
    (setq indent-tabs-mode nil)
    (doom/retab nil)
    (should (equal (buffer-string) "        x"))))

(ert-deftest ltt/retab-prefix-arg-inverts-style ()
  (with-temp-buffer
    (setq tab-width 4 indent-tabs-mode t)
    (insert "\tx")
    (doom/retab t)
    (should (equal (buffer-string) "    x"))
    (should indent-tabs-mode)))

(ert-deftest ltt/retab-limited-to-region ()
  (with-temp-buffer
    (setq tab-width 4 indent-tabs-mode nil)
    (insert "\ta\n\tb")
    (doom/retab nil 1 3)
    (should (equal (buffer-string) "    a\n\tb"))))

(ert-deftest ltt/retab-empty-buffer ()
  (with-temp-buffer
    (setq indent-tabs-mode nil)
    (doom/retab nil)
    (should (equal (buffer-string) ""))))

;;; lib-text-tests.el ends here
