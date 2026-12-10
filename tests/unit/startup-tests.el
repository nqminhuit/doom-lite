;;; startup-tests.el --- plain startup buffer -*- lexical-binding: t; -*-

(require 'ert)
(require 'calendar)
(require 'cl-lib)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(defconst st--root th-root)

(load (expand-file-name "tests/config-dir.el" st--root) nil t)
(tcd-load "modules/minh/dashboard/config.el")

(defmacro st--with-buffer (&rest body)
  "Run BODY, then kill the startup buffer."
  `(progn
     (tcd-config-dir)
     (unwind-protect (progn ,@body)
       (when (get-buffer m-startup-buffer-name)
         (kill-buffer m-startup-buffer-name)))))

(defun st--buffer-string-no-props ()
  (buffer-substring-no-properties (point-min) (point-max)))

(defun st--display-at (pos)
  (get-text-property pos 'display))

(ert-deftest startup-insert-centered-ascii ()
  (tcd-config-dir)
  (with-temp-buffer
    (m--insert-centered "abcdef")
    (should (equal (st--buffer-string-no-props) " abcdef\n"))
    (should (equal (st--display-at 1) '(space :align-to (- center 3))))))

(ert-deftest startup-insert-centered-uses-string-width ()
  (tcd-config-dir)
  (let* ((line "🗓️ November 2026")
         (n (/ (string-width line) 2)))
    (should-not (= (string-width line) (length line)))
    (with-temp-buffer
      (m--insert-centered line)
      (should (equal (st--buffer-string-no-props) (concat " " line "\n")))
      (should (equal (st--display-at 1) `(space :align-to (- center ,n)))))))

(ert-deftest startup-insert-centered-multiple-lines ()
  (tcd-config-dir)
  (with-temp-buffer
    (m--insert-centered "a" "b")
    (should (equal (st--buffer-string-no-props) " a\n b\n"))))

