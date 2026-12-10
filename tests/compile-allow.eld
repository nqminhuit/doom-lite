;; -*- mode: lisp-data -*-
;; Byte-compile warnings that are correct but unfixable: (FILE REGEXP REASON).
;; REGEXP matches the warning text; an entry that matches nothing fails the check.
(("lisp/doom-cli.el" "Unused lexical variable ‘i’"
  "False positive: the compiler drops `i' in `dotimes' when the catch body always throws or signals"))
