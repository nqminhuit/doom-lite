;;; minh-find-file-tests.el --- ERT tests for file candidates, m/find-file and gis/find-modified-files -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(th-load-core)

;; `doom-fd-executable' is defined by Doom, not by the -Q load path.
(defvar doom-fd-executable nil)

(load (expand-file-name "../config-dir.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(load (expand-file-name "utils/autoload.el" (concat (tcd-config-dir) "modules/minh/")) nil t)
(load (expand-file-name "gis/autoload/transients.el" (concat (tcd-config-dir) "modules/minh/")) nil t)

;; The function requires `consult', which is not on the -Q load-path.
(unless (locate-library "consult") (provide 'consult))

;; Keep every test away from a real gis.
(setq gis-program "/nonexistent/gis")

(defconst minh-find-file-test--width 40)
;; `m--align-separate` leaves one column of the budget unused; the display is one narrower.
(defconst minh-find-file-test--shown-width (1- minh-find-file-test--width))

(defun minh-find-file-test--cand (base dir)
  "Return the candidate string `m-get-file-names' builds for BASE in DIR."
  (concat base m--file-name-separator dir))

(defun minh-find-file-test--affix (cand)
  "Return the `m-file-name-affix' result for CAND, with the column width stubbed."
  (cl-letf (((symbol-function 'm--completion-column-width)
             (lambda () minh-find-file-test--width)))
    (funcall (m-file-name-affix) cand)))

(defun minh-find-file-test--display (cand)
  (car (minh-find-file-test--affix cand)))

;;; m-file-name-affix

(ert-deftest minh-find-file/affix-returns-aligned-display-and-two-empty-strings ()
  (let ((result (minh-find-file-test--affix (minh-find-file-test--cand "a.el" "src/"))))
    (should (= (length result) 3))
    (should (string-match-p "\\`a\\.el +src/\\'" (car result)))
    (should (= (string-width (car result)) minh-find-file-test--shown-width))
    (should (equal (cdr result) '("" "")))))

(ert-deftest minh-find-file/affix-faces-only-the-directory ()
  (let* ((display (minh-find-file-test--display (minh-find-file-test--cand "a.el" "src/")))
         (dir-start (- (length display) (length "src/"))))
    (should-not (get-text-property 0 'face display))
    (should (memq 'font-lock-comment-face
                  (ensure-list (get-text-property dir-start 'face display))))))

(ert-deftest minh-find-file/affix-keeps-cjk-base-name-within-the-width ()
  (let ((display (minh-find-file-test--display (minh-find-file-test--cand "日本.txt" "docs/"))))
    (should (string-prefix-p "日本.txt " display))
    (should (string-suffix-p " docs/" display))
    (should (= (string-width display) minh-find-file-test--shown-width))))

(ert-deftest minh-find-file/affix-keeps-spaces-in-base-name-and-directory ()
  (let ((display (minh-find-file-test--display (minh-find-file-test--cand "my file.el" "src dir/"))))
    (should (string-prefix-p "my file.el " display))
    (should (string-suffix-p " src dir/" display))))

(ert-deftest minh-find-file/affix-shows-both-in-full-when-wider-than-the-column ()
  (let* ((base "a-very-long-base-name-that-fills-the-whole-column.el")
         (dir "some/deeply/nested/directory/path/")
         (display (minh-find-file-test--display (minh-find-file-test--cand base dir))))
    (should (equal display (concat base " " dir)))))

(ert-deftest minh-find-file/affix-keeps-completion-face-on-the-base-name ()
  (let* ((cand (concat (propertize "a." 'face 'consult-highlight-match) "el"
                       m--file-name-separator "src/"))
         (display (minh-find-file-test--display cand)))
    (should (eq (get-text-property 0 'face display) 'consult-highlight-match))
    (should (eq (get-text-property 1 'face display) 'consult-highlight-match))))

(ert-deftest minh-find-file/affix-leaves-a-candidate-without-separator-unchanged ()
  (let ((result (minh-find-file-test--affix "README.md")))
    (should (equal (car result) "README.md"))))

(ert-deftest minh-find-file/affix-does-not-modify-the-candidate ()
  (let* ((cand (concat (propertize "a.el" 'face 'consult-highlight-match)
                       m--file-name-separator "src/"))
         (copy (copy-sequence cand)))
    (minh-find-file-test--affix cand)
    (should (equal-including-properties cand copy))))

(ert-deftest minh-find-file/affix-computes-the-width-once-per-call ()
  (let ((calls 0))
    (cl-letf (((symbol-function 'm--completion-column-width)
               (lambda () (cl-incf calls) minh-find-file-test--width)))
      (let ((annotate (m-file-name-affix)))
        (should (= calls 1))
        (dolist (base '("a.el" "b.el" "c.el"))
          (funcall annotate (minh-find-file-test--cand base "src/")))
        (should (= calls 1))))))

;;; m--consult-read-files

(ert-deftest minh-find-file/consult-read-files-sorts-by-history-then-alpha ()
  (let (seen-sort seen-args)
    (cl-letf (((symbol-function 'consult--read)
               (lambda (cands &rest options)
                 (setq seen-sort vertico-sort-function
                       seen-args (cons cands options))
                 'picked)))
      (let ((vertico-sort-function 'old-sort))
        (should (eq (m--consult-read-files '("x" "y") :prompt "P: ") 'picked))
        (should (eq seen-sort 'vertico-sort-history-alpha))
        (should (eq vertico-sort-function 'old-sort))))
    (should (equal seen-args '(("x" "y") :prompt "P: ")))))

;;; m--fd-executable

(ert-deftest minh-find-file/fd-executable-prefers-doom-setting ()
  (let ((doom-fd-executable "fdfind"))
    (cl-letf (((symbol-function 'executable-find) (lambda (_) "/usr/bin/fd")))
      (should (equal (m--fd-executable) "fdfind")))))

(ert-deftest minh-find-file/fd-executable-finds-fd ()
  (let ((doom-fd-executable nil))
    (cl-letf (((symbol-function 'executable-find)
               (lambda (name) (and (equal name "fd") "/usr/bin/fd"))))
      (should (equal (m--fd-executable) "fd")))))

(ert-deftest minh-find-file/fd-executable-finds-fdfind ()
  (let ((doom-fd-executable nil))
    (cl-letf (((symbol-function 'executable-find)
               (lambda (name) (and (equal name "fdfind") "/usr/bin/fdfind"))))
      (should (equal (m--fd-executable) "fdfind")))))

(ert-deftest minh-find-file/fd-executable-signals-when-missing ()
  (let ((doom-fd-executable nil))
    (cl-letf (((symbol-function 'executable-find) (lambda (_) nil)))
      (should (string-match-p
               "fd"
               (cadr (should-error (m--fd-executable) :type 'user-error)))))))

;;; m/find-file

(defmacro minh-find-file-test--with-project (root fd-output &rest body)
  "Run BODY with ROOT as the project, `m--call' printing FD-OUTPUT, and `find-file' recording."
  (declare (indent 2))
  `(let ((doom-fd-executable "fd") (opened nil))
     (cl-letf (((symbol-function 'project-current) (lambda (&rest _) 'project))
               ((symbol-function 'project-root) (lambda (_) ,root))
               ((symbol-function 'm--call) (lambda (&rest _) ,fd-output))
               ((symbol-function 'find-file) (lambda (file &rest _) (setq opened file))))
       ,@body)))

(ert-deftest minh-find-file/find-file-opens-the-file-picked-from-its-directory ()
  (let* ((root (file-name-as-directory (make-temp-file "minh-find-file" t)))
         (src (expand-file-name "src/a.el" root))
         (lib (expand-file-name "lib/a.el" root)))
    (unwind-protect
        (minh-find-file-test--with-project root (concat src "\n" lib "\n")
          (let (annotate)
            (cl-letf (((symbol-function 'consult--read)
                       (lambda (cands &rest options)
                         (let ((lookup (cadr (memq :lookup options))))
                           (setq annotate (cadr (memq :annotate options)))
                           (should (member (minh-find-file-test--cand "a.el" "lib/") (mapcar #'car cands)))
                           (funcall lookup (minh-find-file-test--cand "a.el" "lib/") nil nil)))))
              (m/find-file)
              (should (functionp annotate))
              (should (equal opened lib)))))
      (delete-directory root t))))

(ert-deftest minh-find-file/find-file-signals-without-fd-before-the-project ()
  (let ((doom-fd-executable nil) (asked nil))
    (cl-letf (((symbol-function 'executable-find) (lambda (_) nil))
              ((symbol-function 'project-current) (lambda (&rest _) (setq asked t) nil)))
      (should-error (m/find-file) :type 'user-error)
      (should-not asked))))

;;; gis/find-modified-files

(defun minh-find-file-test--group-fn (files)
  "Run `gis/find-modified-files' over FILES and return its `:group' function."
  (let* ((root (file-name-as-directory (make-temp-file "minh-gis" t)))
         (group nil))
    (unwind-protect
        (cl-letf (((symbol-function 'gis--get-gis-marker) (lambda () root))
                  ((symbol-function 'process-lines) (lambda (&rest _) files))
                  ((symbol-function 'consult--read)
                   (lambda (_cands &rest options)
                     (setq group (cadr (memq :group options)))
                     nil)))
          (should-error (gis/find-modified-files) :type 'user-error)
          group)
      (delete-directory root t))))

(defun minh-find-file-test--group-both-ways (group raw)
  "Return GROUP's title for RAW, and for RAW's displayed form under `m-file-name-affix'."
  (let* ((cand (car (cl-find-if (lambda (c) (equal (cdr c) raw))
                                (m-get-file-names (list raw) default-directory))))
         (shown (car (minh-find-file-test--affix cand))))
    (list (funcall group cand nil) (funcall group shown nil))))

(ert-deftest minh-find-file/group-titles-a-nested-file-by-its-module ()
  (let* ((group (minh-find-file-test--group-fn '("api/src/a.el")))
         (titles (minh-find-file-test--group-both-ways group "api/src/a.el")))
    (should (equal titles '("API" "API")))))

(ert-deftest minh-find-file/group-titles-a-path-with-a-space-by-its-module ()
  (let* ((group (minh-find-file-test--group-fn '("web/b c.el")))
         (titles (minh-find-file-test--group-both-ways group "web/b c.el")))
    (should (equal titles '("WEB" "WEB")))))

(ert-deftest minh-find-file/group-puts-module-root-files-under-slash ()
  (let* ((group (minh-find-file-test--group-fn '("README.md")))
         (titles (minh-find-file-test--group-both-ways group "README.md")))
    (should (equal titles '("/" "/")))))

(ert-deftest minh-find-file/group-returns-the-candidate-when-transforming ()
  (let ((group (minh-find-file-test--group-fn '("api/src/a.el"))))
    (should (equal (funcall group "a.el\tapi/src/" t) "a.el\tapi/src/"))))

;;; minh-find-file-tests.el ends here
