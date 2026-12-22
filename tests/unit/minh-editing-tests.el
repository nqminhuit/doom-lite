;;; minh-editing-tests.el --- ERT tests for minh editing helpers and mode fixes -*- lexical-binding: t; -*-

;; Covers autoload.el (open-lines, calc), utils/config.el (evil :w'), java/config.el
;; (xref import filter) and majormodes/config.el (containerfile faces).

(require 'ert)
(require 'cl-lib)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(load (expand-file-name "../config-dir.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)

(th-add-evil-to-load-path)

;; `utils/config.el' adds to this list, which core's loaddefs define in a real session.
(defvar doom-real-buffer-modes nil)

(defconst minh-editing--modules (expand-file-name "modules/minh/" (tcd-config-dir)))

(load (expand-file-name "utils/autoload.el" minh-editing--modules) nil t)
(load (expand-file-name "utils/config.el" minh-editing--modules) nil t)
(load (expand-file-name "java/config.el" minh-editing--modules) nil t)
(load (expand-file-name "majormodes/config.el" minh-editing--modules) nil t)

(defconst minh-editing--evil-p (require 'evil nil t))
(require 'xref)

(defconst minh-editing--lines "one\ntwo\nthree")

;;; m-open-lines

(defun minh-editing--open-lines (n regexp)
  "Run `m-open-lines' with N at the match of REGEXP in the three-line buffer.
Return the buffer text and the character after point."
  (with-temp-buffer
    (insert minh-editing--lines)
    (goto-char (point-min))
    (re-search-forward regexp)
    (goto-char (match-beginning 0))
    (m-open-lines n)
    (list (buffer-string) (char-after))))

(ert-deftest minh-open-lines/positive-n-opens-lines-below-and-keeps-point ()
  (should (equal (minh-editing--open-lines 2 "w") '("one\ntwo\n\n\nthree" ?w))))

(ert-deftest minh-open-lines/negative-n-opens-lines-above-and-keeps-point ()
  (should (equal (minh-editing--open-lines -2 "w") '("one\n\n\ntwo\nthree" ?w))))

(ert-deftest minh-open-lines/zero-n-changes-nothing ()
  (should (equal (minh-editing--open-lines 0 "w") '("one\ntwo\nthree" ?w))))

(ert-deftest minh-open-lines/negative-n-on-first-line-inserts-above-the-buffer ()
  (should (equal (minh-editing--open-lines -1 "one") '("\none\ntwo\nthree" ?o))))

(ert-deftest minh-open-lines/positive-n-on-last-line-appends-at-the-end ()
  (should (equal (minh-editing--open-lines 1 "three") '("one\ntwo\nthree\n" ?t))))

(ert-deftest minh-open-lines/negative-n-at-line-start-keeps-point-before-the-text ()
  (should (equal (minh-editing--open-lines -1 "two") '("one\n\ntwo\nthree" ?t))))

;;; m/quick-calc-region

(defun minh-editing--calc-whole-buffer (text)
  "Return the buffer text after `m/quick-calc-region' runs over all of TEXT."
  (with-temp-buffer
    (insert text)
    (m/quick-calc-region (point-min) (point-max))
    (buffer-string)))

(ert-deftest minh-calc/assignment-gets-its-result-appended ()
  (should (equal (minh-editing--calc-whole-buffer "total = 2+3") "total = 2+3 = 5")))

(ert-deftest minh-calc/assignment-replaces-its-old-result ()
  (should (equal (minh-editing--calc-whole-buffer "total = 2+3 = 9") "total = 2+3 = 5")))

(ert-deftest minh-calc/bare-expression-replaces-its-old-result ()
  (should (equal (minh-editing--calc-whole-buffer "2+3 = 9") "2+3 = 5")))

(ert-deftest minh-calc/indented-assignment-keeps-its-indent ()
  (should (equal (minh-editing--calc-whole-buffer "  x=4*2") "  x=4*2 = 8")))

(ert-deftest minh-calc/constant-name-is-evaluated-not-assigned ()
  (should (equal (minh-editing--calc-whole-buffer "pi = 3") "pi = pi")))

(ert-deftest minh-calc/incomplete-expression-is-a-user-error-and-leaves-the-buffer-alone ()
  (with-temp-buffer
    (insert "total = 2+")
    (should-error (m/quick-calc-region (point-min) (point-max)) :type 'user-error)
    (should (equal (buffer-string) "total = 2+"))))

(ert-deftest minh-calc/assignment-without-value-is-a-user-error-and-leaves-the-buffer-alone ()
  (with-temp-buffer
    (insert "total =")
    (should-error (m/quick-calc-region (point-min) (point-max)) :type 'user-error)
    (should (equal (buffer-string) "total ="))))

;;; m/evil-write-prevent-quote

(ert-deftest minh-evil-write/quote-file-becomes-nil-without-moving-the-bang ()
  (skip-unless minh-editing--evil-p)
  (let ((args (list 1 10 nil "'" t)))
    (should (equal (m/evil-write-prevent-quote args) '(1 10 nil nil t)))
    (should (equal args '(1 10 nil "'" t)))))

(ert-deftest minh-evil-write/other-file-names-are-left-alone ()
  (skip-unless minh-editing--evil-p)
  (should (equal (m/evil-write-prevent-quote (list 1 10 nil "file" t)) '(1 10 nil "file" t))))

(defmacro minh-editing--with-write-dir (dir &rest body)
  "Run BODY with DIR bound to a fresh temp directory, also the `default-directory'."
  (declare (indent 1))
  `(let* ((,dir (file-name-as-directory (make-temp-file "minh-editing-write" t)))
          (default-directory ,dir))
     (unwind-protect (progn ,@body)
       (delete-directory ,dir t))))

(defun minh-editing--evil-write-quoted (bang)
  "Run `evil-write' like `:w'' (BANG nil) or `:w!'' (BANG t) on a file in the write dir.
Return the file's contents and the names created in the directory."
  (minh-editing--with-write-dir dir
    (let ((file (expand-file-name "note.txt" dir)))
      (with-temp-file file (insert "original"))
      (with-current-buffer (find-file-noselect file)
        (unwind-protect
            (progn
              (erase-buffer)
              (insert "edited")
              (evil-write nil nil nil "'" bang)
              (list (with-temp-buffer (insert-file-contents file) (buffer-string))
                    (directory-files dir nil "\\`[^.]")))
          (set-buffer-modified-p nil)
          (kill-buffer))))))

(ert-deftest minh-evil-write/colon-w-quote-writes-the-visited-file-only ()
  (skip-unless minh-editing--evil-p)
  (should (equal (minh-editing--evil-write-quoted nil) '("edited\n" ("note.txt")))))

(ert-deftest minh-evil-write/colon-w-bang-quote-writes-the-visited-file-only ()
  (skip-unless minh-editing--evil-p)
  (should (equal (minh-editing--evil-write-quoted t) '("edited\n" ("note.txt")))))

;;; xref import filter

(defun minh-editing--xref-items (summaries)
  (mapcar (lambda (s) (xref-make s (xref-make-file-location "/p/Foo.java" 1 0))) summaries))

(defconst minh-editing--xref-summaries
  '("import com.foo.Bar;" "  import static a.B.c;" "Bar bar = new Bar();"
    "// import the data" "important()"))

(defun minh-editing--xref-fetcher (mode fetcher)
  "Return the fetcher `m/xref--show-xrefs-around' passes on, for FETCHER in MODE."
  (let (passed)
    (with-temp-buffer
      (setq major-mode mode)
      (m/xref--show-xrefs-around (lambda (f _alist) (setq passed f)) fetcher nil))
    passed))

(defun minh-editing--xref-shown (mode summaries)
  "Summaries shown for a fetch of SUMMARIES in MODE."
  (mapcar #'xref-item-summary
          (funcall (minh-editing--xref-fetcher
                    mode (lambda () (minh-editing--xref-items summaries))))))

(ert-deftest minh-xref/java-mode-drops-import-lines-only ()
  (should (equal (minh-editing--xref-shown 'java-mode minh-editing--xref-summaries)
                 '("Bar bar = new Bar();" "// import the data" "important()"))))

(ert-deftest minh-xref/java-ts-mode-drops-import-lines-only ()
  (should (equal (minh-editing--xref-shown 'java-ts-mode minh-editing--xref-summaries)
                 '("Bar bar = new Bar();" "// import the data" "important()"))))

(ert-deftest minh-xref/other-modes-keep-import-lines ()
  (should (equal (minh-editing--xref-shown 'text-mode minh-editing--xref-summaries)
                 minh-editing--xref-summaries)))

(ert-deftest minh-xref/passed-fetcher-refetches-on-each-call ()
  (let* ((results (list '("import a.B;" "Bar bar;") '("Foo f;" "import c.D;")))
         (fetch (minh-editing--xref-fetcher
                 'java-mode (lambda () (minh-editing--xref-items (pop results))))))
    (should (equal (mapcar #'xref-item-summary (funcall fetch)) '("Bar bar;")))
    (should (equal (mapcar #'xref-item-summary (funcall fetch)) '("Foo f;")))))

;;; containerfile faces

(defun minh-editing--containerfile-face (text needle)
  "Face of the first NEEDLE in a fontified `containerfile-mode' buffer holding TEXT."
  (with-temp-buffer
    (insert text)
    (containerfile-mode)
    (font-lock-mode 1)
    (font-lock-ensure)
    (goto-char (point-min))
    (search-forward needle)
    (get-text-property (match-beginning 0) 'face)))

(ert-deftest minh-containerfile/exec-form-brackets-get-punctuation-face ()
  (should (eq (minh-editing--containerfile-face "CMD [\"a\", \"b\"]" "[")
              'font-lock-punctuation-face)))

(ert-deftest minh-containerfile/exec-form-instruction-keeps-keyword-face ()
  (should (eq (minh-editing--containerfile-face "CMD [\"a\", \"b\"]" "CMD")
              'font-lock-keyword-face)))

(ert-deftest minh-containerfile/lowercase-run-brace-gets-punctuation-face ()
  (should (eq (minh-editing--containerfile-face "run echo {x}" "{")
              'font-lock-punctuation-face)))

(ert-deftest minh-containerfile/comment-line-keeps-comment-face ()
  (should (eq (minh-editing--containerfile-face "# note [x]" "[")
              'font-lock-comment-face)))

;;; minh-editing-tests.el ends here
