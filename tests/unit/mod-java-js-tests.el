;;; mod-java-js-tests.el --- lang/java package/class detection, lang/javascript npm helpers -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'project)
;; java.el calls `string-remove-suffix' without requiring subr-x; -Q does not preload it.
(require 'subr-x)

(defconst mjj--root
  (expand-file-name "../../" (file-name-directory (or load-file-name buffer-file-name))))

(load (expand-file-name "lisp/doom-lib.el" mjj--root) nil t)
(load (expand-file-name "lisp/lib/projects.el" mjj--root) nil t)
(load (expand-file-name "lisp/lib/buffers.el" mjj--root) nil t)
(load (expand-file-name "modules/lang/java/autoload/java.el" mjj--root) nil t)
(load (expand-file-name "modules/lang/javascript/autoload.el" mjj--root) nil t)

;; Same default as modules/lang/java/config.el.
(defvar +java-project-package-roots (list "java/" "test/" "main/" "src/" 1))

(defmacro mjj--with-project (root &rest body)
  "Run BODY with ROOT a fresh temp project dir (true name, trailing slash), `default-directory' there."
  (declare (indent 1))
  `(let* ((,root (file-name-as-directory (file-truename (make-temp-file "mjj" t))))
          (project-find-functions (list (lambda (_) (cons 'transient ,root))))
          (default-directory ,root))
     (unwind-protect (progn ,@body)
       (delete-directory ,root t))))

(defun mjj--touch (root rel)
  "Create file REL under ROOT (and its dirs); return its absolute path."
  (let ((f (expand-file-name rel root)))
    (make-directory (file-name-directory f) t)
    (write-region "" nil f)
    f))

(defmacro mjj--in-java-file (root rel mode &rest body)
  "Run BODY in a temp buffer visiting REL under ROOT in MODE's stead (major-mode is only set)."
  (declare (indent 3))
  `(let ((file (mjj--touch ,root ,rel)))
     (with-temp-buffer
       (setq buffer-file-name file
             default-directory (file-name-directory file)
             major-mode ,mode)
       ,@body)))

;;; +java-current-package / +java-current-class

(ert-deftest mod-java/package-from-src-main-java ()
  (mjj--with-project root
    (mjj--in-java-file root "src/main/java/net/acme/game/MyClass.java" 'java-mode
      (should (equal (+java-current-package) "net.acme.game")))))

(ert-deftest mod-java/package-from-test-root-in-ts-mode ()
  (mjj--with-project root
    (mjj--in-java-file root "mod/src/test/java/com/x/FooTest.java" 'java-ts-mode
      (should (equal (+java-current-package) "com.x")))))

(ert-deftest mod-java/package-root-dir-without-subpackage-is-empty ()
  ;; A file directly under the source root gets a user-error instead of the default package.
  :expected-result :failed
  (mjj--with-project root
    (mjj--in-java-file root "src/main/java/Top.java" 'java-mode
      (should (equal (+java-current-package) "")))))

(ert-deftest mod-java/package-from-src-when-no-java-dir ()
  (mjj--with-project root
    (mjj--in-java-file root "src/org/y/Z.java" 'java-mode
      (should (equal (+java-current-package) "org.y")))))

(ert-deftest mod-java/package-falls-back-to-integer-depth ()
  ;; The depth branch keeps the class name ("org.y.Z"); the named-root branch drops it.
  :expected-result :failed
  (mjj--with-project root
    (mjj--in-java-file root "app/org/y/Z.java" 'java-mode
      (should (equal (+java-current-package) "org.y")))))

(ert-deftest mod-java/package-in-special-buffer-is-a-placeholder ()
  (with-temp-buffer
    (rename-buffer "*scratch-java*" t)
    (should (equal (+java-current-package) "{PackageName}"))
    (should (equal (+java-current-class) "{ClassName}"))))

