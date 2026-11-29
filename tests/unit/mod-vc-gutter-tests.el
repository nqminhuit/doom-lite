;;; mod-vc-gutter-tests.el --- modules/ui/vc-gutter/autoload/diff-hl.el -*- lexical-binding: t; -*-

;; diff-hl is not installed on CI, so `diff-hl-revert-hunk' is stubbed with a command
;; that records `vc-suppress-confirm'; the wrapper's own binding logic is what is tested.

(require 'ert)
(require 'cl-lib)

(defconst mvg--root
  (expand-file-name "../../" (file-name-directory (or load-file-name buffer-file-name))))

(load (expand-file-name "lisp/doom-lib.el" mvg--root) nil t)
(load (expand-file-name "modules/ui/vc-gutter/autoload/diff-hl.el" mvg--root) nil t)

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

;;; mod-vc-gutter-tests.el ends here
