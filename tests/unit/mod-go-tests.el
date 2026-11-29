;;; mod-go-tests.el --- lang/go command building and test-name detection -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'project)

(defconst mgo--root
  (expand-file-name "../../" (file-name-directory (or load-file-name buffer-file-name))))

(load (expand-file-name "lisp/doom-lib.el" mgo--root) nil t)
(load (expand-file-name "modules/lang/go/autoload.el" mgo--root) nil t)

;; config.el only needs these two macros to load: record the keybinds, skip the package.
(defvar mgo--map-forms nil "The unevaluated arguments `map!' received from `+go-common-config'.")
(defmacro map! (&rest args) `(setq mgo--map-forms ',args))
(defmacro use-package! (&rest _) nil)
(load (expand-file-name "modules/lang/go/config.el" mgo--root) nil t)

(defvar mgo--calls nil "Commands passed to the stubbed `compile', newest first, as (CMD . DIR).")

(defconst mgo--generate-all-fmt "cd %s && go generate ./...")

(defmacro mgo--capturing (&rest body)
  "Run BODY with `compile' recording its command instead of running it."
  (declare (indent 0))
  `(let ((mgo--calls nil)
         (+go-test-last nil))
     (cl-letf (((symbol-function 'compile)
                (lambda (cmd &rest _) (push (cons cmd default-directory) mgo--calls))))
       ,@body)))

(defmacro mgo--with-go-buffer (file content &rest body)
  "Run BODY in a temp buffer visiting FILE (never read) holding CONTENT, point at the end."
  (declare (indent 2))
  `(with-temp-buffer
     (setq buffer-file-name ,file
           default-directory (file-name-directory ,file))
     (insert ,content)
     ,@body))

(defmacro mgo--with-tmpdir (var &rest body)
  "Run BODY with VAR bound to a fresh true-name temp dir (trailing slash), removed after."
  (declare (indent 1))
  `(let ((,var (file-name-as-directory (file-truename (make-temp-file "mgo" t)))))
     (unwind-protect (progn ,@body)
       (delete-directory ,var t))))

(defconst mgo--tests-src "package x

func TestAlpha(t *testing.T) {
}

func helper() {}

func (s *Suite) TestBeta(t *testing.T) {
}

func BenchmarkGamma(b *testing.B) {
}

func TestDelta_sub(t *testing.T) {
}
")

(defun mgo--last-cmd () (car (car mgo--calls)))

(ert-deftest mod-go/test-all-runs-verbose-go-test ()
  (mgo--capturing
    (let ((default-directory "/proj/"))
      (+go/test-all))
    (should (equal (mgo--last-cmd) "go test -test.v "))
    (should (equal +go-test-last "cd /proj/;go test -test.v "))))

(ert-deftest mod-go/test-nested-uses-recursive-pattern ()
  (mgo--capturing
    (+go/test-nested)
    (should (equal (mgo--last-cmd) "go test -test.v ./..."))))

(ert-deftest mod-go/bench-all-skips-tests ()
  (mgo--capturing
    (+go/bench-all)
    (should (equal (mgo--last-cmd) "go test -test.v -test.run=NONE -test.bench=\".*\""))))

(ert-deftest mod-go/rerun-without-history-runs-all ()
  (mgo--capturing
    (+go/test-rerun)
    (should (equal (mgo--last-cmd) "go test -test.v "))))

(ert-deftest mod-go/rerun-replays-last-command-verbatim ()
  (mgo--capturing
    (setq +go-test-last "cd /a/;go test -test.v ./pkg")
    (+go/test-rerun)
    (should (equal (mgo--last-cmd) "cd /a/;go test -test.v ./pkg"))))

(ert-deftest mod-go/rerun-quotes-directory-with-spaces ()
  ;; The remembered command goes through a shell, so a spaced directory must be quoted.
  :expected-result :failed
  (mgo--capturing
    (let ((default-directory "/my proj/"))
      (+go/test-all))
    (should (string-match-p (regexp-quote (shell-quote-argument "/my proj/")) +go-test-last))))

(ert-deftest mod-go/test-single-picks-test-above-point ()
  (mgo--capturing
    (mgo--with-go-buffer "/proj/a_test.go" mgo--tests-src
      (goto-char (point-min))
      (search-forward "helper")
      (+go/test-single))
    (should (equal (mgo--last-cmd) "go test -test.v -run='^\\QTestAlpha\\E$'"))))

(ert-deftest mod-go/test-single-handles-method-receivers ()
  (mgo--capturing
    (mgo--with-go-buffer "/proj/a_test.go" mgo--tests-src
      (goto-char (point-min))
      (search-forward "func BenchmarkGamma")
      (+go/test-single))
    (should (equal (mgo--last-cmd) "go test -test.v -run='^\\QTestBeta\\E$'"))))

(ert-deftest mod-go/test-single-keeps-underscores-and-restores-point ()
  (mgo--capturing
    (mgo--with-go-buffer "/proj/a_test.go" mgo--tests-src
      (let ((pos (point)))
        (+go/test-single)
        (should (= pos (point)))))
    (should (equal (mgo--last-cmd) "go test -test.v -run='^\\QTestDelta_sub\\E$'"))))

(ert-deftest mod-go/test-single-errors ()
  (mgo--capturing
    (with-temp-buffer
      (should-error (+go/test-single) :type 'user-error))
    (mgo--with-go-buffer "/proj/main.go" mgo--tests-src
      (should-error (+go/test-single) :type 'user-error))
    (mgo--with-go-buffer "/proj/a_test.go" "package x\nfunc helper() {}\n"
      (should-error (+go/test-single) :type 'user-error))
    (should-not mgo--calls)))

(ert-deftest mod-go/test-file-collects-every-test ()
  (mgo--capturing
    (mgo--with-go-buffer "/proj/a_test.go" mgo--tests-src
      (+go/test-file))
    (let ((cmd (mgo--last-cmd)))
      (should (string-match "\\`go test -test\\.v -run='\\^(\\(.*\\))\\$'\\'" cmd))
      (should (equal (sort (split-string (match-string 1 cmd) "|") #'string<)
                     '("TestAlpha" "TestBeta" "TestDelta_sub"))))))

(ert-deftest mod-go/test-file-errors ()
  (mgo--capturing
    (mgo--with-go-buffer "/proj/main.go" mgo--tests-src
      (should-error (+go/test-file) :type 'user-error))
    (mgo--with-go-buffer "/proj/a_test.go" "package x\n"
      (should-error (+go/test-file) :type 'user-error))
    (should-not mgo--calls)))

(ert-deftest mod-go/bench-single-picks-benchmark-above-point ()
  (mgo--capturing
    (mgo--with-go-buffer "/proj/a_test.go" mgo--tests-src
      (goto-char (point-min))
      (search-forward "func TestDelta_sub")
      (+go/bench-single))
    (should (equal (mgo--last-cmd)
                   "go test -test.v -test.run=NONE -test.bench='^\\QBenchmarkGamma\\E$'"))))

(ert-deftest mod-go/bench-single-outside-test-file-errors ()
  (mgo--capturing
    (mgo--with-go-buffer "/proj/main.go" mgo--tests-src
      (should-error (+go/bench-single)))
    (should-not mgo--calls)))

(ert-deftest mod-go/bench-single-in-non-file-buffer-is-user-error ()
  ;; Other commands reject non-file buffers with a user-error; this one dies in string-match.
  :expected-result :failed
  (mgo--capturing
    (with-temp-buffer
      (should-error (+go/bench-single) :type 'user-error))))

(ert-deftest mod-go/generate-file-targets-current-file ()
  (mgo--capturing
    (mgo--with-tmpdir dir
      (mgo--with-go-buffer (concat dir "gen.go") ""
        (+go/generate-file)
        (should (equal (mgo--last-cmd)
                       (format "cd %s && go generate gen.go" (shell-quote-argument dir))))))))

(ert-deftest mod-go/generate-file-needs-a-file ()
  (mgo--capturing
    (with-temp-buffer (should-error (+go/generate-file) :type 'user-error))))

(ert-deftest mod-go/generate-dir-quotes-directory ()
  (mgo--capturing
    (mgo--with-tmpdir base
      (let ((dir (file-name-as-directory (expand-file-name "with space" base))))
        (make-directory dir)
        (let ((default-directory dir))
          (+go/generate-dir)
          (should (equal (mgo--last-cmd)
                         (format mgo--generate-all-fmt (shell-quote-argument dir)))))))))

(ert-deftest mod-go/generate-missing-directory-errors ()
  (mgo--capturing
    (should-error (+go--generate "/nonexistent/mgo-dir/" "./...") :type 'user-error)
    (should-not mgo--calls)))

(ert-deftest mod-go/generate-all-uses-project-root ()
  (mgo--capturing
    (mgo--with-tmpdir root
      (let ((project-find-functions (list (lambda (_) (cons 'transient root))))
            (default-directory root))
        (+go/generate-all)
        (should (equal (mgo--last-cmd)
                       (format mgo--generate-all-fmt (shell-quote-argument root))))))))

(ert-deftest mod-go/generate-all-prefix-prompts-for-project ()
  (mgo--capturing
    (mgo--with-tmpdir root
      (let ((project-find-functions (list (lambda (_) (cons 'transient "/elsewhere/")))))
        (cl-letf (((symbol-function 'project-prompt-project-dir) (lambda () root)))
          (+go/generate-all '(4))
          (should (equal (mgo--last-cmd)
                         (format mgo--generate-all-fmt (shell-quote-argument root)))))))))

(ert-deftest mod-go/generate-all-without-project-or-choice-errors ()
  (mgo--capturing
    (let ((project-find-functions nil))
      (cl-letf (((symbol-function 'project-prompt-project-dir) (lambda () nil)))
        (should-error (+go/generate-all) :type 'user-error)))
    (should-not mgo--calls)))

(ert-deftest mod-go/common-config-starts-lsp-for-the-mode ()
  (let ((hook 'mgo-fake-mode-local-vars-hook))
    (set hook nil)
    (+go-common-config 'mgo-fake-mode)
    (should (equal (symbol-value hook) '(lsp!)))))

(ert-deftest mod-go/common-config-binds-only-defined-commands ()
  (let (cmds)
    (setq mgo--map-forms nil)
    (+go-common-config 'mgo-fake-mode)
    (cl-labels ((walk (x)
                  (cond ((and (eq (car-safe x) 'function) (symbolp (cadr x)))
                         (push (cadr x) cmds))
                        ((consp x) (walk (car x)) (walk (cdr x))))))
      (walk mgo--map-forms))
    (dolist (c '(+go/test-rerun +go/test-all +go/test-single +go/test-nested
                 +go/test-file +go/bench-single +go/bench-all
                 +go/generate-file +go/generate-dir +go/generate-all))
      (should (memq c cmds)))
    ;; Anything else (go-gen-test-*) comes from an external package; ours must exist.
    (dolist (c cmds)
      (when (string-prefix-p "+go/" (symbol-name c))
        (should (fboundp c))))))

;;; mod-go-tests.el ends here
