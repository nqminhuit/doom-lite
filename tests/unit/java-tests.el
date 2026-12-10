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

;;; jdt:// file name handler

(defvar doom-cache-dir)

(defconst java-tests--jdt-uri "jdt://contents/rt.jar/java.lang/String.class?=x")

(defmacro java-tests--with-jdt-server (calls &rest body)
  "Run BODY with a fake eglot server; CALLS collects each class-contents request."
  (declare (indent 1))
  `(let ((doom-cache-dir (file-name-as-directory (make-temp-file "java-tests-jdt" t))))
     (unwind-protect
         (cl-letf (((symbol-function 'eglot-current-server) (lambda () 'fake-server))
                   ((symbol-function 'jsonrpc-request)
                    (lambda (server method params &rest _)
                      (push (list server method params) ,calls)
                      "class String {}")))
           ,@body)
       (delete-directory doom-cache-dir t))))

(defconst java-tests--jdt-maven-uri
  "jdt://contents/guava-33.0.0-jre.jar/com.google.common.collect/ImmutableList.class?=demo/x")

(ert-deftest java/jdt-uri-handler-registered ()
  ;; No `.jar/' in the name, so tramp-archive's regexp cannot compete.
  (should (eq (find-file-name-handler "jdt://contents/java.base/java.util/List.class?=x"
                                      'insert-file-contents)
              '+java/eglot-jdt-uri-handler)))

(ert-deftest java/jdt-maven-uri-routed-after-tramp-archive ()
  (require 'tramp-archive)
  (let (calls)
    (java-tests--with-jdt-server calls
      (let ((path (file-truename java-tests--jdt-maven-uri)))
        (should (string-prefix-p (expand-file-name "eglot-java" doom-cache-dir) path))
        (should (equal (with-temp-buffer (insert-file-contents path) (buffer-string))
                       "class String {}"))
        (should (= (length calls) 1))
        (should (eq (nth 1 (car calls)) :java/classFileContents))
        (should (equal (nth 2 (car calls)) (list :uri java-tests--jdt-maven-uri)))))))

(ert-deftest java/jdt-advice-installed ()
  (require 'tramp-archive)
  (should (advice-member-p #'+java--jdt-before-tramp-archive 'tramp-archive-file-name-handler)))

(ert-deftest java/tramp-archive-still-handles-real-archives ()
  (require 'tramp-archive)
  ;; Without D-Bus/GVFS (e.g. CI) tramp-archive registers no handler.
  (skip-unless tramp-archive-enabled)
  (let (calls)
    (java-tests--with-jdt-server calls
      (should (eq (find-file-name-handler "/tmp/x.jar/foo.txt" 'file-exists-p)
                  'tramp-archive-file-name-handler))
      (should-not (file-exists-p "/tmp/nonexistent-ldt.jar/foo.txt"))
      (should-not calls))))

(ert-deftest java/jdt-uri-handler-fetches-and-caches ()
  (let (calls)
    (java-tests--with-jdt-server calls
      (let ((path (file-truename java-tests--jdt-uri)))
        (should (string-prefix-p (expand-file-name "eglot-java" doom-cache-dir) path))
        (should (equal (with-temp-buffer (insert-file-contents path) (buffer-string))
                       "class String {}"))
        (should (equal (file-truename java-tests--jdt-uri) path))
        (should (= (length calls) 1))
        (should (eq (nth 1 (car calls)) :java/classFileContents))
        (should (equal (nth 2 (car calls)) (list :uri java-tests--jdt-uri)))))))

(ert-deftest java/jdt-uri-handler-unrelated-ops-delegate ()
  (let (calls)
    (java-tests--with-jdt-server calls
      ;; Called directly: dispatch through other handlers (e.g. tramp) depends on load order.
      (should-not (+java/eglot-jdt-uri-handler 'file-directory-p java-tests--jdt-uri))
      ;; The handler fetches a matching class before dispatching on the operation.
      (should (= (length calls) 1)))))

(ert-deftest java/jdt-uri-handler-bad-uri-falls-through ()
  (let ((bad "jdt://contents/rt.jar/java.lang/String.class")
        calls)
    (java-tests--with-jdt-server calls
      (should-not (+java/eglot-jdt-uri-handler 'file-directory-p bad))
      (should-not calls))))

;;; java-tests.el ends here
