;;; minh-modeline-tests.el --- ERT tests for the minh mode line -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'flymake)
(require 'vc-git)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(load (expand-file-name "../config-dir.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)

(defconst minh-modeline-tests--modules (expand-file-name "modules/minh/" (tcd-config-dir)))

(load (expand-file-name "utils/autoload.el" minh-modeline-tests--modules) nil t)
(load (expand-file-name "modeline/config.el" minh-modeline-tests--modules) nil t)

(defconst minh-modeline-tests--file "a.txt")
(defconst minh-modeline-tests--main "main")
(defconst minh-modeline-tests--other "other")

;;; flymake segment

(defun minh-modeline-tests--segment (types)
  "The Flymake segment for one diagnostic per severity in TYPES, in a fresh buffer."
  (with-temp-buffer
    (insert "abc")
    (let ((diags (mapcar (lambda (type) (flymake-make-diagnostic (current-buffer) 1 2 type "x"))
                         types)))
      (cl-letf (((symbol-function 'flymake-diagnostics) (lambda (&rest _) diags)))
        (prot-modeline--flymake-segment)))))

(ert-deftest minh-modeline/flymake-segment-warnings-only ()
  (should (equal (substring-no-properties (minh-modeline-tests--segment '(:warning)))
                 " [W1]")))

(ert-deftest minh-modeline/flymake-segment-errors-and-notes ()
  (should (equal (substring-no-properties (minh-modeline-tests--segment '(:error :error :note)))
                 " [E2 N1]")))

(ert-deftest minh-modeline/flymake-segment-empty ()
  (should (equal (substring-no-properties (minh-modeline-tests--segment nil))
                 " []")))

(ert-deftest minh-modeline/flymake-segment-faces ()
  (let ((segment (minh-modeline-tests--segment '(:error :warning :note))))
    (should (eq (get-text-property (string-search "E1" segment) 'face segment) 'error))
    (should (eq (get-text-property (string-search "W1" segment) 'face segment) 'warning))
    (should (eq (get-text-property (string-search "N1" segment) 'face segment) 'success))))

;;; branch and git lookups

(defun minh-modeline-tests--git (dir &rest args)
  "Run git with ARGS in DIR, signalling an error on failure."
  (let ((default-directory (file-name-as-directory dir)))
    (unless (eql 0 (apply #'process-file "git" nil nil nil
                          "-c" "user.name=test" "-c" "user.email=test@example.invalid"
                          "-c" "commit.gpgsign=false" args))
      (error "git %s failed" (string-join args " ")))))

(defun minh-modeline-tests--in-repo (fn)
  "Call FN with the directory of a fresh repo on `main' holding one file and branch `other'."
  (let ((dir (file-name-as-directory (make-temp-file "minh-modeline-repo" t))))
    (unwind-protect
        (progn
          (minh-modeline-tests--git dir "init" "-q" "-b" minh-modeline-tests--main)
          (with-temp-file (expand-file-name minh-modeline-tests--file dir)
            (insert "same\n"))
          (minh-modeline-tests--git dir "add" minh-modeline-tests--file)
          (minh-modeline-tests--git dir "commit" "-q" "-m" "init")
          (minh-modeline-tests--git dir "branch" minh-modeline-tests--other)
          (funcall fn dir))
      (delete-directory dir t))))

(ert-deftest minh-modeline/branch-follows-checkout-on-refresh ()
  (minh-modeline-tests--in-repo
   (lambda (dir)
     (let ((buf (find-file-noselect (expand-file-name minh-modeline-tests--file dir))))
       (unwind-protect
           (with-current-buffer buf
             (should (equal (substring-no-properties prot-modeline--branch)
                            minh-modeline-tests--main))
             (minh-modeline-tests--git dir "checkout" "-q" minh-modeline-tests--other)
             (vc-refresh-state)
             (should (equal (substring-no-properties prot-modeline--branch)
                            minh-modeline-tests--other)))
         (kill-buffer buf))))))

(ert-deftest minh-modeline/opening-file-asks-git-for-branch-once ()
  (minh-modeline-tests--in-repo
   (lambda (dir)
     ;; Count processes: `vc-git--symbolic-ref' answers later calls from VC's file cache.
     (let* ((runs 0)
            (counter (lambda (_program &optional _in _out _display &rest args)
                       (when (member "symbolic-ref" args) (cl-incf runs)))))
       (advice-add 'process-file :before counter)
       (unwind-protect
           (kill-buffer (find-file-noselect (expand-file-name minh-modeline-tests--file dir)))
         (advice-remove 'process-file counter))
       (should (= runs 1))))))

(ert-deftest minh-modeline/refresh-without-file-has-no-branch ()
  (with-temp-buffer
    (vc-refresh-state)
    (should-not prot-modeline--branch)))

(ert-deftest minh-modeline/vc-refresh-drops-cached-project-segment ()
  (let ((dir (file-name-as-directory (make-temp-file "minh-modeline-project" t))))
    (unwind-protect
        (with-temp-buffer
          (setq default-directory dir)
          (should (equal (substring-no-properties (prot-modeline--project-root))
                         (buffer-name)))
          (make-directory (expand-file-name ".git" dir))
          (prot-modeline--vc-refresh)
          (should (equal (substring-no-properties (prot-modeline--project-root))
                         (file-name-nondirectory (directory-file-name dir)))))
      (delete-directory dir t))))

;;; default mode line

(ert-deftest minh-modeline/mode-line-process-shown-outside-eval ()
  (should (memq 'mode-line-process (default-value 'mode-line-format))))

(ert-deftest minh-modeline/project-segment-face ()
  (with-temp-buffer
    (should (eq (get-text-property 0 'face (prot-modeline--project-root))
                'font-lock-function-name-face))))

;;; clock

(defun minh-modeline-tests--clock ()
  "Evaluate the clock construct, the leftmost visible element of the default mode line."
  (eval (cadr (nth 1 (default-value 'mode-line-format))) t))

(ert-deftest minh-modeline/clock-starts-on-first-input ()
  (should (memq #'display-time-mode (bound-and-true-p doom-first-input-hook))))

(ert-deftest minh-modeline/clock-shows-only-the-time-in-the-selected-window ()
  (should-not (minh-modeline-tests--clock))
  (let ((global-mode-string global-mode-string))
    (unwind-protect
        (progn
          (display-time-mode 1)
          (should (string-match-p "\\`[0-2][0-9]:[0-5][0-9] \\'" (minh-modeline-tests--clock)))
          (cl-letf (((symbol-function 'mode-line-window-selected-p) #'ignore))
            (should-not (minh-modeline-tests--clock))))
      (display-time-mode -1))))

;;; minh-modeline-tests.el ends here
