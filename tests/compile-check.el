;;; compile-check.el --- byte-compile lisp/ and config/modules/minh/, fail on real warnings -*- lexical-binding: t; no-byte-compile: t; -*-

;; Run via tests/compile-check.sh. Loads every core file first (the way Doom
;; does at runtime, so macros and functions are known), then byte-compiles each
;; one to a temp dir and reports the warnings that matter as FILE:LINE: TEXT.
;; Warnings that are correct but unfixable go in tests/compile-allow.eld.

(require 'bytecomp)
(require 'cl-lib)

(defconst cc-root
  (expand-file-name "../" (file-name-directory (or load-file-name buffer-file-name)))
  "Repo root, with a trailing slash.")

(defvar doom-local-dir)
(defvar doom-profile)

(defconst cc-allow-file (expand-file-name "tests/compile-allow.eld" cc-root))

;; Loaded in this order; each depends on the ones before it.
(defconst cc-preload
  '("lisp/doom.el" "lisp/doom-cli.el" "lisp/doom-packages-bump.el"
    "lisp/doom-projects.el" "lisp/doom-emacs.el")
  "Core files loaded first; lisp/lib/*.el (autoloaded at runtime) are loaded after.")

;; Built-in libraries Doom configures lazily (with-eval-after-load, autoloads). Requiring
;; them lets the compiler see their variables and functions without an eager `require' in core.
(defconst cc-builtins
  '(autorevert comint compile ediff hl-line recentf savehist saveplace so-long
    transient which-key winner server project package backtrace desktop jka-compr
    lisp-mnt loaddefs-gen display-line-numbers)
  "Built-in features required before compiling, with their after-load hooks muted.")

;; lisp/packages.el is a `no-byte-compile' package manifest, not code.
(defconst cc-skip '("lisp/packages.el"))

;; Provides `map!', which config files use; no packages are loaded.
(defconst cc-config-preload '("modules/doom/compat/+keybinds.el"))

;; Per-module manifests, not code.
(defconst cc-config-skip '("doctor.el"))

;; Warning classes that fail the check; regexps against the warning text.
(defconst cc-enforced
  '(("function not known to be defined" . "is not known to be defined\\|are not known to be defined")
    ("obsolete"                          . "is an obsolete\\|obsolete function\\|obsolete variable\\|obsolete macro")
    ("free variable"                     . "free variable")
    ("arity"                             . "called with [0-9]+ arguments?\\|[Ww]rong number of arguments\\|too many arguments\\|too few arguments")
    ("unused lexical"                    . "Unused lexical")
    ("defvar/defconst misuse"            . "Defining as dynamic\\|Attempt to set a constant")
    ("malformed form"                    . "[Mm]alformed\\|Unknown\\|Invalid\\|Missing\\|[Ee]xtra")))

;; Packages are not installed here, so their functions and variables are always unknown in
;; config files. Those two classes are enforced there only for names this repo defines.
(defconst cc-config-repo-name "\\`\\(?:m[-/]\\|mtime/\\|my[-/]\\|gis[-/]\\|prot-\\|containerfile-\\|powershell-\\|evil-change-without-register\\'\\|\\+\\)"
  "Prefixes of the symbols defined by config/modules/minh.")

(defconst cc-config-lenient '("function not known to be defined" "free variable"))

(defun cc--class (text level)
  "Name of the enforced class TEXT belongs to, or nil if it is not enforced."
  (or (and (eq level :error) "compile error")
      (car (cl-find-if (lambda (c) (string-match-p (cdr c) text)) cc-enforced))))

(defconst cc-generated-name
  "@doom-letf-[0-9]+\\'\\|\\`doom-transient-hook[0-9]+\\'"
  "Macro-generated function names; the numeric suffix changes between runs.")

(defun cc--defined-in-file-p (name rel)
  "Non-nil if the source REL defines NAME itself, so the warning is a false positive.
The compiler misses definitions nested in lambdas, e.g. a `defun' inside an
`add-hook!' or `define-advice' within `with-eval-after-load'."
  (let ((n (regexp-quote name)))
    (with-temp-buffer
      (insert-file-contents (expand-file-name rel cc-root))
      (or (string-match-p cc-generated-name name)
          (progn (goto-char (point-min))
                 (re-search-forward (format "(\\(?:defun\\|defalias\\|defsubst\\) +'?%s[ \n)]" n) nil t))
          (and (string-match "\\`\\(.+\\)@\\(.+\\)\\'" name)
               (progn (goto-char (point-min))
                      (re-search-forward
                       (format "(define-advice[ \n]+%s[ \n]+([^()]*([^()]*)[ \n]+%s[ \n)]"
                               (regexp-quote (match-string 1 name))
                               (regexp-quote (match-string 2 name)))
                       nil t)))))))

(defun cc--config-files ()
  (cl-remove-if (lambda (f) (member (file-name-nondirectory f) cc-config-skip))
                (directory-files-recursively (expand-file-name "config/modules/minh" cc-root) "\\.el\\'")))

