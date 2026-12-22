;;; mod-java-js-tests.el --- lang/java class detection, lang/javascript npm path helper -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'project)

(load (expand-file-name "../test-helper.el" (file-name-directory (or load-file-name buffer-file-name))) nil t)
(defconst mjj--root th-root)

(th-load-core)
(load (expand-file-name "lisp/lib/projects.el" mjj--root) nil t)
(load (expand-file-name "lisp/lib/buffers.el" mjj--root) nil t)
(load (expand-file-name "modules/lang/java/autoload/java.el" mjj--root) nil t)
(load (expand-file-name "modules/lang/javascript/autoload.el" mjj--root) nil t)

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

;;; +java-current-class

(ert-deftest mod-java/class-in-special-buffer-is-a-placeholder ()
  (with-temp-buffer
    (rename-buffer "*scratch-java*" t)
    (should (equal (+java-current-class) "{ClassName}"))))

(ert-deftest mod-java/class-rejects-other-modes ()
  (mjj--with-project root
    (mjj--in-java-file root "src/A.java" 'text-mode
      (should-error (+java-current-class) :type 'user-error))))

(ert-deftest mod-java/class-is-file-base-name ()
  (mjj--with-project root
    (mjj--in-java-file root "src/main/java/a/MyClass.java" 'java-ts-mode
      (should (equal (+java-current-class) "MyClass")))))

(ert-deftest mod-java/class-needs-a-file ()
  (with-temp-buffer
    (setq major-mode 'java-mode)
    (rename-buffer "plain-java" t)
    (should-error (+java-current-class) :type 'user-error)))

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
