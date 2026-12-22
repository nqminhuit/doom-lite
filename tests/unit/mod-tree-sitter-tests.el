;;; mod-tree-sitter-tests.el --- set-tree-sitter! registration and ts-mode side-effect guard -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'treesit)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(defconst mts--root th-root)

(th-load-core)
(load (expand-file-name "modules/tools/tree-sitter/autoload/tree-sitter.el" mts--root) nil t)

;; Stand-in for the config.el function of the same name, which needs the full module.
(cl-defun +tree-sitter-source (name &key url rev &allow-other-keys)
  (cons name (list url rev)))

(defmacro mts--isolated (&rest body)
  "Run BODY with every global `set-tree-sitter!' touches rebound, and the test symbols cleaned."
  (declare (indent 0))
  `(let ((major-mode-remap-defaults nil)
         (auto-mode-alist (copy-sequence auto-mode-alist))
         (interpreter-mode-alist (copy-sequence interpreter-mode-alist))
         (treesit-language-source-alist nil)
         (after-load-functions after-load-functions))
     (unwind-protect (progn ,@body)
       (dolist (s '(mts-fake-ts-mode mts-other-ts-mode))
         (setplist s nil)))))

(ert-deftest mod-ts/registers-remap-and-fallback ()
  (mts--isolated
    (set-tree-sitter! 'mts-fake-mode 'mts-fake-ts-mode '(mylang))
    (should (eq (alist-get 'mts-fake-mode major-mode-remap-defaults) 'mts-fake-ts-mode))
    (should (equal (get 'mts-fake-ts-mode '+tree-sitter) '(mts-fake-mode mylang)))
    (should (equal (get 'mts-fake-ts-mode 'derived-mode-extra-parents) '(mts-fake-mode)))))

(ert-deftest mod-ts/list-of-modes-all-remap-to-the-ts-mode ()
  (mts--isolated
    (set-tree-sitter! '(mts-a-mode mts-b-mode) 'mts-fake-ts-mode)
    (should (eq (alist-get 'mts-a-mode major-mode-remap-defaults) 'mts-fake-ts-mode))
    (should (eq (alist-get 'mts-b-mode major-mode-remap-defaults) 'mts-fake-ts-mode))
    (should (equal (get 'mts-fake-ts-mode 'derived-mode-extra-parents) '(mts-a-mode mts-b-mode)))))

(ert-deftest mod-ts/no-base-mode-registers-without-remap-or-fallback ()
  (mts--isolated
    (set-tree-sitter! nil 'mts-fake-ts-mode 'mylang)
    (should-not major-mode-remap-defaults)
    (should (equal (get 'mts-fake-ts-mode '+tree-sitter) '(nil mylang)))
    (should-not (get 'mts-fake-ts-mode 'derived-mode-extra-parents))))

(ert-deftest mod-ts/recipe-symbols-and-lists-record-grammar-names ()
  (mts--isolated
    (set-tree-sitter! 'mts-fake-mode 'mts-fake-ts-mode '(one (two :url "u")))
    (should (equal (cdr (get 'mts-fake-ts-mode '+tree-sitter)) '(one two)))))

(ert-deftest mod-ts/recipes-with-urls-fill-the-source-alist ()
  (mts--isolated
    (set-tree-sitter! 'mts-fake-mode 'mts-fake-ts-mode
                      '(plain (withurl :url "https://example.invalid/g" :rev "v1")))
    (should (equal (alist-get 'withurl treesit-language-source-alist)
                   '("https://example.invalid/g" "v1")))
    (should-not (assq 'plain treesit-language-source-alist))))

(ert-deftest mod-ts/rejects-bad-argument-types ()
  (mts--isolated
    (should-error (set-tree-sitter! "mode" 'mts-fake-ts-mode) :type 'wrong-type-argument)
    (should-error (set-tree-sitter! 'mts-fake-mode "mts-fake-ts-mode") :type 'wrong-type-argument)))

(ert-deftest mod-ts/drops-ts-mode-entries-from-auto-and-interpreter-alists ()
  (mts--isolated
    (setq auto-mode-alist (append auto-mode-alist '(("\\.mtsx\\'" . mts-fake-ts-mode))))
    (setq interpreter-mode-alist (append interpreter-mode-alist '(("mtsint" . mts-fake-ts-mode))))
    (fset 'mts-fake-ts-mode #'ignore)
    (unwind-protect
        (progn
          (set-tree-sitter! 'mts-fake-mode 'mts-fake-ts-mode)
          (should-not (rassq 'mts-fake-ts-mode auto-mode-alist))
          (should-not (rassq 'mts-fake-ts-mode interpreter-mode-alist)))
      (fmakunbound 'mts-fake-ts-mode))))

(ert-deftest mod-ts/leaves-other-modes-in-the-alists-alone ()
  (mts--isolated
    (setq auto-mode-alist (append auto-mode-alist '(("\\.mtsx\\'" . mts-fake-ts-mode)
                                                    ("\\.mtsy\\'" . mts-other-ts-mode))))
    (fset 'mts-fake-ts-mode #'ignore)
    (unwind-protect
        (progn
          (set-tree-sitter! 'mts-fake-mode 'mts-fake-ts-mode)
          (should (equal (assoc "\\.mtsy\\'" auto-mode-alist) '("\\.mtsy\\'" . mts-other-ts-mode))))
      (fmakunbound 'mts-fake-ts-mode))))

(ert-deftest mod-ts/deferred-cleanup-removes-entry-clobbered-on-load ()
  (mts--isolated
    (let ((entry '("\\.mtsx\\'" . mts-fake-ts-mode)))
      (setq auto-mode-alist (append auto-mode-alist (list entry) (list '("\\.after\\'" . text-mode))))
      (set-tree-sitter! 'mts-fake-mode 'mts-fake-ts-mode)
      (should-not (rassq 'mts-fake-ts-mode auto-mode-alist))
      (setq auto-mode-alist (append auto-mode-alist (list (cons (car entry) 'mts-fake-ts-mode))
                                    (list '("\\.after\\'" . text-mode))))
      (unwind-protect
          (progn
            (fset 'mts-fake-ts-mode #'ignore)
            (run-hook-with-args 'after-load-functions "mts-fake")
            (should-not (rassq 'mts-fake-ts-mode auto-mode-alist)))
        (fmakunbound 'mts-fake-ts-mode)))))

(ert-deftest mod-ts/drops-entry-even-when-it-heads-the-alist ()
  ;; ts-mode autoloads push their entry at the front of the alist.
  (mts--isolated
    (push '("\\.mtsx\\'" . mts-fake-ts-mode) auto-mode-alist)
    (fset 'mts-fake-ts-mode #'ignore)
    (unwind-protect
        (progn
          (set-tree-sitter! 'mts-fake-mode 'mts-fake-ts-mode)
          (should-not (rassq 'mts-fake-ts-mode auto-mode-alist)))
      (fmakunbound 'mts-fake-ts-mode))))

(ert-deftest mod-ts/side-effect-guard-hides-alist-changes-but-passes-result ()
  (mts--isolated
    (let ((before (copy-sequence auto-mode-alist)))
      (should (equal (+tree-sitter-ts-mode-inhibit-side-effects-a
                      (lambda (&rest args)
                        (push '("\\.zzz\\'" . fundamental-mode) auto-mode-alist)
                        (push '("zzz" . fundamental-mode) interpreter-mode-alist)
                        args)
                      1 2)
                     '(1 2)))
      (should (equal auto-mode-alist before))
      (should-not (assoc "zzz" interpreter-mode-alist)))))

(ert-deftest mod-ts/doctor-requires-treesit-and-parsers ()
  (cl-letf (((symbol-function 'treesit-available-p) (lambda () nil)))
    (should-error (+tree-sitter/doctor) :type 'user-error))
  (with-temp-buffer
    (should-error (+tree-sitter/doctor) :type 'user-error))
  (with-temp-buffer
    (cl-letf (((symbol-function 'treesit-parser-list) (lambda (&rest _) '(parser))))
      (let (msg)
        (cl-letf (((symbol-function 'message) (lambda (fmt &rest a) (setq msg (apply #'format fmt a)))))
          (+tree-sitter/doctor))
        (should (string-match-p "functioning" msg))))))

(ert-deftest mod-ts/legacy-entry-point-warns ()
  (let (msg)
    (cl-letf (((symbol-function 'message) (lambda (fmt &rest a) (setq msg (apply #'format fmt a)))))
      (tree-sitter!))
    (should (string-match-p "deprecated" msg))))

(ert-deftest mod-ts/prompts-for-grammars-by-default ()
  (should (eq treesit-auto-install-grammar 'ask)))

(defun mts--missing (active-p available-p)
  "Run `+tree-sitter-missing-grammars' with module activity and grammar availability stubbed."
  (cl-letf (((symbol-function 'doom-module-active-p)
             (lambda (group name &optional _flags) (funcall active-p (cons group name))))
            ((symbol-function 'treesit-language-available-p)
             (lambda (lang) (funcall available-p lang))))
    (+tree-sitter-missing-grammars)))

(ert-deftest mod-ts/missing-grammars-reports-enabled-modules-only ()
  (should (equal (mts--missing (lambda (key) (member key '((:lang . go) (:lang . yaml))))
                               (lambda (lang) (not (eq lang 'gowork))))
                 '(((:lang . go) gowork)))))

(ert-deftest mod-ts/missing-grammars-nil-when-all-present ()
  (should-not (mts--missing (lambda (_key) t) (lambda (_lang) t))))

(ert-deftest mod-ts/missing-grammars-ignores-disabled-modules ()
  (should-not (mts--missing (lambda (_key) nil) (lambda (_lang) nil))))

(ert-deftest mod-ts/missing-grammars-no-state-leak-across-modules ()
  ;; A disabled module must not inherit the previous module's missing list.
  (should (equal (mts--missing (lambda (key) (member key '((:lang . java) (:lang . go) (:lang . yaml))))
                               (lambda (lang) (memq lang '(java go yaml))))
                 '(((:lang . go) gomod gowork)))))

(ert-deftest mod-ts/missing-grammars-searches-extra-dirs ()
  (let ((treesit-extra-load-path nil))
    (cl-letf (((symbol-function 'doom-module-active-p)
               (lambda (group name &optional _flags) (equal (cons group name) '(:lang . yaml))))
              ((symbol-function 'treesit-language-available-p)
               (lambda (_lang) (and (member "/fake/dir" treesit-extra-load-path) t))))
      (should-not (+tree-sitter-missing-grammars '("/fake/dir")))
      (should (equal (+tree-sitter-missing-grammars) '(((:lang . yaml) yaml)))))))

(defun mts--tree-sitter-recipes (file)
  "Return the RECIPES argument of every `set-tree-sitter!' call in FILE, one per call."
  (let ((found nil))
    (cl-labels ((walk (form)
                  (when (consp form)
                    (when (eq (car form) 'set-tree-sitter!)
                      (push (nth 3 form) found))
                    (let ((tail form))
                      (while (consp tail)
                        (walk (car tail))
                        (setq tail (cdr tail)))))))
      (with-temp-buffer
        (insert-file-contents file)
        (goto-char (point-min))
        (condition-case nil
            (while t (walk (read (current-buffer))))
          (end-of-file nil))))
    found))

(defun mts--recipe-grammars (recipes)
  "Return the grammar symbols named by RECIPES (a symbol, a list, or an alist)."
  (let ((r (if (eq (car-safe recipes) 'quote) (cadr recipes) recipes)))
    (cond ((null r) nil)
          ((symbolp r) (list r))
          (t (mapcar (lambda (e) (if (consp e) (car e) e)) r)))))

(ert-deftest mod-ts/module-grammars-cover-set-tree-sitter-calls ()
  (let ((offenders nil) (calls 0))
    (dolist (file (file-expand-wildcards (expand-file-name "modules/*/*/config.el" mts--root)))
      (let* ((parts (split-string (file-relative-name file (expand-file-name "modules" mts--root)) "/"))
             (key (cons (intern (concat ":" (nth 0 parts))) (intern (nth 1 parts))))
             (declared (cdr (assoc key +tree-sitter-module-grammars))))
        (dolist (recipes (mts--tree-sitter-recipes file))
          (cl-incf calls)
          (dolist (grammar (mts--recipe-grammars recipes))
            (unless (memq grammar declared)
              (push (format "%s needs grammar %s" key grammar) offenders))))))
    (should (> calls 0))
    (when offenders
      (ert-fail (format "Grammars used by set-tree-sitter! but missing from +tree-sitter-module-grammars: %s"
                        (string-join (nreverse offenders) "; "))))))

;; ---- install-grammars.el: the grammar list is derived from the module's table ----

(load (expand-file-name "tests/install-grammars.el" mts--root) nil t)

(ert-deftest mod-ts/install-grammars-every-grammar-has-a-pinned-recipe ()
  (let ((recipes (ig-recipes)))
    (dolist (lang ig-languages)
      (let ((entry (cdr (assq lang recipes))))
        (should (stringp (nth 0 entry)))
        ;; REV or, on Emacs 31, COMMIT pins the grammar.
        (should (or (stringp (nth 1 entry)) (stringp (nth 5 entry))))))))

(ert-deftest mod-ts/install-grammars-covers-javascript-java-and-markdown-inline ()
  (should (memq 'java ig-languages))
  (should (memq 'tsx ig-languages))
  (should (memq 'markdown-inline ig-languages)))

;;; mod-tree-sitter-tests.el ends here
