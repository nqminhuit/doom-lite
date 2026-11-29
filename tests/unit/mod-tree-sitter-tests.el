;;; mod-tree-sitter-tests.el --- set-tree-sitter! registration and ts-mode side-effect guard -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'treesit)

(defconst mts--root
  (expand-file-name "../../" (file-name-directory (or load-file-name buffer-file-name))))

(load (expand-file-name "lisp/doom-lib.el" mts--root) nil t)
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
  ;; The deferred `delete' runs on a stale local copy, so it never touches the live alist.
  :expected-result :failed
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
  ;; ts-mode autoloads push their entry at the front, but `delete' on the local copy cannot remove a head.
  :expected-result :failed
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

;;; mod-tree-sitter-tests.el ends here
