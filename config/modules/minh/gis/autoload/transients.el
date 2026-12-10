;;; minh/gis/autoload/transients.el -*- lexical-binding: t; -*-

(require 'transient)
(require 'gis-commands (expand-file-name "commands" (file-name-directory (macroexp-file-name))))

(transient-define-suffix gis--push-dispatch(args)
  :description "gis push"
  (interactive (list (gis-push-arguments)))
  (gis/push args))

;;;###autoload
(transient-define-prefix gis-dispatch-f()
  "Gis transient prefix for refresh or fetch."
  ["Refresh & Status"
   ("f" "refresh" gis/status)
   ("r" "refresh" gis/status)
   ("u" "fetch" gis/fetch)])

;;;###autoload
(transient-define-prefix gis-dispatch-branch()
  "Gis transient prefix for branch commands."
  ["Branching"
   ("b" "checkout" gis/checkout)
   ("s" "spin-out" gis/create-branch)
   ("x" "delete" gis/delete-branch)])

;;;###autoload
(transient-define-prefix gis-dispatch-pull()
  "Gis transient prefix for pull."
  ["Pull"
   ("u" "pull from remote origin" gis/pull)])

;;;###autoload
(transient-define-prefix gis-dispatch-rebase()
  "Gis transient prefix for rebase."
  ["Rebase & Pull"
   ("e" "rebase on specified branch" gis/rebase-origin)
   ("u" "rebase current origin" gis/rebase-current-origin)])

;;;###autoload
(transient-define-prefix gis-dispatch-push()
  "Gis transient prefix for push."
  ["Arguments"
   ("-f" "force push" "-f ")
   ("-r" "push to remote" "-r ")]
  ["Push"
   ("u" "push to remote origin" gis--push-dispatch)])

(defun gis-push-arguments ()
  (transient-args 'gis-dispatch-push))

;;;###autoload
(transient-define-prefix gis-dispatch()
  "Gis transient prefix for all commands."
  ["All Gis Commands"
   ("b" "Branching" gis-dispatch-branch)
   ("f" "Refresh & Status" gis-dispatch-f)
   ("g" "Refresh & Status" gis-dispatch-f)
   ("F" "Pull" gis-dispatch-pull)
   ("p" "Push" gis-dispatch-push)
   ("r" "Rebase" gis-dispatch-rebase)])

(provide 'gis-transients)
