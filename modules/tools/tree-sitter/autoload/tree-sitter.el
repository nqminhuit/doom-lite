;;; tools/tree-sitter/autoload/tree-sitter.el -*- lexical-binding: t; -*-

;; When this module isn't enabled, let's make treesit as invisible as possible.
;; Don't prompt to installing missing grammars. Languages without support should
;; simply error out or end up in fundamental-mode (or similar).
;;;###autodef (setq treesit-auto-install-grammar 'never)
(setq treesit-auto-install-grammar 'ask)

;;;###autodef (fset 'tree-sitter! #'ignore)
(defun tree-sitter! ()
  (message "Old tree-sitter.el support is deprecated!"))

;;;###autodef (fset 'set-tree-sitter! #'ignore)
(defun set-tree-sitter! (modes ts-mode &optional recipes)
  "Remap major MODES to TS-MODE.

MODES and TS-MODE are major mode symbols. MODES can be a list thereof. If
RECIPES is provided, fall back to MODES if RECIPES don't pass `treesit-ready-p'
when activating TS-MODE. Use this for ts modes that error out instead of failing
gracefully.

RECIPES is a symbol (a grammar language name), list thereof, or alist of plists
with the format (LANG &key URL REV SOURCE-DIR CC CPP COMMIT). If an alist of
plists, it will be transformed into entries for `treesit-language-source-alist'
(which describe what each of these keys mean). Note that COMMIT is ignored
pre-Emacs 31."
  (declare (indent 2))
  (cl-check-type modes (or list symbol))
  (cl-check-type ts-mode symbol)
  (let ((recipes (mapcar #'ensure-list (ensure-list recipes)))
        (modes (ensure-list modes)))
    (when modes
      ;; Most ts-modes do not register their base modes as parents until Emacs
      ;; 30/31; this backports that.
      (put ts-mode 'derived-mode-extra-parents modes))
    (dolist (m (or modes (list nil)))
      (when m
        (setf (alist-get m major-mode-remap-defaults) ts-mode))
      (put ts-mode '+tree-sitter (cons m (mapcar #'car recipes))))
    ;; HACK: Prevent ts-modes clobbering `auto-mode-alist' and/or
    ;;   `interpreter-mode-alist' from their autoloads or when they're first
    ;;   loaded.
    (dolist (hook '("%s" "%s-maybe"))
      (when-let* ((fn (intern-soft (format hook ts-mode))))
        (let ((drop (lambda ()
                      (dolist (var '(auto-mode-alist interpreter-mode-alist))
                        (set var (cl-delete fn (symbol-value var) :key #'cdr)))))
              (ready (lambda ()
                       (and (fboundp ts-mode)
                            (not (autoloadp (symbol-function ts-mode)))))))
          (funcall drop)
          ;; Not `defer-until!': its hook name hashes the unexpanded form, so every call shares one hook.
          (unless (funcall ready)
            (letrec ((hook (lambda (&rest _)
                             (when (funcall ready)
                               (remove-hook 'after-load-functions hook)
                               (funcall drop)))))
              (add-hook 'after-load-functions hook))))))
    (when-let* ((recipes (cl-delete-if-not #'cdr recipes)))
      (with-eval-after-load 'treesit
        (dolist (recipe (mapcar #'ensure-list recipes))
          (setf (alist-get (car recipe) treesit-language-source-alist)
                (cdr (apply #'+tree-sitter-source recipe))))))))

;; ;; HACK: Remove and refactor when `use-package' eager macro expansion is solved or `use-package!' is removed
;; ;;;###autoload
;; (defun +tree-sitter-get-textobj (group &optional query)
;;   "A wrapper around `evil-textobj-tree-sitter-get-textobj' to
;; prevent eager expansion."
;;   (eval `(evil-textobj-tree-sitter-get-textobj ,group ,query)))

;; ;;;###autoload
;; (defun +tree-sitter-goto-textobj (group &optional previous end query)
;;   "Thin wrapper that returns the symbol of a named function, used in keybindings."
;;   (let ((sym (intern (format "+goto%s%s-%s" (if previous "-previous" "") (if end "-end" "") group))))
;;     (fset sym (lambda ()
;;                 (interactive)
;;                 (evil-textobj-tree-sitter-goto-textobj group previous end query)))
;;     sym))

;;;###autoload
(defun +tree-sitter-ts-mode-inhibit-side-effects-a (fn &rest args)
  "Suppress changes to `auto-mode-alist' and `interpreter-mode-alist'."
  (dlet (auto-mode-alist interpreter-mode-alist)
    (apply fn args)))

;;;###autoload
(defun +tree-sitter/doctor ()
  "Test if the current buffer is correctly tree-sitter-enabled."
  (interactive)
  (unless (treesit-available-p)
    (user-error "This Emacs install wasn't built with treesit support!"))
  (unless (treesit-parser-list)
    (user-error "No tree-sitter parsers are active in this buffer; are the grammars properly installed?"))
  (message "Tree-sitter is functioning in this buffer!"))

;;;###autoload
(defconst +tree-sitter-module-grammars
  '(((:lang . java) java doxygen)
    ((:lang . go) go gomod gowork)
    ((:lang . javascript) javascript jsdoc typescript tsx)
    ((:lang . json) json)
    ((:lang . markdown) markdown markdown-inline)
    ((:lang . yaml) yaml))
  "Alist of (MODULE-KEY . GRAMMARS) the module's ts-modes need.
Must list every grammar the module's `set-tree-sitter!' calls and ts-modes
use; a unit test enforces the `set-tree-sitter!' part.")

;;;###autoload
(defun +tree-sitter-missing-grammars (&optional extra-dirs)
  "Return ((MODULE-KEY . MISSING-LANGS) ...) for enabled modules lacking grammars.
EXTRA-DIRS are searched in addition to `treesit-extra-load-path'."
  (let ((treesit-extra-load-path (append extra-dirs treesit-extra-load-path)))
    (cl-loop for (key . langs) in +tree-sitter-module-grammars
             for missing = (and (doom-module-active-p (car key) (cdr key))
                                (cl-remove-if #'treesit-language-available-p langs))
             when missing collect (cons key missing))))

;;; tree-sitter.el ends here
