;; -*- no-byte-compile: t; -*-
;;; $DOOMDIR/packages.el

;; Declare packages here and run 'doom sync'. Every package needs a `:recipe'
;; (`:host', `:repo', optional `:files') and a full-SHA `:pin'; pins are bumped
;; with `doom bump [PACKAGE]'. Disable a module's package with `:disable t'.

(package! pulsar :recipe (:host github :repo "protesilaos/pulsar")
  :pin "83d53271a0ec2728ef36b45704d47bafd170e814")
(package! ecoin :recipe (:host github :repo "nqminhuit/ecoin")
  :pin "86e4c1916b61b802cb74123d02c0b355fb93e02e")
(package! gemit :recipe (:host github :repo "nqminhuit/gemit")
  :pin "1291108abbb1945884941d3f928f718485dcb29f")
(package! s3-manager :recipe (:host github :repo "nqminhuit/s3-manager.el")
  :pin "db899665e4f3f4814a517da93bd0a55bb47c308b")
;; (package! ecim :recipe (:host github :repo "nqminhuit/ecim"))
(package! podel :recipe (:host github :repo "nqminhuit/podel")
  :pin "42e3db2078ab7dd3fadada2e3d84db89c7607bb8")

;; (package! capf-autosuggest)
