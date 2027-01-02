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
  :pin "b07b86d81783df3ab6e862485906733bfd11e859")

;; llama: dependency of magit
(package! llama
  :recipe (:host github :repo "tarsius/llama" :files ("llama.el"))
  :pin "6850d0c91b629da14fdff2300c222289d1a0029a")
;; with-editor: dependency of magit
(package! with-editor
  :recipe (:host github :repo "magit/with-editor")
  :pin "15b6fba48031d0515f3af1798bd9d0187d7ba8c8")
;; magit-section: dependency of magit, built from magit's repo
(package! magit-section
  :recipe (:host github :repo "magit/magit" :files ("lisp/magit-section.el"))
  :pin "5cf8e7bdf0cbaaf792fa20ad010c9b2fad7a11a3")

(package! magit
  :recipe (:host github :repo "magit/magit"
           :files ("lisp/magit*.el" "lisp/git-*.el" (:exclude "lisp/magit-section.el")))
  :pin "5cf8e7bdf0cbaaf792fa20ad010c9b2fad7a11a3")
