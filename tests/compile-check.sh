#!/usr/bin/env bash
# Byte-compiles core lisp/ and config/modules/minh/, and fails on real warnings; see tests/compile-check.el.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
exec emacs --batch -Q -l tests/compile-check.el
