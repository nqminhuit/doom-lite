#!/usr/bin/env bash
# Usage: ci-install-pinned.sh BUILD_DIR PKG...
# Clone each PKG at the commit pinned in modules/editor/evil/packages.el into
# BUILD_DIR/PKG, so CI tests the same commits users get. No compile needed.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
build=${1:?usage: ci-install-pinned.sh BUILD_DIR PKG...}
shift
packages_file=modules/editor/evil/packages.el

# Prints "NAME REPO PIN" for each requested package, read with the real scanner.
# shellcheck disable=SC2016
elisp='
(let ((doom-emacs-dir (file-name-as-directory (getenv "ROOT")))
      (doom-core-dir (expand-file-name "lisp/" (getenv "ROOT"))))
  (dolist (f (list "doom-lib" "doom-modules" "doom-packages"))
    (load (expand-file-name (concat "lisp/" f ".el") doom-emacs-dir) nil t))
  (with-temp-buffer
    (insert-file-contents (expand-file-name (getenv "PACKAGES_FILE") doom-emacs-dir))
    (doom-packages--map-package-forms
     (lambda (form _beg _end)
       (let ((plist (cddr form)))
         (when (member (symbol-name (cadr form)) (split-string (getenv "PKGS")))
           (princ (format "%s %s %s\n" (cadr form)
                          (or (plist-get (plist-get plist :recipe) :repo) "")
                          (or (plist-get plist :pin) ""))))))))))'

pins=$(cd "$root" && ROOT=$root PACKAGES_FILE=$packages_file PKGS="$*" \
         emacs --batch -Q --eval "$elisp")

for pkg in "$@"; do
  read -r _ repo sha < <(grep "^$pkg " <<<"$pins" | tail -n1) || true
  if [ -z "${repo:-}" ] || [ -z "${sha:-}" ]; then
    echo "ci-install-pinned: no :repo/:pin for $pkg in $packages_file" >&2
    exit 1
  fi
  mkdir -p "$build/$pkg"
  git -C "$build/$pkg" init -q
  git -C "$build/$pkg" fetch -q --depth 1 "https://github.com/$repo" "$sha"
  git -C "$build/$pkg" checkout -q FETCH_HEAD
  unset repo sha
done
