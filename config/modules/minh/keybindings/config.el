;;; minh/keybindings/config.el -*- lexical-binding: t; -*-

;; Centralized keybindings (all `map!' forms moved here from their
;; respective module configs and the root config.el, merged into one).

(map!
 ;; -----------------------------------------------------------------
 ;; global-map (from config.el root + modules/minh/java/config.el)
 ;; -----------------------------------------------------------------
 (:map global-map
       :n "g'mt" #'mtime/convert-selected-millis-to-date
       :n "g'mc" #'m/quick-calc-region
       "C-'" #'(lambda() (interactive) (m-open-lines 1))
       "C-M-'" #'(lambda() (interactive) (m-open-lines -1))
       [C-m] #'end-of-line ; experiment 11:18:03 2024-09-08
       "C-M-v" #'(lambda() (interactive) (scroll-other-window 3))
       "M-<RET>" #'m/show-current-path
       "<f3>" nil
       "M-`" nil
       "M-h" nil
       "M-k" nil
       "M-l" nil)

 ;; -----------------------------------------------------------------
 ;; various :after maps (from config.el root)
 ;; -----------------------------------------------------------------
 (:after eshell :map eshell-mode-map :i "C-r" #'consult-history) ;; experiment 09:57:23 2025-06-10
 ;; `]e'/`[e' stay next/previous-error (evil module); the picker lives on `]E'.
 (:after consult :n "]E" #'consult-flymake)
 (:after evil
         :n "M-K" #'(lambda() (interactive) (m-drag-line -1))
         :n "M-J" #'(lambda() (interactive) (m-drag-line 1))
         (:map evil-insert-state-map
               "C-n" #'evil-next-visual-line
               "C-p" #'evil-previous-visual-line
               "C-d" #'evil-delete-char)
         ;; `evil-change-without-register' is defined in minh/utils/config.el, also
         ;; behind `with-eval-after-load 'evil'.  `define-key' only stores the symbol,
         ;; so whichever of the two after-load forms runs first is irrelevant.
         (:map evil-normal-state-map "c" #'evil-change-without-register)
         (:map evil-visual-state-map "c" #'evil-change-without-register))
 (:after corfu
         ;; revoke this feature from doom-emacs because i don't need:
         ;; https://github.com/doomemacs/doomemacs/pull/7748
         (:map corfu-mode-map
               :i "C-n" nil
               :i "C-p" nil))
 ;; magit-mode-map (from config.el root :after magit + modules/minh/gis/config.el)
 (:after magit :map magit-mode-map
         "<RET>" #'magit-diff-visit-worktree-file
         :n "C-t" nil ;; dont need switching to text mode
         :n "q" #'kill-current-buffer
         :n "I" #'m/magit-copy-current-branch)
 (:after dired :map dired-mode-map :n "C-t" nil) ;; dont need images command in dired
 (:after dired
         :map dired-mode-map
         :localleader
         :desc "Copy filename absolute path"
         "y" (cmd!
              (let ((filename (dired-get-filename)))
                (kill-new filename)
                (message "Copied: %s" filename))))
 (:after markdown-ts-mode
         :map (markdown-ts-mode-map markdown-ts-view-mode-map)
         :localleader
         :desc "Toggle rendered view"
         "v" (cmd!
              (if (derived-mode-p 'markdown-ts-view-mode)
                  ;; The view mode's `buffer-read-only' survives the mode switch.
                  (progn (markdown-ts-mode) (read-only-mode -1))
                (markdown-ts-view-mode))))
 (:after sh-script :map sh-base-mode-map
         "<tab>" #'(lambda() (interactive) (outline-minor-mode 1) (outline-cycle))
         :n "g'mh" #'consult-outline
         :n "<RET>" #'m/run-sh-paragraph)
 (:after ecoin
         (:map ecoin-completion-map
               "C-." #'ecoin-accept-word
               "<backtab>" #'ecoin-accept))

 ;; -----------------------------------------------------------------
 ;; leader (from config.el root + modules/minh/podel + modules/minh/gis)
 ;; -----------------------------------------------------------------
 (:leader
  :desc "Find file from project root" "." #'m/find-file-in-project-root
  (:prefix ("k" . "personal")
           :desc "Find my temp files" "x" #'m/find-in-my-tmp
           (:prefix "h"
                    :desc "Highlight symbol at point" "h" #'highlight-symbol-at-point
                    :desc "Unhighlight all" "u" #'(lambda() (interactive) (unhighlight-regexp t)))
           :desc "Calculator" "c" #'calc
           :desc "podman containers" "p" #'podel/list-containers
           :desc "gis status" "G" #'gis/status
           :desc "gis modified files" "g" #'gis/find-modified-files)
  (:prefix "s"
           :desc "Lookup dict.org" "t" #'dictionary-search
           :desc "Search in Brave" "w" #'m/search-in-brave)
  (:prefix "t"
           :desc "List project terminal" "t" #'ghostel-project-list-buffers
           :desc "List all terminals" "T" #'ghostel-list-buffers
           ;; ecoin is on everywhere via `global-ecoin-mode' -- see the root
           ;; config.el for why that is safe again.  This toggles one buffer.
           :desc "Ecoin (this buffer)" "p" #'ecoin-mode)
  (:prefix "o"
           :desc "Open project dired" "o" #'project-dired)
  :desc "Find file in project" "<SPC>" #'m/find-file
  :desc "Consult from my useful commands" "C-r" #'m/catcmd
  :desc "Select only text in current line" "V" #'m/select-text-line)

 ;; -----------------------------------------------------------------
 ;; eglot (from modules/minh/eglot/config.el)
 ;; -----------------------------------------------------------------
 (:after eglot
         :map eglot-mode-map :n "C-t" nil
         :n "=" #'eglot-format
         ;; `:leader' would bind in the global `doom-leader-map'; the leader
         ;; prefix in the mode's own state map is only active where eglot is.
         (:prefix doom-leader-key
          :desc "Organize imports" :nvm "c o" #'eglot-code-action-organize-imports))

 ;; `:leader' is an alias for `(:map doom-leader-map ...)' -- it always
 ;; targets that single global map, so it cannot be scoped with an outer
 ;; `:map' the way `:localleader' can.  To disable `SPC g g' inside gis
 ;; buffers alone, wrap the global command instead of trying to shadow it
 ;; per-mode.
 (:leader :desc "Magit status" "g g" #'gis/magit-status-or-status))

;; Reserve M-1..M-0 in ghostel for switching workspace.
(defmacro m--ghostel-unbind-workspace-keys! ()
  "Expand to a `map!' form unbinding M-1..M-9 and M-0 in ghostel's semi-char map."
  `(map! (:after ghostel
          (:map ghostel-semi-char-mode-map
                ,@(cl-loop for n from 1 to 10 append (list (format "M-%d" (% n 10)) nil))))))
(m--ghostel-unbind-workspace-keys!)

;; -----------------------------------------------------------------
;; gis (from modules/minh/gis/config.el)
;; -----------------------------------------------------------------
(eval-and-compile
  (defconst m--gis-keys
    '(("<RET>" gis/magit-status-at-point "magit status")
      ("?" gis-dispatch)
      ("t" gis/eshell)
      ("b" gis-dispatch-branch)
      ("f" gis-dispatch-f)
      ("g" gis-dispatch-f)
      ("p" gis-dispatch-push)
      ("F" gis-dispatch-pull)
      ("r" gis-dispatch-rebase)
      ("I" gis/yank-branch-name)
      ("q" ignore))
    "The gis status keys as (KEY COMMAND [DESC]); DESC is only used for the vtable map."))

(defmacro m--gis-map! (map state with-desc &rest extras)
  "Expand to a `map!' form binding `m--gis-keys' in MAP, then EXTRAS.
STATE, when non-nil, is the evil state keyword, repeated per key as `map!' resets it; WITH-DESC adds the `:desc' labels."
  `(map! (:map ,map
          ,@(cl-loop for (key cmd desc) in m--gis-keys
                     append `(,@(and with-desc desc (list :desc desc))
                              ,@(and state (list state))
                              ,key #',cmd))
          ,@extras)))

;; On a row: stateless bindings, because vtable puts this map on every row
;; as a text property, which outranks the evil state maps.  `g' and `S' are
;; rebound because `vtable-map' would otherwise swallow them.  `q' is a no-op:
;; the panel stays open for its auto-fetch (`SPC w d' hides it, `SPC b k' kills it).
(m--gis-map! gis-status-vtable-map nil t
             :desc "sort column" "S" #'vtable-sort-by-current-column)
;; Off a row -- the column header carries vtable's own map, and point-max
;; carries no property at all.
(m--gis-map! gis-status-mode-map :n nil)

;; s3-manager is optional (commented out in packages.el).  Without this
;; guard the dired hook below rebinds `C' to a void command in every dired
;; buffer, and the `:map' form leaks a permanent deferred binding into
;; `map!''s pending list.  `locate-library' answers
;; "is it on the load-path" without loading it, so lazy loading is kept.
(when (locate-library "s3-manager")
  (map!
   (:leader (:prefix "k" (:prefix ("s" . "s3")
                                  :desc "Browse buckets" "3" #'s3-manager)))

   ;; Keep `m' marking in s3-manager even if an Evil aux binding shadows the mode map.
   (:map s3-manager-mode-map
         :n "m" #'s3-manager-mark))

  ;; Dired's `C' cannot be bound through `dired-mode-map' above.
  ;; `evil-collection-dired' binds "C" to `dired-do-copy' in normal state, an
  ;; Evil state map outranks a major-mode map, and it initialises after this
  ;; file -- so `:map dired-mode-map :n "C"' is silently clobbered and `C'
  ;; stays `dired-do-copy', asking for a directory instead of uploading.
  ;; Measured: neither `keymap-set', nor `evil-define-key', nor
  ;; `with-eval-after-load 'evil-collection-dired' survives it.  A
  ;; buffer-local state map does, whatever the load order.
  (add-hook! 'dired-mode-hook
    (defun m/s3-dired-copy-key-h ()
      "Make `C' upload to a visible S3 listing, else plain `dired-do-copy'."
      (evil-local-set-key 'normal "C" #'s3-manager-dired-do-copy))))

;; ecim's buffers start with `*', which Doom's `doom-special-buffer-p'
;; treats as "unreal", so `next-buffer'/`previous-buffer' skip them, same
;; root cause as the gis fix above. `ecim-list-mode-hook' covers all four
;; tabulated-list views (runs/jobs/workflows/artifacts) in one hook,
;; since `provided-mode-derived-p' (which `doom-real-buffer-p' uses)
;; respects mode inheritance; `ecim-log-mode' derives from
;; `special-mode' directly, so it needs its own hook.
(when (locate-library "ecim")
  (add-hook! '(ecim-list-mode-hook ecim-log-mode-hook) #'m-mark-real-buffer-h))

;; Same root cause, for podel: its buffers ("*podel*") also start with
;; `*'.  `podel-list-mode-hook' alone covers every podel listing
;; (containers/images/ps/stats), since they all derive from it and
;; `provided-mode-derived-p' respects mode inheritance; unlike ecim,
;; podel has no separate log major mode -- logs go through plain
;; `async-shell-command', which Doom already treats as real.
(add-hook! 'podel-list-mode-hook #'m-mark-real-buffer-h)
