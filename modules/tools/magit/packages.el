;; -*- no-byte-compile: t; -*-
;;; tools/magit/packages.el

;; REVIEW: This file contains pinned dependencies. This goes against our policy
;;   of only pinning primary packages, but an exception is made because the
;;   Magit ecosystem seems prone to breakage.

;; transient: dependency of magit, which needs a newer one than Emacs ships (31.1 has 0.13.3)
(package! transient
  :recipe (:host github :repo "magit/transient" :files ("lisp/transient.el"))
  :pin "1225ee3d079cd5347eae2bca8eefc189cf112a75")
(package! cond-let
  :recipe (:host github :repo "tarsius/cond-let")
  :pin "b992b54d3958c1f76abb05ecd6f60c645aefd647")

;; llama: dependency of magit
(package! llama
  :recipe (:host github :repo "tarsius/llama" :files ("llama.el"))
  :pin "6850d0c91b629da14fdff2300c222289d1a0029a")
;; with-editor: dependency of magit
(package! with-editor
  :recipe (:host github :repo "magit/with-editor")
  :pin "c4629bb44e54eb24fa3cd8b99779d7cb8f14d868")
;; magit-section: dependency of magit, built from magit's repo
(package! magit-section
  :recipe (:host github :repo "magit/magit" :files ("lisp/magit-section.el"))
  :pin "746581def259baf8755522d11e5485363d5bb14f")

(package! magit
  :recipe (:host github :repo "magit/magit"
           :files ("lisp/magit*.el" "lisp/git-*.el" (:exclude "lisp/magit-section.el")))
  :pin "746581def259baf8755522d11e5485363d5bb14f")
