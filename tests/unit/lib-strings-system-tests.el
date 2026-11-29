;;; lib-strings-system-tests.el --- lisp/lib/strings.el and system.el -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)

(defconst lst--root
  (expand-file-name "../../" (file-name-directory (or load-file-name buffer-file-name))))

(load (expand-file-name "lisp/doom-lib.el" lst--root) nil t)
(dolist (lib '("process" "files" "strings" "system"))
  (load (expand-file-name (format "lisp/lib/%s.el" lib) lst--root) nil t))

(defconst lst--os-release "/etc/os-release")

;;; doom-pcre-quote

(ert-deftest lst-pcre-quote-escapes-every-special-char ()
  (dolist (c '("." "^" "$" "*" "+" "?" "{" "\\" "[" "|" "("))
    (should (equal (doom-pcre-quote c) (concat "\\" c)))))

(ert-deftest lst-pcre-quote-leaves-plain-text-alone ()
  (should (equal (doom-pcre-quote "plain_text-123 /~@") "plain_text-123 /~@"))
  (should (equal (doom-pcre-quote "héllo ✓") "héllo ✓")))

(ert-deftest lst-pcre-quote-empty-and-nil ()
  (should (equal (doom-pcre-quote "") ""))
  (should (equal (doom-pcre-quote nil) "")))

(ert-deftest lst-pcre-quote-mixed-input ()
  (should (equal (doom-pcre-quote "a.b*c") "a\\.b\\*c"))
  (should (equal (doom-pcre-quote "foo(bar)|baz") "foo\\(bar)\\|baz"))
  (should (equal (doom-pcre-quote "C:\\dir\\file.txt") "C:\\\\dir\\\\file\\.txt")))

(ert-deftest lst-pcre-quote-escapes-each-repeat ()
  (should (equal (doom-pcre-quote "...") "\\.\\.\\.")))

(ert-deftest lst-pcre-quote-only-opening-brackets-are-escaped ()
  ;; Closers are literal in PCRE outside a group/class/quantifier, so they stay bare.
  (should (equal (doom-pcre-quote "]})") "]})")))

(ert-deftest lst-pcre-quote-result-matches-input-literally-in-elisp ()
  ;; The escapes used are also valid Emacs regexp escapes for these chars.
  (dolist (s '("a.b" "1+1" "x*y" "^start" "end$" "q?"))
    (should (string-match-p (concat "\\`" (doom-pcre-quote s) "\\'") s))
    (should-not (string-match-p (concat "\\`" (doom-pcre-quote s) "\\'") (concat s "z")))))

;;; doom-system-cpus

(ert-deftest lst-system-cpus-is-a-positive-integer ()
  (let ((saved (get 'doom-system-cpus 'cached-value)))
    (unwind-protect
        (progn (put 'doom-system-cpus 'cached-value nil)
               (should (eql (doom-system-cpus) (num-processors)))
               (should (>= (doom-system-cpus) 1)))
      (put 'doom-system-cpus 'cached-value saved))))

(ert-deftest lst-system-cpus-is-memoized ()
  (let ((saved (get 'doom-system-cpus 'cached-value)))
    (unwind-protect
        (progn (put 'doom-system-cpus 'cached-value 4242)
               (should (= (doom-system-cpus) 4242))
               (put 'doom-system-cpus 'cached-value nil)
               (cl-letf (((symbol-function 'num-processors) (lambda (&rest _) 7)))
                 (should (= (doom-system-cpus) 7))
                 (cl-letf (((symbol-function 'num-processors) (lambda (&rest _) 9)))
                   (should (= (doom-system-cpus) 7)))))
      (put 'doom-system-cpus 'cached-value saved))))

;;; doom-system-distro-version

(defvar lst--calls nil "Commands passed to the stubbed `doom-call-process'.")

(defmacro lst--with-system (&rest args)
  "Run the forms in ARGS after leading :KEY VALUE pairs with a faked system.
:present lists the only executables found, :outputs is an alist of (COMMAND . STDOUT)
for `doom-call-process', :os-release is the content of /etc/os-release (nil means
unreadable) and :glob is what `doom-glob' returns."
  (declare (indent 0))
  (let (present outputs os-release glob)
    (while (keywordp (car args))
      (let ((v (cadr args)))
        (pcase (car args)
          (:present (setq present v)) (:outputs (setq outputs v))
          (:os-release (setq os-release v)) (:glob (setq glob v)))
        (setq args (cddr args))))
    `(lst--with-system-1 ,present ,outputs ,os-release ,glob ,@args)))

(defmacro lst--with-system-1 (present outputs os-release glob &rest body)
  (declare (indent 4))
  `(let ((lst--calls nil)
         (real-read (symbol-function 'doom-file-read)))
     (cl-letf (((symbol-function 'executable-find)
                (lambda (cmd &rest _) (and (member cmd ,present) (concat "/bin/" cmd))))
               ((symbol-function 'doom-call-process)
                (lambda (cmd &rest args)
                  (push (cons cmd args) lst--calls)
                  (cons 0 (or (cdr (assoc cmd ,outputs)) ""))))
               ((symbol-function 'doom-glob) (lambda (&rest _) ,glob))
               ((symbol-function 'doom-file-read)
                (lambda (file &rest args)
                  (if (equal file lst--os-release)
                      (if ,os-release
                          (progn (insert ,os-release) t)
                        (signal 'file-missing (list file)))
                    (apply real-read file args)))))
       ,@body)))

(ert-deftest lst-distro-real-system-gives-nonempty-string ()
  (let ((v (doom-system-distro-version)))
    (should (stringp v))
    (should (> (length v) 0))))

(ert-deftest lst-distro-nixos-wins-over-everything ()
  (lst--with-system
    :present '("nixos-version" "lsb_release")
    :outputs '(("nixos-version" . "24.05.1") ("lsb_release" . "Ubuntu"))
    :os-release "PRETTY_NAME=\"Other\"\n"
    (should (equal (doom-system-distro-version) "NixOS 24.05.1"))
    (should (equal lst--calls '(("nixos-version"))))))

(ert-deftest lst-distro-lsb-release-is-second ()
  (lst--with-system
    :present '("lsb_release")
    :outputs '(("lsb_release" . "Ubuntu 24.04 LTS"))
    :os-release "PRETTY_NAME=\"Other\"\n"
    (should (equal (doom-system-distro-version) "Ubuntu 24.04 LTS"))
    (should (equal lst--calls '(("lsb_release" "-s" "-d"))))))

(ert-deftest lst-distro-os-release-quoted-pretty-name ()
  (lst--with-system
    :present nil
    :os-release "NAME=Fake\nPRETTY_NAME=\"Fake Linux 1.2\"\nID=fake\n"
    (should (equal (doom-system-distro-version) "Fake Linux 1.2"))
    (should-not lst--calls)))

(ert-deftest lst-distro-os-release-unquoted-pretty-name ()
  (lst--with-system
    :present nil
    :os-release "PRETTY_NAME=Plain Linux\nID=plain\n"
    (should (equal (doom-system-distro-version) "Plain Linux"))))

(ert-deftest lst-distro-os-release-without-pretty-name-falls-through ()
  (lst--with-system
    :present nil
    :os-release "NAME=Fake\nID=fake\n"
    :outputs '(("uname" . "#1 SMP"))
    (should (equal (doom-system-distro-version) "Unknown #1 SMP"))))

(ert-deftest lst-distro-release-glob-fallback-flattens-newlines ()
  (let ((dir (make-temp-file "lst" t)))
    (unwind-protect
        (let ((f (expand-file-name "fake-release" dir)))
          (write-region "Fake 1\nline2\n" nil f nil :silent)
          (lst--with-system
            :present nil :os-release nil :glob (list f)
            (should (equal (doom-system-distro-version) "Fake 1 line2 "))))
      (delete-directory dir t))))

(ert-deftest lst-distro-release-glob-fallback-truncates-to-64-chars ()
  (let ((dir (make-temp-file "lst" t)))
    (unwind-protect
        (let ((f (expand-file-name "long-release" dir)))
          (write-region (make-string 200 ?x) nil f nil :silent)
          (lst--with-system
            :present nil :os-release nil :glob (list f)
            (let ((v (doom-system-distro-version)))
              (should (= (length v) 64))
              (should (string-suffix-p "..." v)))))
      (delete-directory dir t))))

(ert-deftest lst-distro-falls-back-to-unknown-with-uname ()
  (lst--with-system
    :present nil :os-release nil :glob nil
    :outputs '(("uname" . "#42-Fake"))
    (should (equal (doom-system-distro-version) "Unknown #42-Fake"))
    (should (equal lst--calls '(("uname" "-v"))))))

(provide 'lib-strings-system-tests)
