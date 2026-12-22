;;; lang/java/config.el -*- lexical-binding: t; -*-


;;
;;; Common packages

(use-package! cc-mode  ; where `java-mode' lives
  :defer t
  :config
  (set-indent-vars! 'java-mode 'c-basic-offset))


(use-package! java-ts-mode
  :defer t
  :init
  (set-tree-sitter! 'java-mode 'java-ts-mode 'java))