(ert-deftest mod-java/package-and-class-reject-other-modes ()
  (mjj--with-project root
    (mjj--in-java-file root "src/A.java" 'text-mode
      (should-error (+java-current-package) :type 'user-error)
      (should-error (+java-current-class) :type 'user-error))))

(ert-deftest mod-java/package-outside-project-cannot-be-deduced ()
  (let ((project-find-functions nil)
        (file (make-temp-file "mjj" nil ".java")))
    (unwind-protect
        (with-temp-buffer
          (setq buffer-file-name file
                default-directory (file-name-directory file)
                major-mode 'java-mode)
          (should-error (+java-current-package) :type 'user-error))
      (delete-file file))))

(ert-deftest mod-java/class-is-file-base-name ()
  (mjj--with-project root
    (mjj--in-java-file root "src/main/java/a/MyClass.java" 'java-ts-mode
      (should (equal (+java-current-class) "MyClass")))))

(ert-deftest mod-java/class-needs-a-file ()
  (with-temp-buffer
    (setq major-mode 'java-mode)
    (rename-buffer "plain-java" t)
    (should-error (+java-current-class) :type 'user-error)))

;;; +javascript-npm-conf

(defconst mjj--pkg "package.json")

(defmacro mjj--clean-npm-cache (&rest body)
  (declare (indent 0))
  `(progn (clrhash +javascript-npm-conf) (unwind-protect (progn ,@body) (clrhash +javascript-npm-conf))))

(ert-deftest mod-js/npm-conf-reads-package-json ()
  (mjj--clean-npm-cache
    (mjj--with-project root
      (write-region "{\"name\":\"demo\",\"scripts\":{\"test\":\"jest\"}}" nil (expand-file-name mjj--pkg root))
      (let ((conf (+javascript-npm-conf)))
        (should (equal (alist-get 'name conf) "demo"))
        (should (equal (alist-get 'test (alist-get 'scripts conf)) "jest"))))))

(ert-deftest mod-js/npm-conf-caches-until-refreshed ()
  (mjj--clean-npm-cache
    (mjj--with-project root
      (let ((file (expand-file-name mjj--pkg root)))
        (write-region "{\"name\":\"one\"}" nil file)
        (should (equal (alist-get 'name (+javascript-npm-conf root)) "one"))
        (write-region "{\"name\":\"two\"}" nil file)
        (should (equal (alist-get 'name (+javascript-npm-conf root)) "one"))
        (should (equal (alist-get 'name (+javascript-npm-conf root t)) "two"))
        (should (equal (alist-get 'name (+javascript-npm-conf root)) "two"))))))

(ert-deftest mod-js/npm-conf-without-package-json-is-nil-and-uncached ()
  (mjj--clean-npm-cache
    (mjj--with-project root
      (should-not (+javascript-npm-conf root))
      (should (zerop (hash-table-count +javascript-npm-conf)))
      (write-region "{\"name\":\"late\"}" nil (expand-file-name mjj--pkg root))
      (should (equal (alist-get 'name (+javascript-npm-conf root)) "late")))))

;;; +javascript-add-npm-path-h

(ert-deftest mod-js/add-npm-path-adds-nearest-node-modules-bin ()
  (mjj--with-project root
    (make-directory (expand-file-name "node_modules/.bin" root) t)
    (make-directory (expand-file-name "pkg/src" root) t)
    (with-temp-buffer
      (setq default-directory (expand-file-name "pkg/src/" root))
      (let ((global-exec-path exec-path))
        (+javascript-add-npm-path-h)
        (should (equal (car exec-path) (expand-file-name "node_modules/.bin/" root)))
        (should (local-variable-p 'exec-path))
        (should (equal (default-value 'exec-path) global-exec-path))))))

(ert-deftest mod-js/add-npm-path-twice-adds-once ()
  (mjj--with-project root
    (make-directory (expand-file-name "node_modules" root))
    (with-temp-buffer
      (+javascript-add-npm-path-h)
      (+javascript-add-npm-path-h)
      (should (= 1 (cl-count (expand-file-name "node_modules/.bin/" root) exec-path :test #'equal))))))

(ert-deftest mod-js/add-npm-path-without-node-modules-leaves-exec-path ()
  (mjj--with-project root
    (with-temp-buffer
      (+javascript-add-npm-path-h)
      (should-not (local-variable-p 'exec-path)))))

;;; mod-java-js-tests.el ends here