(ert-deftest startup-buffer-state ()
  (st--with-buffer
   (let ((buf (m-startup-buffer)))
     (should (buffer-live-p buf))
     (should (equal (buffer-name buf) m-startup-buffer-name))
     (with-current-buffer buf
       (should (eq major-mode 'm-startup-mode))
       (should buffer-read-only)
       (should-not mode-line-format)
       (should-not hl-line-mode)
       (should-not (derived-mode-p 'prog-mode 'text-mode 'conf-mode 'special-mode))))))

(ert-deftest startup-buffer-contents ()
  (st--with-buffer
   (with-current-buffer (m-startup-buffer)
     (let ((s (st--buffer-string-no-props))
           (now (decode-time (current-time))))
       (should (string-match-p (regexp-quote "|_____|") s))
       (should (string-match-p "packages" s))
       (should (string-match-p (regexp-quote (calendar-month-name (nth 4 now))) s))
       (should (string-match-p (number-to-string (nth 5 now)) s))))))

(ert-deftest startup-buffer-rebuild-is-idempotent ()
  (st--with-buffer
   (let ((first (m-startup-buffer))
         size)
     (setq size (buffer-size first))
     (let ((second (m-startup-buffer)))
       (should (eq first second))
       (should (= size (buffer-size second)))
       (with-current-buffer second
         (should (= 1 (how-many (regexp-quote "|_____|") (point-min) (point-max)))))))))

(ert-deftest startup-today-is-highlighted ()
  (st--with-buffer
   (with-current-buffer (m-startup-buffer)
     (let ((pos (point-min)) found)
       (while (and (not found) (setq pos (next-single-property-change pos 'face)))
         (when (equal (get-text-property pos 'face) '(:inverse-video t))
           (setq found (string-trim
                        (buffer-substring-no-properties
                         pos (next-single-property-change pos 'face))))))
       (should (equal found (number-to-string (nth 3 (decode-time (current-time))))))))))

(defun st--valid-face-p (face)
  "Non-nil if FACE is a face spec Emacs can render without an invalid-face error."
  (cond ((symbolp face) (facep face))
        ((consp face) (or (keywordp (car face))
                          (cl-every (lambda (f) (or (not (symbolp f)) (facep f))) face)))))

(ert-deftest startup-buffer-faces-are-defined ()
  (st--with-buffer
   (with-current-buffer (m-startup-buffer)
     (let ((pos (point-min)))
       (while (setq pos (next-single-property-change pos 'face))
         (let ((face (get-text-property pos 'face)))
           (when face
             (should (st--valid-face-p face)))))))))

(ert-deftest startup-initial-buffer-choice ()
  (tcd-config-dir)
  (should (eq initial-buffer-choice #'m-startup-buffer)))

;;; the startup calendar

(defun st--calendar-text (time)
  "Text of `m--startup-calendar' with `current-time' returning TIME."
  (cl-letf (((symbol-function 'current-time) (lambda () time)))
    (with-temp-buffer
      (m--startup-calendar)
      (st--buffer-string-no-props))))

(defun st--calendar-layout-check (time month-name first-day last-day)
  "Check the grid for TIME: MONTH-NAME heads it, day 1 sits in column FIRST-DAY, LAST-DAY ends it."
  (let* ((text (st--calendar-text time))
         (lines (split-string text "\n"))
         (header-idx (cl-position-if (lambda (l) (string-match-p "Su +Mo" l)) lines))
         (first-row (nth (1+ header-idx) lines))
         (tokens (split-string text)))
    (should (string-match-p (regexp-quote month-name) text))
    ;; Each cell is 4 wide; the day is right-aligned in its cell, after the one-space indent.
    (should (= (string-match "\\b1\\b" first-row) (+ 1 (* 4 first-day) 2)))
    (should (equal (car (last tokens)) last-day))
    (should-not (member (number-to-string (1+ (string-to-number last-day))) tokens))))

(ert-deftest dashboard/calendar-does-not-load-calendar ()
  (let* ((home (file-name-as-directory (make-temp-file "st-home" t)))
         (file (expand-file-name "modules/minh/dashboard/config.el" (tcd-config-dir)))
         (form (format "(progn (load %S nil t) (with-temp-buffer (m--startup-calendar)) (princ (concat \"CALENDAR=\" (if (featurep 'calendar) \"t\" \"nil\"))))" file))
         (default-directory home)
         (process-environment (cons (concat "HOME=" home) process-environment)))
    (unwind-protect
        (with-temp-buffer
          (should (eql 0 (call-process (expand-file-name invocation-name invocation-directory)
                                       nil t nil "-Q" "--batch" "--eval" form)))
          (should (string-match-p "CALENDAR=nil" (buffer-string))))
      (delete-directory home t))))

(ert-deftest dashboard/calendar-layout-2026-03 ()
  ;; 2026-03-01 is a Sunday; March has 31 days.
  (st--calendar-layout-check (encode-time (list 0 0 12 15 3 2026))
                             "March 2026" 0 "31"))

(ert-deftest dashboard/calendar-layout-2024-02 ()
  ;; 2024-02-01 is a Thursday; leap February has 29 days.
  (st--calendar-layout-check (encode-time (list 0 0 12 10 2 2024))
                             "February 2024" 4 "29"))

;;; glyph fallbacks

(defconst st--clock-glyph (string #x1F552))
(defconst st--calendar-glyph (string #x1F5D3))
(defconst st--vs16 (string #xFE0F))

(ert-deftest dashboard/glyph-fallbacks ()
  (unless (fboundp 'm--glyph)
    (load (expand-file-name "modules/minh/utils/autoload.el" (tcd-config-dir)) nil t))
  (let ((m--glyph-cache (make-hash-table :test #'equal)))
    (cl-letf (((symbol-function 'char-displayable-p) (lambda (_char) nil)))
      (let ((text (st--calendar-text (encode-time (list 0 0 12 15 3 2026)))))
        (should-not (string-search st--clock-glyph text))
        (should-not (string-search st--calendar-glyph text))
        (should-not (string-search st--vs16 text))
        (should (string-search "March" text))
        (should (string-search "2026" text))))))

(ert-deftest dashboard/glyph-emoji-without-utils ()
  ;; Loaded alone, `m--glyph' is unbound and the emoji are kept.
  (let* ((home (file-name-as-directory (make-temp-file "st-home" t)))
         (file (expand-file-name "modules/minh/dashboard/config.el" (tcd-config-dir)))
         (form (concat "(progn (load " (prin1-to-string file) " nil t)"
                       " (with-temp-buffer (m--startup-calendar)"
                       " (let ((s (buffer-string)))"
                       " (princ (format \"CLOCK=%s HEADING=%s FE0F=%s\""
                       " (and (string-search (string #x1F552) s) t)"
                       " (and (string-search (string #x1F5D3) s) t)"
                       " (and (string-search (string #xFE0F) s) t))))))"))
         (default-directory home)
         (process-environment (cons (concat "HOME=" home) process-environment)))
    (unwind-protect
        (with-temp-buffer
          (should (eql 0 (call-process (expand-file-name invocation-name invocation-directory)
                                       nil t nil "-Q" "--batch" "--eval" form)))
          (should (string-match-p "CLOCK=t HEADING=t FE0F=nil" (buffer-string))))
      (delete-directory home t))))

;;; startup-tests.el ends here