(defun cc--files ()
  (cl-remove-if
   (lambda (rel) (member rel cc-skip))
   (mapcar (lambda (f) (file-relative-name f cc-root))
           (append (directory-files (expand-file-name "lisp" cc-root) t "\\.el\\'")
                   (directory-files (expand-file-name "lisp/lib" cc-root) t "\\.el\\'")
                   (directory-files (expand-file-name "lisp/cli" cc-root) t "\\.el\\'")
                   (cc--config-files)))))

(defun cc--line (text position)
  "Source line of a warning: POSITION in the compiled buffer, else the first symbol quoted in TEXT."
  (with-current-buffer byte-compile-current-buffer
    (save-excursion
      (save-restriction
        (widen)
        (if (and (integerp position) (<= (point-min) position (point-max)))
            (line-number-at-pos position)
          (goto-char (point-min))
          (if (and (string-match "[‘`]\\([^’']+\\)['’]" text)
                   (search-forward (match-string 1 text) nil t))
              (line-number-at-pos)
            1))))))

(defun cc--compile (rel)
  "Byte-compile REL; return a list of (REL LINE CLASS TEXT) for enforced warnings."
  (let* (found
        (byte-compile-log-warning-function
         (lambda (string position _fill level)
           (let* ((text (replace-regexp-in-string "[ \t\n]+" " " string))
                  (class (cc--class text level)))
             (when (and class
                        (not (and (string-prefix-p "config/" rel)
                                  (member class cc-config-lenient)
                                  (string-match "[‘`]\\([^’']+\\)['’]" text)
                                  (not (string-match-p cc-config-repo-name (match-string 1 text)))))
                        (not (and (equal class "function not known to be defined")
                                  (string-match "[‘`]\\([^’']+\\)['’]" text)
                                  (cc--defined-in-file-p (match-string 1 text) rel))))
               (push (list rel (cc--line text position) class text) found))))))
    (byte-compile-file (expand-file-name rel cc-root))
    (nreverse found)))

(defun cc--allowed-p (hit entries used)
  "Non-nil if HIT matches an entry of ENTRIES; mark it in hash table USED."
  (let (ok)
    (dolist (e entries)
      (when (and (equal (car e) (nth 0 hit))
                 (string-match-p (nth 1 e) (nth 3 hit)))
        (puthash e t used)
        (setq ok t)))
    ok))

(defun cc-main ()
  (let* ((tmp (make-temp-file "compile-check" t))
         (byte-compile-dest-file-function
          (lambda (f) (expand-file-name (concat (md5 f) ".elc") tmp)))
         (entries (with-temp-buffer
                    (insert-file-contents cc-allow-file)
                    (read (current-buffer))))
         (used (make-hash-table :test #'eq))
         (bad 0))
    (setq doom-local-dir (file-name-as-directory (expand-file-name "local" tmp)))
    (unwind-protect
        (progn
          (dolist (f cc-preload)
            (when (equal f "lisp/doom-projects.el")
              ;; doom-projects and doom-emacs read paths from the active profile.
              (setq doom-profile (symbol-value 'doom--profile-default)))
            (let ((inhibit-message t))
              (load (expand-file-name f cc-root) nil t)))
          (let ((after-load-alist nil)) ; keep doom-emacs.el's eval-after-load bodies from running
            (dolist (f cc-builtins) (require f nil t)))
          (dolist (rel cc-config-preload)
            (let ((inhibit-message t)) (load (expand-file-name rel cc-root) nil t)))
          (dolist (rel (cc--files))
            (unless (or (member rel cc-preload)
                        (and (string-prefix-p "config/" rel)
                             (not (string-match-p "/autoload\\(?:/[^/]+\\)?\\.el\\'" rel))))
              (let ((inhibit-message t)) (load (expand-file-name rel cc-root) nil t))))
          (dolist (rel (cc--files))
            (dolist (hit (cc--compile rel))
              (unless (cc--allowed-p hit entries used)
                (cl-incf bad)
                (princ (format "%s:%d: [%s] %s\n" (nth 0 hit) (nth 1 hit) (nth 2 hit) (nth 3 hit))))))
          (dolist (e entries)
            (unless (and (stringp (nth 2 e)) (not (string-blank-p (nth 2 e))))
              (cl-incf bad)
              (princ (format "tests/compile-allow.eld: entry for %s %S has no reason\n" (car e) (nth 1 e))))
            (unless (gethash e used)
              (cl-incf bad)
              (princ (format "tests/compile-allow.eld: unused entry %s %S\n" (car e) (nth 1 e)))))
          (princ (if (zerop bad)
                     "compile-check: ok\n"
                   (format "compile-check: %d problem(s)\n" bad))))
      (delete-directory tmp t))
    (kill-emacs (if (zerop bad) 0 1))))

(cc-main)
;;; compile-check.el ends here
