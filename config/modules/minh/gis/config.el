;;; minh/gis/config.el -*- lexical-binding: t; -*-

(add-hook! 'gis-status-mode-hook
  #'(lambda () (setq-local hl-line-face 'highlight)))

;; Its name starts with `*', which Doom's `doom-special-buffer-p' treats as
;; "unreal", so `next-buffer'/`previous-buffer' (via the frame buffer
;; predicate) would skip it.
(defvar doom-real-buffer-modes)
(add-to-list 'doom-real-buffer-modes 'gis-status-mode)

;; A full-height panel at the left edge (`gis--beside-panel-a'); its own vslot
;; keeps other left popups out of its column.  `:quit nil' so ESC never closes it;
;; `:ttl nil' keeps the buffer and its fetch timer if it is closed anyway.
(set-popup-rule! "^\\*gis: " :side 'left :vslot -100 :size 0.22 :select t :quit nil :ttl nil :modeline t)

;; Defined here rather than under autoload/, which Doom loads lazily: the
;; keybindings module fills this map in and is loaded right after this one.
(defvar gis-status-vtable-map (make-sparse-keymap)
  "Bindings for the rows of the gis status table.
Installed as a text property on each row, so it overrides the evil and mode maps; keep bindings stateless.")
