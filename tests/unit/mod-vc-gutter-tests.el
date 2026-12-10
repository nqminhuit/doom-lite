;;; mod-vc-gutter-tests.el --- modules/ui/vc-gutter/autoload/diff-hl.el -*- lexical-binding: t; -*-

;; diff-hl is not installed on CI, so `diff-hl-revert-hunk' is stubbed with a command
;; that records `vc-suppress-confirm'; the wrapper's own binding logic is what is tested.

(require 'ert)
(require 'cl-lib)
(require 'vc-hooks)

(defconst mvg--root
  (expand-file-name "../../" (file-name-directory (or load-file-name buffer-file-name))))

(load (expand-file-name "lisp/doom-lib.el" mvg--root) nil t)
(load (expand-file-name "modules/ui/vc-gutter/autoload/diff-hl.el" mvg--root) nil t)

;; The debounced updater sits inside nested `use-package!' and `add-hook!' forms, so its
;; defvar and defun are read out of config.el by name and evaluated.
(defun mvg--config-forms (names)
  (with-temp-buffer
    (insert-file-contents (expand-file-name "modules/ui/vc-gutter/config.el" mvg--root))
    (goto-char (point-min))
    (let (forms)
      (condition-case nil
          (while t (push (read (current-buffer)) forms))
        (end-of-file nil))
      (cl-labels ((walk (tree)
                    (when (consp tree)
                      (if (and (memq (car tree) '(defun defvar-local))
                               (memq (cadr tree) names))
                          (eval tree t)
                        (walk (car tree))
                        (walk (cdr tree))))))
        (mapc #'walk forms)))))

(mvg--config-forms '(+vc-gutter--last-state +vc-gutter-update-h))

(defvar vc-suppress-confirm)

(defun mvg--seen (thunk)
  "Call THUNK with a stub `diff-hl-revert-hunk'; return `vc-suppress-confirm' it saw."
  (let (seen)
    (cl-letf (((symbol-function 'diff-hl-revert-hunk)
               (lambda () (interactive) (setq seen vc-suppress-confirm))))
      (funcall thunk))
    seen))

(ert-deftest vc-gutter/aliases-point-at-diff-hl ()
  (should (eq (symbol-function '+vc-gutter/stage-hunk) 'diff-hl-stage-current-hunk))
  (should (eq (symbol-function '+vc-gutter/next-hunk) 'diff-hl-next-hunk))
  (should (eq (symbol-function '+vc-gutter/previous-hunk) 'diff-hl-previous-hunk)))

(ert-deftest vc-gutter/revert-hunk-prefix-suppresses-confirm ()
  (let ((vc-suppress-confirm 'orig))
    (should (eq t (mvg--seen (lambda () (let ((current-prefix-arg '(4)))
                                          (call-interactively #'+vc-gutter/revert-hunk))))))
    (should (eq nil (mvg--seen (lambda () (let ((current-prefix-arg nil))
                                            (call-interactively #'+vc-gutter/revert-hunk))))))
    ;; The binding is dynamic: the caller's value is untouched afterwards.
    (should (eq vc-suppress-confirm 'orig))))

(ert-deftest vc-gutter/revert-hunk-argument-form ()
  (should (eq t (mvg--seen (lambda () (+vc-gutter/revert-hunk t)))))
  (should (eq nil (mvg--seen #'+vc-gutter/revert-hunk))))

(ert-deftest vc-gutter/save-and-revert-always-suppresses-confirm ()
  (let ((vc-suppress-confirm nil))
    (should (eq t (mvg--seen (lambda () (call-interactively #'+vc-gutter/save-and-revert-hunk)))))
    (should (eq vc-suppress-confirm nil))))

(defmacro mvg--with-gutter (&rest body)
  "Run BODY in a buffer visiting a file with diff-hl on; `updates' counts `diff-hl-update' calls.
The visited file is bound to `file'."
  (declare (indent 0))
  `(let ((updates 0)
         (file (expand-file-name "mvg-gutter-fake.el" mvg--root)))
     (with-temp-buffer
       (setq-local buffer-file-name file)
       (setq-local diff-hl-mode t)
       (cl-letf (((symbol-function 'diff-hl-update) (lambda () (cl-incf updates))))
         ,@body))))

(ert-deftest vc-gutter/update-skips-unchanged-tick-and-vc-state ()
  (mvg--with-gutter
    (+vc-gutter-update-h)
    (+vc-gutter-update-h)
    (should (= 1 updates))))

(ert-deftest vc-gutter/update-ignores-point-movement ()
  (mvg--with-gutter
    (insert "abc")
    (+vc-gutter-update-h)
    (let ((before updates))
      (goto-char 2)
      (+vc-gutter-update-h)
      (should (= before updates)))))

(ert-deftest vc-gutter/update-reruns-after-buffer-edit ()
  (mvg--with-gutter
    (+vc-gutter-update-h)
    (let ((before updates))
      (insert "x")
      (+vc-gutter-update-h)
      (should (= (1+ before) updates)))))

(ert-deftest vc-gutter/update-reruns-after-vc-state-change ()
  (mvg--with-gutter
    (+vc-gutter-update-h)
    (let ((before updates))
      (vc-file-setprop file 'vc-state 'edited)
      (+vc-gutter-update-h)
      (should (= (1+ before) updates)))))

;;; mod-vc-gutter-tests.el ends here
