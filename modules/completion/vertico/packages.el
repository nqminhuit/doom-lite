;; -*- no-byte-compile: t; -*-
;;; completion/vertico/packages.el

(package! vertico
  :recipe (:host github :repo "minad/vertico" :files (:defaults "extensions/vertico-*.el"))
  :pin "9ab32eb91b55a07ab5c72d53578f3970a265fe95")

(package! orderless
  :recipe (:host github :repo "oantolin/orderless")
  :pin "4ca773f20884ce49d142bd9f45da067edb415473")

(package! consult
  :recipe (:host github :repo "minad/consult")
  :pin "a64569f377b8bc0f62e1d2ae0f3ee48ba4a7cc1c")
(package! consult-dir
  :recipe (:host github :repo "karthink/consult-dir")
  :pin "1497b46d6f48da2d884296a1297e5ace1e050eb5")
(package! embark
  :recipe (:host github :repo "oantolin/embark" :files ("embark.el" "embark-org.el"))
  :pin "87e53827cf6659dcc4ac4e54be9af34aeca44f6e")
(package! embark-consult
  :recipe (:host github :repo "oantolin/embark" :files ("embark-consult.el"))
  :pin "87e53827cf6659dcc4ac4e54be9af34aeca44f6e")

