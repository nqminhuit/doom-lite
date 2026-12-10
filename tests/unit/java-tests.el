;;; java-tests.el --- ERT tests for the minh java module -*- lexical-binding: t; -*-

;; Run with: tests/run.sh (or emacs --batch -Q -l tests/unit/java-tests.el -f ert-run-tests-batch-and-exit)

(require 'ert)
(require 'cl-lib)
(require 'eglot)

(load (expand-file-name "../config-dir.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(tcd-load "modules/minh/java/config.el")

(defun java-tests--data-dir (contact)
  (cadr (member "-data" contact)))

(defun java-tests--expected (cache-root dir)
  (expand-file-name (file-name-concat cache-root "lsp-cache" (md5 (directory-file-name dir)))))

(defmacro java-tests--with-dirs (&rest body)
  "Run BODY with `dir', `other' and `cache' temp dirs, outside any VCS."
  `(let* ((_ (tcd-config-dir))
          (dir (file-name-as-directory (make-temp-file "java-tests-dir" t)))
          (other (file-name-as-directory (make-temp-file "java-tests-other" t)))
          (cache (file-name-as-directory (make-temp-file "java-tests-cache" t)))
          (default-directory dir)
          (user-emacs-directory cache)
          (project-find-functions (list #'project-try-vc)))
     (unwind-protect (progn ,@body)
       (dolist (d (list dir other cache)) (delete-directory d t)))))

(ert-deftest java-contact/lombok-agent-added-when-jar-exists ()
  (java-tests--with-dirs
   (let ((jar (expand-file-name "lombok.jar" dir)))
     (write-region "" nil jar)
     (cl-letf (((symbol-function '+java--lombok-jar) (lambda () jar)))
       (should (member (concat "--jvm-arg=-javaagent:" jar) (+java-jdtls-command-contact nil)))))))

(ert-deftest java-contact/missing-lombok-jar-warns-once-and-omits-agent ()
  (java-tests--with-dirs
   (let ((jar (expand-file-name "missing.jar" dir))
         (+java--lombok-warned nil)
         warnings)
     (cl-letf (((symbol-function '+java--lombok-jar) (lambda () jar))
               ((symbol-function 'display-warning)
                (lambda (_type msg &rest _) (push msg warnings))))
       (dotimes (_ 2)
         (should-not (cl-some (lambda (a) (string-prefix-p "--jvm-arg=-javaagent" a))
                              (+java-jdtls-command-contact nil))))
       (should (= (length warnings) 1))
       (should (string-search jar (car warnings)))))))

(ert-deftest java-contact/no-project-uses-the-file-directory ()
  (java-tests--with-dirs
   (should-not (project-current))
   (should (equal (java-tests--data-dir (+java-jdtls-command-contact nil))
                  (java-tests--expected cache dir)))))

(ert-deftest java-contact/explicit-project-wins ()
  (java-tests--with-dirs
   (should (equal (java-tests--data-dir (+java-jdtls-command-contact nil (cons 'transient other)))
                  (java-tests--expected cache other)))))

(ert-deftest java-init-options/format-style-is-passed-only-when-the-file-exists ()
  (let ((file (make-temp-file "format" nil ".xml")))
    (unwind-protect
        (let ((+java/format-style-file file))
          (should (equal (plist-get (+java--format-options) :settings)
                         `(:url ,(concat "file://" file) :profile "GoogleStyleCustom")))
          (let ((+java/format-style-file "/nonexistent/style.xml"))
            (should (equal (+java--format-options) '(:enabled t)))))
      (delete-file file))))

(ert-deftest java-init-options/debug-bundle-is-omitted-when-the-jar-is-missing ()
  (let ((+java/debug-plugin-jar "/nonexistent/debug.jar"))
    (should (equal (plist-get (+java-jdtls-initialization-options) :bundles) []))))

(ert-deftest java-init-options/debug-bundle-is-passed-when-the-jar-exists ()
  (let* ((jar (make-temp-file "debug" nil ".jar"))
         (+java/debug-plugin-jar jar))
    (unwind-protect
        (should (equal (plist-get (+java-jdtls-initialization-options) :bundles) (vector jar)))
      (delete-file jar))))

(ert-deftest java/jdtls-globals-are-prefixed ()
  (should-not (fboundp 'jdtls-command-contact))
  (should-not (fboundp 'jdtls-initialization-options))
  (should (fboundp '+java-jdtls-command-contact))
  (should (fboundp '+java-jdtls-initialization-options)))
