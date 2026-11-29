;;; mod-ghostel-tests.el --- term/ghostel buffer naming and popup toggling -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'project)

(defconst mgh--root
  (expand-file-name "../../" (file-name-directory (or load-file-name buffer-file-name))))

(load (expand-file-name "lisp/doom-lib.el" mgh--root) nil t)
(load (expand-file-name "lisp/lib/projects.el" mgh--root) nil t)
(load (expand-file-name "modules/term/ghostel/autoload.el" mgh--root) nil t)

(defvar mgh--created nil "Buffers made by the stubbed ghostel commands, newest first.")
(defvar mgh--dirs nil "`default-directory' seen by each stubbed ghostel call, newest first.")

(defmacro mgh--with-project (root name &rest body)
  "Run BODY with ROOT a temp project dir called NAME and `default-directory' set to it."
  (declare (indent 2))
  `(let* ((base (file-name-as-directory (file-truename (make-temp-file "mgh" t))))
          (,root (file-name-as-directory (expand-file-name ,name base)))
          (project-find-functions (list (lambda (_) (cons 'transient ,root))))
          (default-directory ,root))
     (make-directory ,root)
     (unwind-protect (progn ,@body)
       (delete-directory base t))))

(defmacro mgh--without-project (dir &rest body)
  "Run BODY in DIR (a fresh temp dir) where no project is detected."
  (declare (indent 1))
  `(let* ((,dir (file-name-as-directory (file-truename (make-temp-file "mgh" t))))
          (project-find-functions nil)
          (default-directory ,dir))
     (unwind-protect (progn ,@body)
       (delete-directory ,dir t))))

(defmacro mgh--with-fake-ghostel (&rest body)
  "Run BODY with `ghostel' and `ghostel-new' replaced by buffer creators; clean up after."
  (declare (indent 0))
  `(let ((mgh--created nil) (mgh--dirs nil))
     (unwind-protect
         (cl-letf (((symbol-function 'ghostel)
                    (lambda ()
                      (push default-directory mgh--dirs)
                      (let ((b (get-buffer-create (bound-and-true-p ghostel-buffer-name))))
                        (push b mgh--created)
                        (switch-to-buffer b)
                        b)))
                   ((symbol-function 'ghostel-new)
                    (lambda ()
                      (push default-directory mgh--dirs)
                      (let ((b (generate-new-buffer "*ghostel-new*")))
                        (push b mgh--created)
                        b))))
           ,@body)
       (mapc #'kill-buffer (cl-remove-if-not #'buffer-live-p mgh--created))
       (delete-other-windows))))

;;; +ghostel--buffer-name

(ert-deftest mod-ghostel/buffer-name-defaults ()
  (should (equal (+ghostel--buffer-name) "*ghostel<main>*")))

(ert-deftest mod-ghostel/buffer-name-prefix-and-suffix ()
  (should (equal (+ghostel--buffer-name "doom:" "-popup") "*doom:ghostel-popup<main>*")))

(ert-deftest mod-ghostel/buffer-name-uses-workspace-when-available ()
  (cl-letf (((symbol-function '+workspace-current-name) (lambda () "ws2")))
    (should (equal (+ghostel--buffer-name nil nil) "*ghostel<ws2>*"))))

(ert-deftest mod-ghostel/buffer-name-includes-project-name ()
  (mgh--with-project root "myproj"
    (should (equal (+ghostel--buffer-name "doom:" "-popup" t)
                   "*doom:ghostel-popup:myproj<main>*"))
    (should (equal (+ghostel--buffer-name) "*ghostel<main>*"))))

(ert-deftest mod-ghostel/buffer-name-outside-project-uses-directory-name ()
  (mgh--without-project dir
    (should (equal (+ghostel--buffer-name nil nil t)
                   (format "*ghostel:%s<main>*"
                           (file-name-nondirectory (directory-file-name dir)))))))

;;; +ghostel/here

(ert-deftest mod-ghostel/here-opens-at-project-root ()
  (mgh--with-fake-ghostel
    (mgh--with-project root "proj"
      (make-directory (expand-file-name "sub" root))
      (let ((default-directory (expand-file-name "sub/" root)))
        (should (bufferp (+ghostel/here nil)))
        (should (equal (car mgh--dirs) root))))))

(ert-deftest mod-ghostel/here-prefix-keeps-current-directory ()
  (mgh--with-fake-ghostel
    (mgh--with-project root "proj"
      (let ((default-directory (file-name-as-directory (expand-file-name "sub" root))))
        (make-directory default-directory)
        (+ghostel/here '(4))
        (should (equal (car mgh--dirs) default-directory))))))

(ert-deftest mod-ghostel/here-outside-project-uses-current-directory ()
  (mgh--with-fake-ghostel
    (mgh--without-project dir
      (+ghostel/here nil)
      (should (equal (car mgh--dirs) dir)))))

;;; +ghostel/toggle

(ert-deftest mod-ghostel/toggle-opens-dedicated-popup-named-for-project ()
  (mgh--with-fake-ghostel
    (mgh--with-project root "myproj"
      (let ((buf (+ghostel/toggle)))
        (should (equal (buffer-name buf) "*doom:ghostel-popup:myproj<main>*"))
        (should (equal (car mgh--dirs) root))
        (should (window-dedicated-p (get-buffer-window buf)))
        (should (null (buffer-local-value 'ghostel-buffer-name-function buf)))))))

(ert-deftest mod-ghostel/toggle-again-closes-the-popup-window ()
  (mgh--with-fake-ghostel
    (mgh--with-project root "myproj"
      (let ((buf (+ghostel/toggle)))
        (select-window (split-window (get-buffer-window buf)))
        (switch-to-buffer (get-buffer-create "*scratch*"))
        (+ghostel/toggle)
        (should-not (get-buffer-window buf))
        (should (buffer-live-p buf))
        (should (= 1 (length mgh--created)))))))

(ert-deftest mod-ghostel/toggle-with-prefix-recreates-the-buffer ()
  (mgh--with-fake-ghostel
    (mgh--with-project root "myproj"
      (let* ((old (+ghostel/toggle))
             (old-win (get-buffer-window old)))
        ;; Keep a second window so the old popup window can be deleted.
        (select-window (split-window old-win))
        (switch-to-buffer (get-buffer-create "*scratch*"))
        (let ((new (+ghostel/toggle '(4))))
          (should (buffer-live-p new))
          (should-not (eq old new))
          (should-not (buffer-live-p old))
          (should-not (window-live-p old-win)))))))

;;; mod-ghostel-tests.el ends here
