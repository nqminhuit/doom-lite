;;; init.el -*- lexical-binding: t; -*-

;; This file controls what Doom modules are enabled and what order they load
;; in. Remember to run 'doom sync' after modifying it!

;; NOTE Press 'SPC h d m' (or 'C-h d m' for non-vim users) to browse a module's
;;      directory (for easy access to its source code).

(doom! :input

       :completion
       corfu                      ; complete with cap(f), cape and a flying feather!
       vertico           ; the search engine of the future

       :ui
       vc-gutter                   ; vcs diff in the fringe
       workspaces        ; tab-bar based workspaces

       :editor
       evil              ; come to the dark side, we have cookies

       :emacs
       electric          ; smarter, keyword-based electric-indent
       tramp             ; remote files at your arthritic fingertips
       vc                ; version-control and Emacs, sitting in a tree

       :term
       ghostel            ; the best terminal emulation in Emacs

       :checkers
       syntax                         ; tasing you for every semicolon you forget

       :tools
       lookup              ; navigate your code and its documentation
       lsp                        ; M-x vscode
       magit             ; a git porcelain for Emacs
       tree-sitter       ; syntax and parsing, sitting in a tree...

       :os

       :lang
       go                             ; the hipster dialect
       json                              ; At least it ain't XML
       java                            ; the poster child for carpal tunnel syndrome
       javascript                             ; all(hope(abandon(ye(who(enter(here))))))
       markdown          ; writing docs for people to ignore
       yaml                              ; JSON, but readable

       :email

       :app

       :config
       default

       :minh
       abbrev
       dashboard
       modeline
       pulsar
       gis
       utils
       java
       eglot
       faces
       majormodes
       keybindings)
