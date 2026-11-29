;;; workspaces-tests.el --- tab-bar workspace behavior -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)

(defconst wst--root
  (expand-file-name "../../" (file-name-directory (or load-file-name buffer-file-name))))

(defun wst--path (rel) (expand-file-name rel wst--root))

(load (wst--path "tests/packages-paths.el") nil t)
;; Evil is only needed by the ex-command wrappers; it is absent without synced packages.
(dolist (pkg '("evil" "goto-chg"))
  (let ((dir (tpp-build-dir wst--root pkg)))
    (when (file-directory-p dir) (add-to-list 'load-path dir))))
(load (wst--path "lisp/doom-lib.el") nil t)
(unless (boundp 'doom-profile-state-dir)
  (defvar doom-profile-state-dir (make-temp-file "wst-state" t)))
(load (wst--path "lisp/doom-projects.el") nil t)
(load (wst--path "lisp/lib/projects.el") nil t)
(defvar doom-fallback-buffer-name "*scratch*")
(load (wst--path "lisp/lib/buffers.el") nil t)
(defvar +workspaces-main "main")
(defvar +workspaces-switch-project-function #'ignore)
(load (wst--path "modules/ui/workspaces/autoload/workspaces.el") nil t)
(defconst wst--evil-p (require 'evil nil t))
(when wst--evil-p
  (load (wst--path "modules/ui/workspaces/autoload/evil.el") nil t))
(defvar doom-init-ui-hook nil)

(defvar wst--base nil)

(defun wst--keep-repo-buffers-p ()
  "Refuse to kill buffers visiting this repo's sources.
The kill-all-buffers tests would otherwise kill the source buffers undercover reads at exit, emptying the coverage report for the whole process."
  (not (and buffer-file-name (file-in-directory-p buffer-file-name wst--root))))

(defmacro wst--with-fixture (&rest body)
  "Run BODY in a single `main' tab, with project state isolated from the user's."
  (declare (indent 0))
  `(progn
     (unless (executable-find "git") (ert-skip "git missing"))
     (let* ((wst--base (file-name-as-directory (file-truename (make-temp-file "wst-base" t))))
            ;; Fixtures must live outside `temporary-file-directory' (ignored as a project).
            (temporary-file-directory (file-truename (make-temp-file "wst-tmp" t)))
            (project-list-file (expand-file-name "projects" temporary-file-directory))
            (default-directory wst--base)
            (+workspaces--project-roots nil)
            (tab-bar-show nil)
            (kill-buffer-query-functions
             (cons #'wst--keep-repo-buffers-p kill-buffer-query-functions))
            (+workspaces-switch-project-function #'ignore))
       (unwind-protect
           (progn
             (set-frame-parameter nil 'tabs nil)
             (delete-other-windows)
             ;; Project switches leave a stale default-directory on the shared fallback buffer.
             (with-current-buffer (doom-fallback-buffer) (setq default-directory wst--base))
             (switch-to-buffer "*scratch*")
             (tab-bar-rename-tab "main")
             ,@body)
         (set-frame-parameter nil 'tabs nil)
         (delete-directory wst--base t)
         (delete-directory temporary-file-directory t)))))

(defun wst--repo (rel)
  "Create a git repo at REL under `wst--base'; return its root."
  (let ((root (file-name-as-directory (expand-file-name rel wst--base))))
    (make-directory root t)
    (let ((default-directory root)) (call-process "git" nil nil nil "init" "-q"))
    (file-truename root)))

(defun wst--names () (+workspace-list-names))

(ert-deftest workspaces/project-creates-reuses-recycles ()
  (wst--with-fixture
    (let ((a (wst--repo "a")))
      ;; Recyclable main is renamed, not duplicated.
      (+workspaces-switch-to-project-h a)
      (should (equal (wst--names) '("a")))
      ;; A second project gets its own tab; switching back reuses.
      (let ((b (wst--repo "b")))
        (+workspaces-switch-to-project-h b)
        (should (equal (wst--names) '("a" "b")))
        (+workspaces-switch-to-project-h a)
        (should (equal (wst--names) '("a" "b")))
        (should (equal (+workspace-current-name) "a"))))))

(ert-deftest workspaces/project-adds-tab-when-main-in-use ()
  (wst--with-fixture
    (let ((file (expand-file-name "f.txt" wst--base)))
      (write-region "" nil file)
      (find-file file)
      (+workspaces-switch-to-project-h (wst--repo "a"))
      (should (equal (wst--names) '("main" "a")))
      (kill-buffer (get-file-buffer file)))))

(ert-deftest workspaces/same-basename-distinct-tabs ()
  (wst--with-fixture
    (let ((x (wst--repo "one/app")) (y (wst--repo "two/app")))
      (+workspaces-switch-to-project-h x)
      (+workspaces-switch-to-project-h y)
      (should (= 2 (length (wst--names))))
      (should (equal (+workspace-current-name) "two/app"))
      (+workspaces-switch-to-project-h x)
      (should (equal (+workspace-current-name) "app"))
      (should (= 2 (length (wst--names)))))))

(ert-deftest workspaces/switch-project-function-gets-root ()
  (wst--with-fixture
    (let* ((a (wst--repo "a")) got
           (+workspaces-switch-project-function (lambda (d) (push d got))))
      (+workspaces-switch-to-project-h a)
      (should (equal got (list (file-name-as-directory a)))))))

(ert-deftest workspaces/switch-to-n ()
  (wst--with-fixture
    (+workspace/new) (+workspace/new)
    (should (equal (wst--names) '("main" "#1" "#2")))
    (+workspace/switch-to-0)
    (should (equal (+workspace-current-name) "main"))
    (+workspace/switch-to-2)
    (should (equal (+workspace-current-name) "#2"))
    ;; Out of range: no signal, no change.
    (+workspace/switch-to-7)
    (should (equal (+workspace-current-name) "#2"))
    (+workspace/switch-to-final)
    (should (equal (+workspace-current-name) "#2"))))

(ert-deftest workspaces/new-rename-kill ()
  (wst--with-fixture
    (+workspace/new)
    (+workspace/new)
    (should (equal (wst--names) '("main" "#1" "#2")))
    (+workspace/rename "work")
    (should (equal (wst--names) '("main" "#1" "work")))
    (+workspace/kill "#1")
    (should (equal (wst--names) '("main" "work")))
    (+workspace/new)
    (should (member "#1" (wst--names)))
    ;; Duplicate names are refused.
    (+workspace/new "work")
    (should (= 1 (cl-count "work" (wst--names) :test #'equal)))))

(ert-deftest workspaces/kill-last-keeps-one ()
  (wst--with-fixture
    (+workspace/kill)
    (should (equal (wst--names) '("main")))
    (+workspace/kill "nope")
    (should (equal (wst--names) '("main")))))

(ert-deftest workspaces/cycle-wraps ()
  (wst--with-fixture
    (+workspace/switch-right)
    (should (equal (+workspace-current-name) "main"))
    (+workspace/new)
    (+workspace/switch-right)
    (should (equal (+workspace-current-name) "main"))
    (+workspace/switch-left)
    (should (equal (+workspace-current-name) "#1"))))

(ert-deftest workspaces/display-lists-all-tabs ()
  (wst--with-fixture
    (+workspace/new "alpha")
    (let ((out (substring-no-properties (+workspace--tabline))))
      (should (string-match-p "\\[1\\] main" out))
      (should (string-match-p "\\[2\\] alpha" out)))
    (should (= 0 (frame-parameter nil 'tab-bar-lines)))))

(ert-deftest workspaces/init-frame-names-first-tab ()
  (wst--with-fixture
    (tab-bar-rename-tab "x")
    (set-frame-parameter nil 'tabs nil)
    (+workspaces-init-frame-h)
    (should (equal (wst--names) '("main")))))

(defun wst--messages-have-renamed-p ()
  (with-current-buffer "*Messages*"
    (save-excursion (goto-char (point-min))
                    (search-forward "Renamed tab to" nil t))))

(ert-deftest workspaces/no-tab-renamed-message ()
  (wst--with-fixture
    (with-current-buffer "*Messages*" (let ((inhibit-read-only t)) (erase-buffer)))
    (set-frame-parameter nil 'tabs nil)
    (+workspaces-init-frame-h)
    (+workspace/new "other")
    (+workspace/rename "other2")
    (should-not (wst--messages-have-renamed-p))))


;;
;;; Buffer scoping

(defun wst--visit (root &rest names)
  "Visit files NAMES under ROOT and return their buffers."
  (mapcar (lambda (n)
            (let ((f (expand-file-name n root)))
              (write-region "" nil f)
              (find-file-noselect f)))
          names))

(defmacro wst--with-two-projects (&rest body)
  "Run BODY with workspaces a and b, each owning two file buffers; a is current.
Binds a-bufs and b-bufs (current buffer is the first of a-bufs)."
  (declare (indent 0))
  `(wst--with-fixture
     (let* ((a (wst--repo "a")) (b (wst--repo "b")) a-bufs b-bufs)
       (+workspaces-switch-to-project-h a)
       (setq a-bufs (wst--visit a "1.txt" "2.txt"))
       (+workspaces-switch-to-project-h b)
       (setq b-bufs (wst--visit b "1.txt" "2.txt"))
       (+workspaces-switch-to-project-h a)
       (switch-to-buffer (car a-bufs))
       (unwind-protect (progn ,@body)
         (mapc #'kill-buffer (cl-remove-if-not #'buffer-live-p (append a-bufs b-bufs)))))))

(ert-deftest workspaces/kill-other-buffers-scoped-to-workspace ()
  (wst--with-two-projects
    (let ((current-prefix-arg nil))
      (call-interactively #'+workspace/kill-other-buffers))
    (should (buffer-live-p (car a-bufs)))
    (should-not (buffer-live-p (cadr a-bufs)))
    (should (cl-every #'buffer-live-p b-bufs))))

(ert-deftest workspaces/kill-other-buffers-tab-root-wins ()
  (wst--with-two-projects
    ;; Visiting a file of project B inside tab A must still scope to A.
    (switch-to-buffer (car b-bufs))
    (let ((current-prefix-arg nil))
      (call-interactively #'+workspace/kill-other-buffers))
    (should (buffer-live-p (car b-bufs)))
    (should (buffer-live-p (cadr b-bufs)))
    (should (cl-notany #'buffer-live-p a-bufs))))

(ert-deftest workspaces/kill-other-buffers-no-root-tab ()
  (wst--with-fixture
    (let* ((b (wst--repo "b"))
           (loose (expand-file-name "loose" wst--base))
           b-bufs loose-bufs)
      (make-directory loose t)
      (+workspaces-switch-to-project-h b)
      (setq b-bufs (wst--visit b "1.txt"))
      (+workspace/new)
      (let ((default-directory (file-name-as-directory loose)))
        (setq loose-bufs (wst--visit loose "x.txt" "y.txt"))
        (switch-to-buffer (car loose-bufs))
        (unwind-protect
            (progn
              (should-not (+workspace--root))
              (let ((current-prefix-arg nil))
                (call-interactively #'+workspace/kill-other-buffers))
              (should (buffer-live-p (car loose-bufs)))
              (should-not (buffer-live-p (cadr loose-bufs)))
              (should (cl-every #'buffer-live-p b-bufs)))
          (mapc #'kill-buffer (cl-remove-if-not #'buffer-live-p (append b-bufs loose-bufs))))))))

(ert-deftest workspaces/kill-other-buffers-prefix-kills-all ()
  (wst--with-two-projects
    (let ((current-prefix-arg '(4)))
      (call-interactively #'+workspace/kill-other-buffers))
    (should (buffer-live-p (car a-bufs)))
    (should-not (buffer-live-p (cadr a-bufs)))
    (should (cl-notany #'buffer-live-p b-bufs))))

(ert-deftest workspaces/kill-all-buffers-scoped-to-workspace ()
  (wst--with-two-projects
    (let ((current-prefix-arg nil))
      (call-interactively #'+workspace/kill-all-buffers))
    (should (cl-notany #'buffer-live-p a-bufs))
    (should (cl-every #'buffer-live-p b-bufs))))

(ert-deftest workspaces/kill-all-buffers-prefix-kills-all ()
  (wst--with-two-projects
    (let ((current-prefix-arg '(4)))
      (call-interactively #'+workspace/kill-all-buffers))
    (should (cl-notany #'buffer-live-p (append a-bufs b-bufs)))))


;;
;;; Messages and errors

(defconst wst--main "main")

(defmacro wst--capture-messages (&rest body)
  "Run BODY and return the strings passed to `message', oldest first."
  (declare (indent 0))
  `(let (wst--msgs)
     (cl-letf (((symbol-function 'message)
                (lambda (fmt &rest args) (push (apply #'format fmt args) wst--msgs))))
       ,@body)
     (nreverse wst--msgs)))

(defun wst--last-face (str)
  (get-text-property (1- (length str)) 'face str))

(ert-deftest workspaces/message-body-face-per-type ()
  (wst--with-fixture
    (dolist (case '((error . error) (warn . warning) (success . success)
                    (info . font-lock-comment-face) (nil . nil)))
      (let ((body (+workspace--message-body "hi" (car case))))
        (should (string-suffix-p "hi" body))
        (should (eq (wst--last-face body) (cdr case)))))
    ;; Non-string messages are formatted rather than signalling.
    (should (string-suffix-p "42" (+workspace--message-body 42)))))

(ert-deftest workspaces/tabline-marks-current-tab ()
  (wst--with-fixture
    (+workspace/new "two")
    (let ((line (+workspace--tabline)))
      (should (eq (get-text-property (string-search "two" line) 'face line)
                  '+workspace-tab-selected-face))
      (should (eq (get-text-property (string-search "main" line) 'face line)
                  '+workspace-tab-face)))))

(ert-deftest workspaces/error-signals-unless-noerror ()
  (wst--with-fixture
    (let ((err (should-error (+workspace-error "boom"))))
      (should (string-search "boom" (error-message-string err))))
    (let ((msgs (wst--capture-messages (+workspace-error "soft" t))))
      (should (= 1 (length msgs)))
      (should (string-search "soft" (car msgs))))))

(ert-deftest workspaces/message-and-display-show-tabline ()
  (wst--with-fixture
    (+workspace/new "two")
    (let ((msg (car (wst--capture-messages (+workspace-message "hello" 'info)))))
      (should (string-search "[2] two" msg))
      (should (string-suffix-p "hello" msg)))
    (let ((msg (car (wst--capture-messages (+workspace/display)))))
      (should (string-search "[1] main" msg))
      (should-not (string-search "|" msg)))))


;;
;;; Naming

(ert-deftest workspaces/generate-name-fills-gaps ()
  (wst--with-fixture
    (+workspace/new) (+workspace/new) (+workspace/new)
    (should (equal (wst--names) '("main" "#1" "#2" "#3")))
    (+workspace/kill "#2")
    (+workspace/new)
    (should (equal (wst--names) '("main" "#1" "#3" "#2")))
    (should (equal (+workspace--generate-name) "#4"))))

(ert-deftest workspaces/new-named-creates-and-selects ()
  (wst--with-fixture
    (find-file-noselect (expand-file-name "x" wst--base))
    (split-window)
    (+workspace/new-named "work")
    (should (equal (+workspace-current-name) "work"))
    (should (= 1 (length (window-list))))
    (should (eq (current-buffer) (doom-fallback-buffer)))))

(ert-deftest workspaces/new-duplicate-name-stays-put ()
  (wst--with-fixture
    (+workspace/new "work")
    (+workspace/switch-to 0)
    (let ((msgs (wst--capture-messages (+workspace/new "work"))))
      (should (cl-some (lambda (m) (string-search "already exists" m)) msgs)))
    (should (equal (+workspace-current-name) wst--main))
    (should (equal (wst--names) '("main" "work")))))

(ert-deftest workspaces/rename-reports-and-keeps-order ()
  (wst--with-fixture
    (+workspace/new)
    (+workspace/switch-to 0)
    (let ((msgs (wst--capture-messages (+workspace/rename "home"))))
      (should (cl-some (lambda (m) (string-search "Renamed 'main'->'home'" m)) msgs)))
    (should (equal (wst--names) '("home" "#1")))))


;;
;;; Killing

(ert-deftest workspaces/kill-reports-missing-and-last ()
  (wst--with-fixture
    (let ((msgs (wst--capture-messages (+workspace/kill "ghost"))))
      (should (cl-some (lambda (m) (string-search "'ghost' workspace doesn't exist" m)) msgs)))
    (let ((msgs (wst--capture-messages (+workspace/kill))))
      (should (cl-some (lambda (m) (string-search "Can't kill the last workspace" m)) msgs)))
    (should (equal (wst--names) '("main")))))

(ert-deftest workspaces/kill-other-keeps-current ()
  (wst--with-fixture
    (+workspace/new "a") (+workspace/new "b")
    (+workspace/kill "a")
    (should (equal (wst--names) '("main" "b")))
    (should (equal (+workspace-current-name) "b"))))

(ert-deftest workspaces/kill-forgets-project-root ()
  (wst--with-fixture
    (let ((a (wst--repo "a")) (b (wst--repo "b")))
      (+workspaces-switch-to-project-h a)
      (+workspaces-switch-to-project-h b)
      (should (assoc "a" +workspaces--project-roots))
      (+workspace/kill "a")
      (should-not (assoc "a" +workspaces--project-roots))
      (should (assoc "b" +workspaces--project-roots)))))


;;
;;; Switching

(ert-deftest workspaces/switch-to-by-name-and-numeric-string ()
  (wst--with-fixture
    (+workspace/new "a") (+workspace/new "b")
    (+workspace/switch-to "a")
    (should (equal (+workspace-current-name) "a"))
    ;; Completion hands back strings, so "0" means the first workspace, not a name.
    (+workspace/switch-to "0")
    (should (equal (+workspace-current-name) wst--main))
    (+workspace/switch-to "2")
    (should (equal (+workspace-current-name) "b"))))

(ert-deftest workspaces/switch-to-invalid-is-noop-with-message ()
  (wst--with-fixture
    (+workspace/new "a")
    (dolist (case '(("ghost" . "No workspace named 'ghost'")
                    (-1 . "No workspace at #-1")
                    (2 . "No workspace at #2")))
      (let ((msgs (wst--capture-messages (+workspace/switch-to (car case)))))
        (should (cl-some (lambda (m) (string-search (cdr case) m)) msgs))
        (should (equal (+workspace-current-name) "a"))))))

(ert-deftest workspaces/other-toggles-between-last-two ()
  (wst--with-fixture
    (let ((msgs (wst--capture-messages (+workspace/other))))
      (should (cl-some (lambda (m) (string-search "No other workspaces" m)) msgs)))
    (+workspace/new "a") (+workspace/new "b")
    (+workspace/switch-to "a")
    (+workspace/other)
    (should (equal (+workspace-current-name) "b"))
    (+workspace/other)
    (should (equal (+workspace-current-name) "a"))))

(ert-deftest workspaces/cycle-count-and-single-tab ()
  (wst--with-fixture
    (let ((msgs (wst--capture-messages (+workspace/cycle 1))))
      (should (cl-some (lambda (m) (string-search "No other workspaces" m)) msgs)))
    (+workspace/new "a") (+workspace/new "b")
    (+workspace/switch-to 0)
    (+workspace/cycle 2)
    (should (equal (+workspace-current-name) "b"))
    (+workspace/cycle 4)
    (should (equal (+workspace-current-name) wst--main))
    (+workspace/cycle -2)
    (should (equal (+workspace-current-name) "a"))
    (+workspace/switch-left nil)
    (should (equal (+workspace-current-name) wst--main))
    (+workspace/switch-right 2)
    (should (equal (+workspace-current-name) "b"))))

(ert-deftest workspaces/switch-to-final-picks-last ()
  (wst--with-fixture
    (+workspace/new "a") (+workspace/new "b")
    (+workspace/switch-to 0)
    (+workspace/switch-to-final)
    (should (equal (+workspace-current-name) "b"))))


;;
;;; Interactive specs (prompts stubbed)

(defmacro wst--with-prompts (answers &rest body)
  "Run BODY with `read-string' and `completing-read' stubbed to answer from ANSWERS.
ANSWERS is (READ-STRING-RESULT . COMPLETING-READ-RESULT); prompt args are pushed on `wst--prompts'."
  (declare (indent 1))
  `(let ((wst--prompts nil))
     (cl-letf (((symbol-function 'read-string)
                (lambda (&rest args) (push args wst--prompts) (car ,answers)))
               ((symbol-function 'completing-read)
                (lambda (&rest args) (push args wst--prompts) (cdr ,answers))))
       ,@body)))

(defvar wst--prompts nil)

(ert-deftest workspaces/rename-command-prompts-with-current-name ()
  (wst--with-fixture
    (+workspace/new "old")
    (wst--with-prompts '("fresh")
      (call-interactively #'+workspace/rename)
      (should (equal (cadr (car wst--prompts)) "old")))
    (should (equal (wst--names) '("main" "fresh")))))

(ert-deftest workspaces/kill-command-prompts-only-with-prefix ()
  (wst--with-fixture
    (+workspace/new "a") (+workspace/new "b")
    (wst--with-prompts '(nil . "a")
      (let ((current-prefix-arg nil))
        (call-interactively #'+workspace/kill))
      (should-not wst--prompts)
      (should (equal (wst--names) '("main" "a")))
      (let ((current-prefix-arg '(4)))
        (call-interactively #'+workspace/kill))
      (should (= 1 (length wst--prompts)))
      (should (equal (wst--names) '("main"))))))

(ert-deftest workspaces/switch-to-command-prefix-is-index ()
  (wst--with-fixture
    (+workspace/new "a") (+workspace/new "b")
    (wst--with-prompts '(nil . "a")
      (let ((current-prefix-arg 0))
        (call-interactively #'+workspace/switch-to))
      (should (equal (+workspace-current-name) wst--main))
      (should-not wst--prompts)
      (let ((current-prefix-arg nil))
        (call-interactively #'+workspace/switch-to))
      (should (equal (+workspace-current-name) "a")))))


;;
;;; Projects

(ert-deftest workspaces/unique-name-qualifies-with-parents ()
  (wst--with-fixture
    (should (equal (+workspaces--unique-name "app" "/x/one/app/") "app"))
    (+workspace/new "app")
    (setq +workspaces--project-roots '(("app" . "/x/one/app/")))
    (should (equal (+workspaces--unique-name "app" "/x/one/app/") "app"))
    (should (equal (+workspaces--unique-name "app" "/x/two/app/") "two/app"))
    ;; A taken parent-qualified name pulls in one more parent.
    (+workspace/new "two/app")
    (push '("two/app" . "/y/two/app/") +workspaces--project-roots)
    (should (equal (+workspaces--unique-name "app" "/z/two/app/") "z/two/app"))
    ;; A recorded root whose tab is gone does not block the name.
    (+workspace/kill "app")
    (setq +workspaces--project-roots '(("app" . "/x/one/app/")))
    (should (equal (+workspaces--unique-name "app" "/x/two/app/") "app"))))

(ert-deftest workspaces/recyclable-only-for-untouched-main ()
  (wst--with-fixture
    (should (+workspaces--recyclable-p))
    (tab-bar-rename-tab "other")
    (should-not (+workspaces--recyclable-p))
    (tab-bar-rename-tab wst--main)
    (let ((file (expand-file-name "f.txt" wst--base)))
      (write-region "" nil file)
      (switch-to-buffer (find-file-noselect file))
      (should-not (+workspaces--recyclable-p))
      (kill-buffer (get-file-buffer file)))))

(ert-deftest workspaces/project-prefix-arg-skips-switch-function ()
  (wst--with-fixture
    (let* ((a (wst--repo "a")) called
           (+workspaces-switch-project-function (lambda (_) (setq called t)))
           (current-prefix-arg '(4)))
      (+workspaces-switch-to-project-h a)
      (should-not called)
      (should (equal (+workspace-current-name) "a")))))

(ert-deftest workspaces/project-records-root-and-fallback-dir ()
  (wst--with-fixture
    (let ((a (wst--repo "a")))
      (+workspaces-switch-to-project-h a)
      (should (equal (alist-get "a" +workspaces--project-roots nil nil #'equal)
                     (file-name-as-directory a)))
      (should (equal (buffer-local-value 'default-directory (doom-fallback-buffer))
                     (file-name-as-directory a))))))

(ert-deftest workspaces/switch-to-project-command-uses-current-project ()
  (wst--with-fixture
    (let* ((a (wst--repo "a"))
           (default-directory (file-name-as-directory a)))
      (+workspaces/switch-to-project)
      (should (equal (+workspace-current-name) "a")))))

(ert-deftest workspaces/root-falls-back-to-project-of-default-directory ()
  (wst--with-fixture
    (let ((a (wst--repo "a")))
      (+workspace/new)
      (should-not (+workspace--root))
      (let ((default-directory (file-name-as-directory a)))
        (should (equal (+workspace--root) (file-name-as-directory a)))))))

(ert-deftest workspaces/root-buffers-empty-outside-project ()
  (wst--with-fixture
    (should-not (+workspace--root-buffers wst--base))))

(ert-deftest workspaces/project-defaults-to-default-directory ()
  (wst--with-fixture
    (let* ((a (wst--repo "a"))
           (default-directory (file-name-as-directory a)))
      (+workspaces-switch-to-project-h)
      (should (equal (+workspace-current-name) "a")))))

(ert-deftest workspaces/kill-all-buffers-offers-save-only-for-own-buffers ()
  (wst--with-two-projects
    (let (offered)
      (cl-letf (((symbol-function 'save-some-buffers)
                 (lambda (_arg pred)
                   (dolist (b (append a-bufs b-bufs))
                     (when (with-current-buffer b (funcall pred)) (push b offered))))))
        (call-interactively #'+workspace/kill-all-buffers))
      (should (null (cl-set-exclusive-or offered a-bufs))))))

(ert-deftest workspaces/kill-all-buffers-empty-workspace-reports ()
  (wst--with-fixture
    (let ((a (wst--repo "a")))
      (+workspaces-switch-to-project-h a)
      (with-current-buffer (doom-fallback-buffer) (setq default-directory wst--base))
      (should-not (+workspace-buffer-list))
      (let ((msgs (wst--capture-messages (+workspace/kill-all-buffers))))
        (should (cl-some (lambda (m) (string-search "No buffers to kill" m)) msgs))))))


;;
;;; Frame init and config

(ert-deftest workspaces/init-frame-keeps-explicit-name ()
  (wst--with-fixture
    (+workspace/rename "mine")
    (+workspaces-init-frame-h (selected-frame))
    (should (equal (wst--names) '("mine")))))

(ert-deftest workspaces/config-wires-hooks-and-defaults ()
  (wst--with-fixture
    (let ((tab-bar-show t) (tab-bar-new-tab-to 'right)
          (project-switch-commands project-switch-commands)
          (doom-init-ui-hook nil) (after-make-frame-functions nil))
      (load (wst--path "modules/ui/workspaces/config.el") nil t)
      (should-not tab-bar-show)
      (should (eq tab-bar-new-tab-to 'rightmost))
      (should (memq #'+workspaces-init-frame-h doom-init-ui-hook))
      (should (memq #'+workspaces-init-frame-h after-make-frame-functions))
      (should (eq project-switch-commands #'+workspaces/switch-to-project))
      (should (equal +workspaces-main wst--main)))))


;;
;;; Evil ex commands

(defmacro wst--evil-test (name &rest body)
  (declare (indent 1))
  `(ert-deftest ,(intern (format "workspaces/evil-%s" name)) ()
     (skip-unless wst--evil-p)
     (wst--with-fixture ,@body)))

(wst--evil-test new-and-rename
  (+workspace:new "work")
  (should (equal (wst--names) '("main" "work")))
  (+workspace:new)
  (should (equal (wst--names) '("main" "work" "#1")))
  (+workspace:rename "renamed")
  (should (equal (wst--names) '("main" "work" "renamed"))))

(wst--evil-test delete-current
  (+workspace:new "work")
  (+workspace:delete)
  (should (equal (wst--names) '("main")))
  (should (equal (+workspace-current-name) wst--main)))

(wst--evil-test switch-next-and-previous
  (+workspace/new "a") (+workspace/new "b")
  (+workspace/switch-to 0)
  (+workspace:switch-next)
  (should (equal (+workspace-current-name) "a"))
  (+workspace:switch-previous)
  (should (equal (+workspace-current-name) wst--main))
  (+workspace:switch-previous)
  (should (equal (+workspace-current-name) "b")))

(wst--evil-test switch-count-is-one-based
  (+workspace/new "a") (+workspace/new "b")
  (+workspace:switch-next 3)
  (should (equal (+workspace-current-name) "b"))
  (+workspace:switch-previous 1)
  (should (equal (+workspace-current-name) wst--main)))

