;; -*- lexical-binding: t; no-byte-compile: t; -*-
;;; minh/eglot/doctor.el

(unless (executable-find "jdtls")
  (warn! "Couldn't find jdtls. Install it as described in config/modules/minh/java/config.el"))

(unless (executable-find "typescript-language-server")
  (warn! "Couldn't find typescript-language-server. Install it: npm i -g typescript-language-server typescript"))

(unless (or (executable-find "pyright-langserver")
            (executable-find "pylsp"))
  (warn! "Couldn't find pyright-langserver or pylsp. Install one: npm i -g pyright (or pip install python-lsp-server)"))
