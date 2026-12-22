;;; lib-files-tests.el --- lisp/lib/files.el behavior -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'saveplace)
(require 'recentf)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(defconst lft--root th-root)

(th-load-core)
(load (expand-file-name "lisp/lib/process.el" lft--root) nil t)
;; Stand-ins for the module system, which is not needed to exercise cookies.
(unless (fboundp 'with-doom-module)
  (defmacro with-doom-module (_key &rest body) `(progn ,@body)))
(unless (fboundp 'doom-module-from-path)
  (defun doom-module-from-path (_path &optional _nocache) nil))
(load (expand-file-name "lisp/lib/files.el" lft--root) nil t)
(load (expand-file-name "lisp/lib/buffers.el" lft--root) nil t)

(defconst lft--text "hello\nworld\n")

(defvar lft--dir nil "Fresh temp dir of the running test.")

(defmacro lft--with-dir (&rest body)
  "Run BODY with `lft--dir' a fresh, symlink-resolved dir (with trailing slash) as cwd."
  (declare (indent 0))
  `(let* ((lft--dir (file-name-as-directory (file-truename (make-temp-file "lft" t))))
          (default-directory lft--dir))
     (unwind-protect (progn ,@body)
       (delete-directory lft--dir t))))

(defun lft--p (&rest rel) (apply #'file-name-concat lft--dir rel))

(defun lft--touch (rel &optional contents)
  "Create REL under `lft--dir' (and parents) with CONTENTS; return its path."
  (let ((f (lft--p rel)))
    (make-directory (file-name-directory f) t)
    (let ((coding-system-for-write 'utf-8))
      (write-region (or contents "") nil f nil :silent))
    f))

(defun lft--tree ()
  "Create a small tree under `lft--dir'.
  top.txt, a/mid.txt, a/b/deep.txt, a/b/c/bottom.txt"
  (dolist (f '("top.txt" "a/mid.txt" "a/b/deep.txt" "a/b/c/bottom.txt"))
    (lft--touch f)))

(defun lft--rel (files)
  (sort (mapcar (lambda (f) (file-relative-name f lft--dir)) files) #'string<))

(defmacro lft--unless-root (&rest body)
  `(progn (when (zerop (user-uid)) (ert-skip "root ignores file modes")) ,@body))

;;; doom-path

(ert-deftest lft-path-joins-and-expands ()
  (should (equal (doom-path "/a" "b" "c.el") "/a/b/c.el"))
  (should (equal (doom-path "/a/b/" "../c") "/a/c")))

(ert-deftest lft-path-single-segment-is-expanded ()
  (let ((default-directory "/base/"))
    (should (equal (doom-path "x") "/base/x"))
    (should (equal (doom-path "/abs/./y") "/abs/y"))))

(ert-deftest lft-path-ignores-nil-and-empty-segments ()
  (should (equal (doom-path "/a" nil "b") "/a/b"))
  (should (equal (doom-path "/a" "" "b") "/a/b")))

(ert-deftest lft-path-no-segments-errors ()
  (should-error (doom-path)))

(ert-deftest lft-path-tilde-uses-home ()
  (let ((process-environment (cons "HOME=/fake/home" process-environment)))
    (should (equal (doom-path "~" "x") "/fake/home/x"))))

;;; doom-glob

(ert-deftest lft-glob-matches-and-is-relative-to-cwd ()
  (lft--with-dir
    (lft--touch "x.el") (lft--touch "y.el") (lft--touch "z.txt")
    (should (equal (sort (doom-glob "*.el") #'string<) '("x.el" "y.el")))))

(ert-deftest lft-glob-absolute-segments-give-absolute-results ()
  (lft--with-dir
    (lft--touch "x.el")
    (should (equal (doom-glob lft--dir "*.el") (list (lft--p "x.el"))))))

(ert-deftest lft-glob-no-match-is-nil ()
  (lft--with-dir
    (should-not (doom-glob "*.nothing"))))

(ert-deftest lft-glob-trailing-slash-returns-only-directories ()
  (lft--with-dir
    (lft--touch "d1/f") (lft--touch "d2/f") (lft--touch "plain")
    (should (equal (sort (doom-glob "*/") #'string<) '("d1" "d2")))))

(ert-deftest lft-glob-is-case-sensitive ()
  (lft--with-dir
    (lft--touch "Readme.md")
    (let ((case-fold-search t))
      (should-not (doom-glob "readme.md"))
      (should (doom-glob "Readme.md")))))

;;; doom-files-in

(ert-deftest lft-files-in-lists-files-recursively ()
  (lft--with-dir
    (lft--tree)
    (should (equal (lft--rel (doom-files-in lft--dir))
                   '("a/b/c/bottom.txt" "a/b/deep.txt" "a/mid.txt" "top.txt")))))

(ert-deftest lft-files-in-type-dirs ()
  (lft--with-dir
    (lft--tree)
    (should (equal (lft--rel (doom-files-in lft--dir :type 'dirs))
                   '("a" "a/b" "a/b/c")))))

(ert-deftest lft-files-in-type-t-includes-both ()
  (lft--with-dir
    (lft--tree)
    (should (equal (lft--rel (doom-files-in lft--dir :type t))
                   '("a" "a/b" "a/b/c" "a/b/c/bottom.txt" "a/b/deep.txt" "a/mid.txt" "top.txt")))))

(ert-deftest lft-files-in-depth-limits-recursion ()
  (lft--with-dir
    (lft--tree)
    (should (equal (lft--rel (doom-files-in lft--dir :depth 0)) '("top.txt")))
    (should (equal (lft--rel (doom-files-in lft--dir :depth 1))
                   '("a/mid.txt" "top.txt")))))

(ert-deftest lft-files-in-mindepth-skips-shallow-entries ()
  (lft--with-dir
    (lft--tree)
    (should (equal (lft--rel (doom-files-in lft--dir :mindepth 2))
                   '("a/b/c/bottom.txt" "a/b/deep.txt")))))

(ert-deftest lft-files-in-match-regexp ()
  (lft--with-dir
    (lft--tree)
    (should (equal (lft--rel (doom-files-in lft--dir :match "deep\\.txt\\'"))
                   '("a/b/deep.txt")))))

(ert-deftest lft-files-in-default-match-skips-dotfiles ()
  (lft--with-dir
    (lft--touch "shown.txt") (lft--touch ".hidden")
    (should (equal (lft--rel (doom-files-in lft--dir)) '("shown.txt")))))

(ert-deftest lft-files-in-default-match-skips-underscore-files ()
  (lft--with-dir
    (lft--touch "shown.txt") (lft--touch "_private")
    (should (equal (lft--rel (doom-files-in lft--dir)) '("shown.txt")))))

(ert-deftest lft-files-in-default-match-keeps-one-char-names ()
  (lft--with-dir
    (lft--touch "x")
    (should (equal (lft--rel (doom-files-in lft--dir)) '("x")))))

(ert-deftest lft-files-in-filter-excludes-entries ()
  (lft--with-dir
    (lft--tree)
    (should (equal (lft--rel (doom-files-in lft--dir
                                            :filter (lambda (f) (string-match-p "/b/" f))))
                   '("a/mid.txt" "top.txt")))))

(ert-deftest lft-files-in-map-transforms-results ()
  (lft--with-dir
    (lft--tree)
    (should (equal (sort (doom-files-in lft--dir :depth 0 :map #'file-name-nondirectory)
                         #'string<)
                   '("top.txt")))))

(ert-deftest lft-files-in-relative-to ()
  (lft--with-dir
    (lft--tree)
    (should (equal (sort (doom-files-in lft--dir :full nil :relative-to lft--dir) #'string<)
                   '("a/b/c/bottom.txt" "a/b/deep.txt" "a/mid.txt" "top.txt")))
    (should (equal (sort (doom-files-in (lft--p "a") :relative-to (lft--p "a/b")) #'string<)
                   '("../mid.txt" "c/bottom.txt" "deep.txt")))))

(ert-deftest lft-files-in-full-nil-is-relative-to-cwd ()
  (lft--with-dir
    (lft--tree)
    (should (equal (sort (doom-files-in "a" :full nil :depth 0) #'string<) '("a/mid.txt")))))

(ert-deftest lft-files-in-accepts-multiple-paths ()
  (lft--with-dir
    (lft--tree)
    (should (equal (lft--rel (doom-files-in (list (lft--p "a/b") (lft--p "a/b/c"))
                                            :depth 0))
                   '("a/b/c/bottom.txt" "a/b/deep.txt")))))

(ert-deftest lft-files-in-missing-or-empty-dir-is-nil ()
  (lft--with-dir
    (make-directory (lft--p "empty"))
    (should-not (doom-files-in (lft--p "empty")))
    (should-not (doom-files-in (lft--p "nope")))
    (should-not (doom-files-in nil))))

(ert-deftest lft-files-in-trailing-slash-path ()
  (lft--with-dir
    (lft--tree)
    (should (equal (lft--rel (doom-files-in (lft--p "a/") :depth 0)) '("a/mid.txt")))))

(ert-deftest lft-files-in-follow-symlinks-controls-linked-dirs ()
  (lft--with-dir
    (lft--touch "real/inner.txt")
    (make-symbolic-link (lft--p "real") (lft--p "link"))
    (should (member "link" (lft--rel (doom-files-in lft--dir :type 'dirs))))
    (should-not (member "link" (lft--rel (doom-files-in lft--dir :type 'dirs
                                                        :follow-symlinks nil))))
    (should (member "real" (lft--rel (doom-files-in lft--dir :type 'dirs
                                                    :follow-symlinks nil))))))

;;; doom-file-cookie / doom-file-cookie-p

(ert-deftest lft-cookie-reads-quoted-form ()
  (lft--with-dir
    (let ((f (lft--touch "c.el" ";;;###if (> 2 1)\n(code)\n")))
      (should (equal (doom-file-cookie f) '(> 2 1))))))

(ert-deftest lft-cookie-default-cookie-is-if-and-custom-cookie-works ()
  (lft--with-dir
    (let ((f (lft--touch "c.el" ";;;###if a\n;;;###when b\n")))
      (should (equal (doom-file-cookie f) 'a))
      (should (equal (doom-file-cookie f "when") 'b)))))

(ert-deftest lft-cookie-missing-returns-null-value ()
  (lft--with-dir
    (let ((f (lft--touch "c.el" "(just code)\n")))
      (should-not (doom-file-cookie f))
      (should (eq (doom-file-cookie f nil 'none) 'none))
      (should (eq (doom-file-cookie f "other" 'none) 'none)))))

(ert-deftest lft-cookie-without-form-is-t ()
  (lft--with-dir
    (let ((f (lft--touch "c.el" ";;;###if\n(code)\n")))
      (should (eq (doom-file-cookie f) t)))))

(ert-deftest lft-cookie-must-be-in-first-256-bytes ()
  (lft--with-dir
    (let ((f (lft--touch "c.el" (concat (make-string 300 ?\s) "\n;;;###if late\n"))))
      (should (eq (doom-file-cookie f nil 'none) 'none)))))

(ert-deftest lft-cookie-must-start-a-line ()
  (lft--with-dir
    (let ((f (lft--touch "c.el" "x ;;;###if inline\n")))
      (should (eq (doom-file-cookie f nil 'none) 'none)))))

(ert-deftest lft-cookie-missing-file-signals-file-missing ()
  (lft--with-dir
    (should (eq (condition-case nil (doom-file-cookie (lft--p "nope.el"))
                  (file-missing 'missing))
                'missing))))

(ert-deftest lft-cookie-unreadable-file-errors ()
  (lft--unless-root
   (lft--with-dir
     (let ((f (lft--touch "c.el" ";;;###if t\n")))
       (set-file-modes f #o000)
       (should-error (doom-file-cookie f))))))

(ert-deftest lft-cookie-p-evaluates-form ()
  (lft--with-dir
    (let ((f (lft--touch "c.el" ";;;###if (+ 1 2)\n")))
      (should (eql (doom-file-cookie-p f) 3)))))

(ert-deftest lft-cookie-p-sees-load-file-name ()
  (lft--with-dir
    (let ((f (lft--touch "c.el" ";;;###if load-file-name\n")))
      (should (equal (doom-file-cookie-p f) f)))))

(ert-deftest lft-cookie-p-returns-null-value-without-cookie ()
  (lft--with-dir
    (let ((f (lft--touch "c.el" "(code)\n")))
      (should-not (doom-file-cookie-p f))
      (should (eq (doom-file-cookie-p f nil 'none) 'none)))))

(ert-deftest lft-cookie-p-propagates-missing-file ()
  (lft--with-dir
    (should (eq (condition-case nil (doom-file-cookie-p (lft--p "nope.el"))
                  (file-missing 'missing))
                'missing))))

;;; file-exists-p!

(ert-deftest lft-file-exists-p-single-file ()
  (lft--with-dir
    (lft--touch "a.txt")
    (should (equal (file-exists-p! "a.txt" lft--dir) (lft--p "a.txt")))
    (should-not (file-exists-p! "b.txt" lft--dir))))

(ert-deftest lft-file-exists-p-defaults-to-default-directory ()
  (lft--with-dir
    (lft--touch "a.txt")
    (should (equal (file-exists-p! "a.txt") (lft--p "a.txt")))))

(ert-deftest lft-file-exists-p-and-needs-all-and-returns-last ()
  (lft--with-dir
    (lft--touch "a") (lft--touch "b")
    (should (equal (file-exists-p! (and "a" "b") lft--dir) (lft--p "b")))
    (should-not (file-exists-p! (and "a" "missing") lft--dir))))

(ert-deftest lft-file-exists-p-or-returns-first-hit ()
  (lft--with-dir
    (lft--touch "b") (lft--touch "c")
    (should (equal (file-exists-p! (or "missing" "b" "c") lft--dir) (lft--p "b")))
    (should-not (file-exists-p! (or "x" "y") lft--dir))))

(ert-deftest lft-file-exists-p-nested-and-or ()
  (lft--with-dir
    (lft--touch "a") (lft--touch "c")
    (should (equal (file-exists-p! (or (and "a" "b") "c") lft--dir) (lft--p "c")))
    (should (equal (file-exists-p! (and "a" (or "b" "c")) lft--dir) (lft--p "c")))))

(ert-deftest lft-file-exists-p-evaluates-non-string-forms ()
  (lft--with-dir
    (lft--touch "a")
    (let ((name "a"))
      (should (equal (file-exists-p! name lft--dir) (lft--p "a"))))
    (should-not (file-exists-p! nil lft--dir))))

(ert-deftest lft-file-exists-p-directory-is-a-hit ()
  (lft--with-dir
    (make-directory (lft--p "sub"))
    (should (equal (file-exists-p! "sub" lft--dir) (lft--p "sub")))))

(ert-deftest lft-files-build-checks-shape ()
  (should (eq (car (doom-files--build-checks '(or "a" (and "b" "c")))) 'or))
  (should (eq (car (nth 2 (doom-files--build-checks '(or "a" (and "b" "c"))))) 'and))
  (should (eq (car (doom-files--build-checks "a")) 'let)))

;;; doom-file-size / doom-directory-size

(ert-deftest lft-file-size-in-bytes ()
  (lft--with-dir
    (lft--touch "f" "12345")
    (should (= (doom-file-size (lft--p "f")) 5))
    (should (= (doom-file-size "f" lft--dir) 5))
    (should (= (doom-file-size "f") 5))
    (lft--touch "empty")
    (should (= (doom-file-size "empty") 0))))

(ert-deftest lft-file-size-counts-bytes-not-chars ()
  (lft--with-dir
    (lft--touch "u" "é")
    (should (= (doom-file-size "u") 2))))

(ert-deftest lft-file-size-missing-file-errors ()
  (lft--with-dir
    (should-error (doom-file-size "nope"))
    (should-error (doom-file-size "nope" lft--dir))))

(ert-deftest lft-file-size-unreadable-file-errors ()
  (lft--unless-root
   (lft--with-dir
     (let ((f (lft--touch "f" "x")))
       (set-file-modes f #o000)
       (should-error (doom-file-size f))))))

(ert-deftest lft-file-size-follows-symlinks ()
  (lft--with-dir
    (lft--touch "real" "123")
    (make-symbolic-link (lft--p "real") (lft--p "link"))
    (should (= (doom-file-size "link") 3))))

(ert-deftest lft-directory-size-reports-kilobytes ()
  (lft--with-dir
    (unless (executable-find "du") (ert-skip "du missing"))
    (lft--touch "f" (make-string 4096 ?x))
    (lft--touch "sub/g" (make-string 4096 ?y))
    ;; `du' also counts the directory entries, so only bound it from below.
    (should (>= (doom-directory-size lft--dir) 8.0))
    (should (floatp (doom-directory-size lft--dir)))))

(ert-deftest lft-directory-size-missing-dir-errors ()
  (lft--with-dir
    (should-error (doom-directory-size (lft--p "nope")))
    (lft--touch "file")
    (should-error (doom-directory-size (lft--p "file")))))

(ert-deftest lft-directory-size-fallback-without-du ()
  (lft--with-dir
    (lft--touch "f" (make-string 2048 ?x))
    (lft--touch "sub/deeper/g" (make-string 2048 ?y))
    (cl-letf (((symbol-function 'executable-find) (lambda (&rest _) nil)))
      (should (= (doom-directory-size lft--dir) 4.0)))))

;;; doom-file-read

(ert-deftest lft-read-returns-contents ()
  (lft--with-dir
    (let ((f (lft--touch "f" lft--text)))
      (should (equal (doom-file-read f) lft--text))
      (should (equal (doom-file-read "f") lft--text)))))

(ert-deftest lft-read-empty-file ()
  (lft--with-dir
    (should (equal (doom-file-read (lft--touch "e")) ""))))

(ert-deftest lft-read-decodes-utf-8 ()
  (lft--with-dir
    (let ((f (lft--touch "f" "héllo")))
      (should (equal (doom-file-read f) "héllo"))
      (should (= (length (doom-file-read f)) 5)))))

(ert-deftest lft-read-nil-coding-is-binary ()
  (lft--with-dir
    (let ((f (lft--touch "f" "é")))
      (let ((coding-system-for-read nil))
        (should (equal (doom-file-read f :coding 'binary) "\303\251"))))))

(ert-deftest lft-read-beg-end-region ()
  (lft--with-dir
    (let ((f (lft--touch "f" "0123456789")))
      (should (equal (doom-file-read f :beg 2 :end 5) "234"))
      (should (equal (doom-file-read f :beg 7) "789"))
      (should (equal (doom-file-read f :end 3) "012")))))

(ert-deftest lft-read-by-function ()
  (lft--with-dir
    (let ((f (lft--touch "f" lft--text)))
      (should (equal (doom-file-read f :by (lambda () (count-lines (point-min) (point-max))))
                     2)))))

(ert-deftest lft-read-by-read-first-form ()
  (lft--with-dir
    (let ((f (lft--touch "f" "(a b) c")))
      (should (equal (doom-file-read f :by 'read) '(a b))))))

(ert-deftest lft-read-by-read-on-empty-file-is-nil ()
  (lft--with-dir
    (should-not (doom-file-read (lft--touch "e") :by 'read))
    (should-not (doom-file-read (lft--touch "e2" "  \n") :by 'read))))

(ert-deftest lft-read-by-read-star-all-forms ()
  (lft--with-dir
    (let ((f (lft--touch "f" "(a) b \"c\" 4")))
      (should (equal (doom-file-read f :by 'read*) '((a) b "c" 4)))
      (should-not (doom-file-read (lft--touch "e") :by 'read*)))))

(ert-deftest lft-read-by-read-n-forms ()
  (lft--with-dir
    (let ((f (lft--touch "f" "a b c")))
      (should (equal (doom-file-read f :by '(read . 2)) '(a b)))
      (should (equal (doom-file-read f :by '(read . 0)) nil))
      ;; Asking for more than exists returns what is there.
      (should (equal (doom-file-read f :by '(read . 9)) '(a b c))))))

(ert-deftest lft-read-by-insert-inserts-into-caller-buffer ()
  (lft--with-dir
    (let ((f (lft--touch "f" "XYZ")))
      (with-temp-buffer
        (insert "[")
        (should (eq (doom-file-read f :by 'insert) t))
        (should (equal (buffer-string) "[XYZ"))))))

(ert-deftest lft-read-missing-file ()
  (lft--with-dir
    (should-error (doom-file-read (lft--p "nope")))
    (should-not (doom-file-read (lft--p "nope") :noerror t))))

(ert-deftest lft-read-noerror-still-errors-on-unreadable ()
  (lft--unless-root
   (lft--with-dir
     (let ((f (lft--touch "f" "x")))
       (set-file-modes f #o000)
       (should-error (doom-file-read f :noerror t))))))

(ert-deftest lft-read-leaves-caller-buffer-and-cwd-untouched ()
  (lft--with-dir
    (let ((f (lft--touch "f" "x")))
      (with-temp-buffer
        (insert "keep")
        (doom-file-read f)
        (should (equal (buffer-string) "keep"))))))

;;; doom-file-write

(ert-deftest lft-write-string-adds-trailing-newline ()
  (lft--with-dir
    (let ((f (lft--p "w")))
      (should (equal (doom-file-write f "hi") f))
      (should (equal (doom-file-read f) "hi\n")))))

(ert-deftest lft-write-string-with-newline-is-verbatim ()
  (lft--with-dir
    (let ((f (lft--p "w")))
      (doom-file-write f "hi\n")
      (should (equal (doom-file-read f) "hi\n")))))

(ert-deftest lft-write-list-of-strings-and-forms ()
  (lft--with-dir
    (let ((f (lft--p "w")))
      (doom-file-write f '("line" (a "b") 42))
      (should (equal (doom-file-read f) "line\n(a \"b\")42")))))

(ert-deftest lft-write-each-string-in-list-ends-with-newline ()
  (lft--with-dir
    (let ((f (lft--p "w")))
      (doom-file-write f '("a" "b" "c"))
      (should (equal (doom-file-read f) "a\nb\nc\n")))))

(ert-deftest lft-write-forms-round-trip-via-read ()
  (lft--with-dir
    (let ((f (lft--p "w")) (forms '((setq a 1) ("multi\nline" 'q))))
      (doom-file-write f forms)
      (should (equal (doom-file-read f :by 'read*) forms)))))

(ert-deftest lft-write-escapes-newlines-in-printed-forms ()
  (lft--with-dir
    (let ((f (lft--p "w")))
      (doom-file-write f '(("a\nb")))
      (should (equal (doom-file-read f) "(\"a\\nb\")")))))

(ert-deftest lft-write-nil-contents-creates-empty-file ()
  (lft--with-dir
    (let ((f (lft--p "w")))
      (doom-file-write f nil)
      (should (file-exists-p f))
      (should (= (doom-file-size f) 0)))))

(ert-deftest lft-write-overwrites-by-default ()
  (lft--with-dir
    (let ((f (lft--touch "w" "old old old")))
      (doom-file-write f "new")
      (should (equal (doom-file-read f) "new\n")))))

(ert-deftest lft-write-append ()
  (lft--with-dir
    (let ((f (lft--p "w")))
      (doom-file-write f "one")
      (doom-file-write f "two" :append t)
      (should (equal (doom-file-read f) "one\ntwo\n")))))

(ert-deftest lft-write-creates-missing-parents ()
  (lft--with-dir
    (let ((f (lft--p "x/y/z/w")))
      (doom-file-write f "deep")
      (should (equal (doom-file-read f) "deep\n")))))

(ert-deftest lft-write-mkdir-nil-fails-for-missing-parents ()
  (lft--with-dir
    (should-error (doom-file-write (lft--p "nodir/w") "x" :mkdir nil))
    (should-not (file-exists-p (lft--p "nodir")))))

(ert-deftest lft-write-relative-path-uses-cwd ()
  (lft--with-dir
    (should (equal (doom-file-write "rel" "x") (lft--p "rel")))
    (should (file-exists-p (lft--p "rel")))))

(ert-deftest lft-write-file-mode ()
  (lft--unless-root
   (lft--with-dir
     (let ((f (lft--p "m")))
       (doom-file-write f "x" :mode #o600)
       (should (= (file-modes f) #o600))))))

(ert-deftest lft-write-mode-restores-default-file-modes ()
  (lft--with-dir
    (let ((before (default-file-modes)))
      (doom-file-write (lft--p "m") "x" :mode #o600)
      (should (= (default-file-modes) before)))))

(ert-deftest lft-write-cons-mode-sets-directory-mode ()
  (lft--unless-root
   (lft--with-dir
     (let ((f (lft--p "newdir/m")))
       (doom-file-write f "x" :mode '(#o600 . #o700))
       (should (= (file-modes f) #o600))
       (should (= (file-modes (lft--p "newdir")) #o700))))))

(ert-deftest lft-write-inserts-buffer-contents ()
  (lft--with-dir
    (let ((f (lft--p "w")))
      (with-temp-buffer
        (insert "from buffer")
        (doom-file-write f (list (current-buffer))))
      (should (equal (doom-file-read f) "from buffer")))))

(ert-deftest lft-write-coding-utf-8-and-binary ()
  (lft--with-dir
    (let ((f (lft--p "w")))
      (doom-file-write f "é\n")
      (should (= (doom-file-size f) 3))
      ;; Binary writes the single Latin-1 byte, not the UTF-8 pair.
      (doom-file-write f "é\n" :coding nil)
      (should (= (doom-file-size f) 2)))))

(ert-deftest lft-write-custom-insertfn-and-printfn ()
  (lft--with-dir
    (let ((f (lft--p "w")))
      (doom-file-write f '("a" (b))
                       :insertfn (lambda (s) (insert (upcase s)))
                       :printfn (lambda (x) (princ (format "<%S>" x))))
      (should (equal (doom-file-read f) "A\n<(b)>")))))

;;; with-file-contents!

(ert-deftest lft-with-file-contents-binds-temp-buffer-at-bob ()
  (lft--with-dir
    (let ((f (lft--touch "f" "alpha beta")))
      (should (equal (with-file-contents! f (list (point) (buffer-string)))
                     '(1 "alpha beta")))
      (should (equal (with-file-contents! f (re-search-forward "b[a-z]+" nil t)
                                          (match-string 0))
                     "beta")))))

(ert-deftest lft-with-file-contents-does-not-touch-current-buffer ()
  (lft--with-dir
    (let ((f (lft--touch "f" "x")))
      (with-temp-buffer
        (insert "orig")
        (with-file-contents! f (ignore))
        (should (equal (buffer-string) "orig"))))))

(ert-deftest lft-with-file-contents-missing-file-errors ()
  (lft--with-dir
    (should-error (with-file-contents! (lft--p "nope") (buffer-string)))))

(ert-deftest lft-with-file-contents-decodes-utf-8 ()
  (lft--with-dir
    (let ((f (lft--touch "f" "é")))
      (should (equal (with-file-contents! f (buffer-string)) "é")))))

;;; doom-files--update-refs

(ert-deftest lft-update-refs-tolerates-missing-files ()
  (lft--with-dir
    (let ((recentf-mode nil) (save-place-mode nil))
      (should-not (doom-files--update-refs (lft--p "gone") (lft--p "gone2"))))))

(ert-deftest lft-update-refs-drops-only-unreadable-files-from-recentf ()
  (lft--with-dir
    (let ((recentf-mode t) removed
          (save-place-mode nil)
          (here (lft--touch "here")))
      (cl-letf (((symbol-function 'recentf-remove-if-non-kept)
                 (lambda (f) (push f removed))))
        (doom-files--update-refs here (lft--p "gone")))
      (should (equal removed (list (lft--p "gone")))))))

(ert-deftest lft-update-refs-forgets-unreadable-places ()
  (lft--with-dir
    (let ((recentf-mode nil) (save-place-mode t) forgot)
      (cl-letf (((symbol-function 'save-place-forget-unreadable-files)
                 (lambda () (setq forgot t))))
        (doom-files--update-refs (lft--p "gone")))
      (should forgot))))

(ert-deftest lft-update-refs-refreshes-vc-state-of-visited-file ()
  (require 'vc)
  (lft--with-dir
    (let ((f (lft--touch "v")) (recentf-mode nil) (save-place-mode nil) cleared)
      (cl-letf (((symbol-function 'vc-file-clearprops) (lambda (file) (push file cleared)))
                ((symbol-function 'vc-refresh-state) #'ignore))
        (let ((buf (find-file-noselect f)))
          (unwind-protect (doom-files--update-refs f)
            (kill-buffer buf))))
      (should (member f cleared)))))

;;; doom/delete-this-file

(defmacro lft--visiting (file &rest body)
  "Run BODY in a temp buffer visiting FILE, with window fixup stubbed out."
  (declare (indent 1))
  `(with-temp-buffer
     (setq buffer-file-name ,file)
     (cl-letf (((symbol-function 'doom/kill-this-buffer-in-all-windows) #'ignore))
       ,@body)))

(ert-deftest lft-delete-this-file-deletes-with-force ()
  (lft--with-dir
    (let ((f (lft--touch "d")))
      (lft--visiting f
        (should (eq (doom/delete-this-file nil t) t)))
      (should-not (file-exists-p f)))))

(ert-deftest lft-delete-this-file-explicit-path ()
  (lft--with-dir
    (let ((f (lft--touch "d")))
      (with-temp-buffer
        (cl-letf (((symbol-function 'doom/kill-this-buffer-in-all-windows) #'ignore))
          (doom/delete-this-file f t)))
      (should-not (file-exists-p f)))))

(ert-deftest lft-delete-this-file-asks-and-aborts-on-no ()
  (lft--with-dir
    (let ((f (lft--touch "d")) asked)
      (lft--visiting f
        (cl-letf (((symbol-function 'y-or-n-p) (lambda (p) (setq asked p) nil)))
          (should-error (doom/delete-this-file) :type 'user-error)))
      (should (string-match-p "Really delete" asked))
      (should (file-exists-p f)))))

(ert-deftest lft-delete-this-file-asks-and-deletes-on-yes ()
  (lft--with-dir
    (let ((f (lft--touch "d")))
      (lft--visiting f
        (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) t)))
          (doom/delete-this-file)))
      (should-not (file-exists-p f)))))

(ert-deftest lft-delete-this-file-without-file-is-user-error ()
  (with-temp-buffer
    (should-error (doom/delete-this-file nil t) :type 'user-error)))

(ert-deftest lft-delete-this-file-missing-file-errors-and-keeps-going ()
  (lft--with-dir
    (let ((err (should-error (doom/delete-this-file (lft--p "gone") t))))
      (should (string-match-p "doesn.t exist" (cadr err))))))

(ert-deftest lft-delete-this-file-uses-the-base-buffer-file ()
  (lft--with-dir
    (let ((f (lft--touch "d")))
      (lft--visiting f
        (let ((indirect (make-indirect-buffer (current-buffer) " lft-indirect")))
          (unwind-protect
              (with-current-buffer indirect (doom/delete-this-file nil t))
            (kill-buffer indirect))))
      (should-not (file-exists-p f)))))

(defmacro lft--real-buffers (&rest body)
  "Run BODY with real buffers and windows; kill any buffer BODY opened."
  (declare (indent 0))
  `(let ((bufs (buffer-list)))
     (unwind-protect (save-window-excursion ,@body)
       (dolist (b (buffer-list))
         (unless (memq b bufs)
           (when (buffer-live-p b)
             (with-current-buffer b (set-buffer-modified-p nil))
             (kill-buffer b)))))))

(ert-deftest lft-delete-this-file-other-path-keeps-current-buffer ()
  (lft--with-dir
    (let ((work (lft--touch "work" "w")) (other (lft--touch "other" "o")))
      (lft--real-buffers
        (let ((wbuf (find-file-noselect work)))
          (with-current-buffer wbuf
            (goto-char (point-max))
            (insert "unsaved")
            (doom/delete-this-file other t))
          (should-not (file-exists-p other))
          (should (buffer-live-p wbuf))
          (should (buffer-modified-p wbuf))
          (should (equal (with-current-buffer wbuf (buffer-string)) "wunsaved")))))))

(ert-deftest lft-delete-this-file-other-path-kills-its-buffer ()
  (lft--with-dir
    (let ((work (lft--touch "work" "w")) (other (lft--touch "other" "o")))
      (lft--real-buffers
        (let ((wbuf (find-file-noselect work))
              (obuf (find-file-noselect other)))
          (with-current-buffer wbuf
            (doom/delete-this-file other t))
          (should-not (buffer-live-p obuf))
          (should (buffer-live-p wbuf)))))))

(ert-deftest lft-delete-this-file-own-file-kills-its-buffer ()
  (lft--with-dir
    (let ((f (lft--touch "d" "x")))
      (lft--real-buffers
        (let ((buf (find-file-noselect f)))
          (with-current-buffer buf
            (doom/delete-this-file nil t))
          (should-not (file-exists-p f))
          (should-not (buffer-live-p buf)))))))

(ert-deftest lft-delete-this-file-symlink-keeps-target-buffer ()
  (lft--with-dir
    (let* ((target (lft--touch "target" "t"))
           (link (lft--p "link")))
      (make-symbolic-link target link)
      (lft--real-buffers
        (let ((tbuf (find-file-noselect target)))
          (with-current-buffer tbuf
            (goto-char (point-max))
            (insert "edit")
            (doom/delete-this-file link t))
          (should-not (file-exists-p link))
          (should (file-exists-p target))
          (should (buffer-live-p tbuf))
          (should (buffer-modified-p tbuf))
          (should (equal (with-current-buffer tbuf (buffer-string)) "tedit")))))))

;;; doom/copy-this-file / doom/move-this-file

(defmacro lft--visiting-real (file &rest body)
  "Run BODY in a temp buffer visiting FILE, killing any buffer BODY opened."
  (declare (indent 1))
  `(let ((bufs (buffer-list)))
     (unwind-protect (with-temp-buffer (setq buffer-file-name ,file) ,@body)
       (dolist (b (buffer-list))
         (unless (memq b bufs) (with-current-buffer b (set-buffer-modified-p nil)) (kill-buffer b))))))

(ert-deftest lft-copy-this-file-copies-and-visits-copy ()
  (lft--with-dir
    (let ((src (lft--touch "src" "data")) (dst (lft--p "out/sub/dst")))
      (lft--visiting-real src
        (doom/copy-this-file dst)
        (should (equal buffer-file-name dst))
        (should (equal (buffer-file-name (current-buffer)) dst)))
      (should (equal (doom-file-read src) "data"))
      (should (equal (doom-file-read dst) "data")))))

(ert-deftest lft-copy-this-file-force-overwrites ()
  (lft--with-dir
    (let ((src (lft--touch "src" "new")) (dst (lft--touch "dst" "old")))
      (lft--visiting-real src
        (doom/copy-this-file dst t))
      (should (equal (doom-file-read dst) "new")))))

(ert-deftest lft-copy-this-file-into-directory-visits-copy ()
  (lft--with-dir
    (let ((src (lft--touch "src.txt" "data")))
      (make-directory (lft--p "dest"))
      (lft--visiting-real src
        (doom/copy-this-file (lft--p "dest/"))
        (should (equal (buffer-file-name (current-buffer)) (lft--p "dest/src.txt"))))
      (should (equal (doom-file-read (lft--p "dest/src.txt")) "data")))))

(ert-deftest lft-copy-this-file-requires-visited-existing-file ()
  (lft--with-dir
    (with-temp-buffer
      (should-error (doom/copy-this-file (lft--p "x")) :type 'user-error))
    (with-temp-buffer
      (setq buffer-file-name (lft--p "gone"))
      (should-error (doom/copy-this-file (lft--p "x")) :type 'user-error))))

(ert-deftest lft-move-this-file-renames-and-revisits ()
  (lft--with-dir
    (let ((src (lft--touch "src" "data")) (dst (lft--p "out/dst")))
      (lft--visiting-real src
        (doom/move-this-file dst)
        (should (equal buffer-file-name dst)))
      (should-not (file-exists-p src))
      (should (equal (doom-file-read dst) "data")))))

(ert-deftest lft-move-this-file-directory-target-keeps-name ()
  (lft--with-dir
    (let ((src (lft--touch "src.txt" "data")))
      (lft--visiting-real src
        (doom/move-this-file (lft--p "newdir/"))
        (should (equal buffer-file-name (lft--p "newdir/src.txt"))))
      (should (file-exists-p (lft--p "newdir/src.txt"))))))

(ert-deftest lft-move-this-file-force-overwrites ()
  (lft--with-dir
    (let ((src (lft--touch "src" "new")) (dst (lft--touch "dst" "old")))
      (lft--visiting-real src
        (doom/move-this-file dst t))
      (should (equal (doom-file-read dst) "new"))
      (should-not (file-exists-p src)))))

(ert-deftest lft-move-this-file-requires-visited-existing-file ()
  (lft--with-dir
    (with-temp-buffer
      (should-error (doom/move-this-file (lft--p "x")) :type 'user-error))))

;;; sudo helpers

(ert-deftest lft-sudo-file-path-local ()
  (should (equal (doom--sudo-file-path "/etc/hosts") "/sudo:root@localhost:/etc/hosts")))

(ert-deftest lft-sudo-file-path-remote-hops-through-sudo ()
  (should (equal (doom--sudo-file-path "/ssh:me@box:/etc/hosts")
                 "/ssh:me@box|sudo:root@box:/etc/hosts"))
  (should (equal (doom--sudo-file-path "/ssh:box:/etc/hosts")
                 "/ssh:box|sudo:root@box:/etc/hosts")))

(ert-deftest lft-sudo-find-file-opens-sudo-path ()
  (lft--with-dir
    (let ((f (lft--touch "f")) opened)
      (cl-letf (((symbol-function 'find-file) (lambda (p &rest _) (setq opened p) (current-buffer))))
        (with-temp-buffer
          (let ((save-place-mode nil))
            (doom/sudo-find-file f))))
      (should (equal opened (concat "/sudo:root@localhost:" f))))))

(ert-deftest lft-sudo-this-file-uses-visited-file ()
  (lft--with-dir
    (let ((f (lft--touch "f")) arg)
      (cl-letf (((symbol-function 'doom/sudo-find-file) (lambda (p &rest _) (setq arg p))))
        (lft--visiting f (doom/sudo-this-file)))
      (should (equal arg f)))))

(ert-deftest lft-sudo-this-file-in-dired-uses-directory ()
  (lft--with-dir
    (let (arg)
      (cl-letf (((symbol-function 'doom/sudo-find-file) (lambda (p &rest _) (setq arg p))))
        (with-temp-buffer
          (dired-mode lft--dir)
          (doom/sudo-this-file)))
      (should (equal arg lft--dir)))))

(ert-deftest lft-sudo-this-file-without-file-is-user-error ()
  (with-temp-buffer
    (should-error (doom/sudo-this-file) :type 'user-error)))

(defmacro lft--with-sudo-pair (file sudo text &rest body)
  "Bind FILE to a real file holding TEXT and SUDO to a second name for it.
SUDO goes through a symlinked directory, so it is a separate buffer from FILE.
Inside BODY, `doom--sudo-file-path' returns the current value of SUDO."
  (declare (indent 3))
  `(lft--with-dir
     (let* ((,file (lft--touch "real/f" ,text))
            (,sudo (progn (make-symbolic-link (lft--p "real") (lft--p "linked"))
                          (lft--p "linked/f"))))
       (lft--real-buffers
         (cl-letf (((symbol-function 'doom--sudo-file-path) (lambda (_) ,sudo)))
           (let ((find-file-existing-other-name nil)
                 (find-file-visit-truename nil))
             ,@body))))))

(ert-deftest lft-sudo-save-buffer-saves-whole-narrowed-buffer ()
  (lft--with-sudo-pair file sudo "one\ntwo\nthree\n"
    (with-current-buffer (find-file-noselect file)
      (goto-char (point-min))
      (forward-line 1)
      (narrow-to-region (point) (line-end-position))
      (goto-char (point-max))
      (insert "!")
      (doom/sudo-save-buffer))
    (should (equal (doom-file-read file) "one\ntwo!\nthree\n"))))

(ert-deftest lft-sudo-save-buffer-error-keeps-origin-edit ()
  (lft--with-sudo-pair file sudo "one\ntwo\n"
    (let ((origin (find-file-noselect file)))
      (with-current-buffer origin
        (goto-char (point-max))
        (insert "edit"))
      (cl-letf (((symbol-function 'save-buffer) (lambda (&rest _) (error "Disk full"))))
        (let ((err (should-error (with-current-buffer origin (doom/sudo-save-buffer)))))
          (should (equal (cadr err) "Disk full"))))
      (should-not (get-file-buffer sudo))
      (should (equal (doom-file-read file) "one\ntwo\n"))
      (with-current-buffer origin
        (should (buffer-modified-p))
        (should (equal (buffer-string) "one\ntwo\nedit"))))))

(ert-deftest lft-sudo-save-buffer-declined-save-keeps-origin-edit ()
  (lft--with-sudo-pair file sudo "one\ntwo\n"
    (let ((origin (find-file-noselect file)))
      (with-current-buffer origin
        (goto-char (point-max))
        (insert "edit"))
      (cl-letf (((symbol-function 'save-buffer) #'ignore))
        (with-current-buffer origin (doom/sudo-save-buffer)))
      (should-not (get-file-buffer sudo))
      (should (equal (doom-file-read file) "one\ntwo\n"))
      (with-current-buffer origin
        (should (buffer-modified-p))
        (should (equal (buffer-string) "one\ntwo\nedit"))))))

(ert-deftest lft-sudo-save-buffer-same-name-saves-edit ()
  (lft--with-sudo-pair file sudo "one\ntwo\n"
    (setq sudo file)
    (with-current-buffer (find-file-noselect file)
      (goto-char (point-max))
      (insert "edit")
      (doom/sudo-save-buffer))
    (should (equal (doom-file-read file) "one\ntwo\nedit"))))

;;; doom/remove-recent-file

(ert-deftest lft-remove-recent-file-drops-entry-and-saves ()
  (let ((recentf-list (list "/a/one" "/a/two" "/a/three")) saved)
    (cl-letf (((symbol-function 'recentf-save-list) (lambda () (setq saved t))))
      (doom/remove-recent-file "/a/two"))
    (should (equal recentf-list '("/a/one" "/a/three")))
    (should saved)))

(ert-deftest lft-remove-recent-file-unknown-file-is-noop ()
  (let ((recentf-list (list "/a/one")))
    (cl-letf (((symbol-function 'recentf-save-list) #'ignore))
      (doom/remove-recent-file "/a/other"))
    (should (equal recentf-list '("/a/one")))))

(provide 'lib-files-tests)
