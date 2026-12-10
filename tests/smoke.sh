#!/usr/bin/env bash
# Daemon smoke test on the private socket doom-smoke; never touches the `eterm` daemon. Exits non-zero on any failed check.
set -uo pipefail

SOCK=doom-smoke
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
export EMACSDIR="$ROOT/"
# Never inherit DOOMDIR: with upstream Doom active it would point at the wrong config.
DOOMDIR=${DOOM_LITE_CONFIG:-$ROOT/config}
export DOOMDIR="${DOOMDIR%/}/"
unset DOOMLOCALDIR DOOMPROFILE
echo "## DOOMDIR=$DOOMDIR"

[[ -f $DOOMDIR/init.el ]] || { echo "no init.el in DOOMDIR $DOOMDIR (set DOOM_LITE_CONFIG)" >&2; exit 1; }
compgen -G "$ROOT/.local/etc/@/init.*.el" >/dev/null || {
  echo "not synced; run: EMACSDIR=$EMACSDIR DOOMDIR=$DOOMDIR bin/doom sync" >&2
  exit 1
}
if emacsclient -s "$SOCK" --eval t >/dev/null 2>&1; then echo "daemon $SOCK already live" >&2; exit 1; fi

ec() { timeout 120 emacsclient -s "$SOCK" --eval "$1"; }
TMP=$(mktemp -d)
trap 'timeout 10 emacsclient -s "$SOCK" --eval "(kill-emacs)" >/dev/null 2>&1; rm -rf "$TMP"' EXIT
mkdir -p "$TMP/proj" && git -C "$TMP/proj" init -q
printf 'hello\n' > "$TMP/proj/notes.txt"
printf 'class Foo {}\n' > "$TMP/proj/Foo.java"
printf 'module example.com/p\n\ngo 1.22\n' > "$TMP/proj/go.mod"
printf 'package main\n\nfunc main() {}\n' > "$TMP/proj/main.go"

fails=0
# check NAME OUTPUT EXPECTED_REGEX; prints the raw output either way.
check() {
  echo "## $1"
  echo "$2"
  if [[ $2 =~ $3 ]]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}

LINES_EL='(with-current-buffer "*Messages*" (let (r) (dolist (l (split-string (buffer-substring-no-properties (point-min) (point-max)) "\n")) (when (string-match-p "\\(?:[Ee]rror\\|[Ww]arning\\)" l) (push l r))) (or (nreverse r) "none")))'
WARN_EL='(if (get-buffer "*Warnings*") (with-current-buffer "*Warnings*" (buffer-substring-no-properties (point-min) (point-max))) "none")'

start=$(date +%s.%N)
# A daemon that waits on an init-time prompt never exits; timeout turns that hang into a failure (exit 124).
timeout 300 emacs --init-directory "$EMACSDIR" --daemon="$SOCK" 2>"$TMP/daemon.err"
rc=$?
echo "## daemon exit=$rc wall=$(awk -v s="$start" -v e="$(date +%s.%N)" 'BEGIN{printf "%.2f", e - s}')s"
echo "## daemon stderr (errors/warnings only)"; grep -iE "error|warn" "$TMP/daemon.err" || echo "(none)"
[[ $rc -eq 124 ]] && { echo "FAIL daemon start (timed out after 300s)"; exit 1; }
[[ $rc -eq 0 ]] || { echo "FAIL daemon start"; exit 1; }

# A prompt in a daemon blocks every client; turn prompts into errors so checks fail instead of hang.
ec '(dolist (f (quote (y-or-n-p yes-or-no-p read-from-minibuffer read-char-choice read-multiple-choice completing-read))) (advice-add f :before (lambda (&rest a) (error "smoke: unexpected prompt: %S" (car a)))))' >/dev/null

echo "## init time (informational)"; ec '(list (emacs-init-time) (bound-and-true-p doom-init-time) gcs-done)'
echo "## features at startup (informational)"; ec '(length features)'
BUILD_ROOT=$(emacs --batch -Q -l "$ROOT/tests/packages-paths.el" --eval "(princ (tpp-build-dir \"$ROOT\"))")
echo "## package build dirs (informational)"; find "$BUILD_ROOT" -mindepth 1 -maxdepth 1 -type d | wc -l

check "*Warnings* empty" "$(ec "$WARN_EL")" '^"none"$'
check "*Messages* clean before opening files" "$(ec "$LINES_EL")" '^"none"$'
keys=$(ec "(with-current-buffer (find-file-noselect \"$TMP/proj/notes.txt\") (evil-normal-state) (mapcar (lambda (k) (cons k (commandp (key-binding (kbd k))))) '(\"SPC SPC\" \"SPC p p\" \"SPC b b\" \"SPC /\" \"SPC g g\")))")
check "leader keys are commands" "$keys" '^\(\("SPC SPC" \. t\) \("SPC p p" \. t\) \("SPC b b" \. t\) \("SPC /" \. t\) \("SPC g g" \. t\)\)$'
# Lazy: bound to Emacs/package commands that are unbound until their library loads (verified by requiring it).
LAZY_EL='(org-clock-goto org-capture-goto-target org-store-link org-clock-cancel winner-undo winner-redo ffap-other-window eglot-rename eglot-code-actions)'
UNBOUND_EL='(let (bad seen) (cl-labels ((walk (m path) (unless (memq m seen) (push m seen) (map-keymap (lambda (ev b) (let ((p (append path (list ev))) (b (if (eq (car-safe b) (quote menu-item)) (nth 2 b) (if (and (consp b) (stringp (car b))) (cdr b) b)))) (cond ((keymapp b) (walk (if (symbolp b) (symbol-function b) b) p)) ((and b (symbolp b) (not (memq b LAZYLIST)) (not (fboundp b))) (push (cons (key-description (vconcat p)) b) bad))))) m)))) (dolist (m (list help-map doom-leader-map)) (walk m nil))) (or (nreverse bad) "none"))'
UNBOUND_EL=${UNBOUND_EL/LAZYLIST/"'$LAZY_EL"}
check "commands in help-map and leader are fboundp" "$(ec "$UNBOUND_EL")" '^"none"$'
# Lazy ex-command targets (none today); evil-ex is loaded explicitly because +commands.el only loads after it.
LAZY_EX_EL='()'
EX_EL='(progn (require (quote evil-ex)) (let (bad) (dolist (c evil-ex-commands) (let ((tg (cdr c)) (n 0)) (while (and (stringp tg) (< n 5)) (setq tg (cdr (assoc tg evil-ex-commands)) n (1+ n))) (unless (and (symbolp tg) (or (fboundp tg) (memq tg LAZYLIST))) (push (cons (car c) tg) bad)))) (or (nreverse bad) "none")))'
EX_EL=${EX_EL/LAZYLIST/"'$LAZY_EX_EL"}
check "evil-ex-commands targets are fboundp" "$(ec "$EX_EL")" '^"none"$'
MINH_CMDS='(gis/find-modified-files gis/magit-status-at-point gis/yank-branch-name mtime/convert-selected-millis-to-date m/catcmd m/show-current-path m/run-sh-paragraph m/select-text-line m/find-file-in-project-root m/magit-copy-current-branch m/quick-calc-region)'
check "bound minh commands are fboundp at startup" "$(ec "(or (seq-remove (function fboundp) (quote $MINH_CMDS)) \"none\")")" '^"none"$'
# Orderless only runs inside a prompt, which the advice above forbids; call the styles directly so a broken separator fails here.
# orderless loads on the first keypress, which never comes in a daemon; requiring it runs its :config.
COMPLETION_EL='(condition-case e (progn (require (quote orderless)) (let ((c (quote ("foo bar" "foobar" "baz qux"))) r) (dolist (in (quote ("" "fo ba" "baz\\ q"))) (let ((all (completion-all-completions in c nil (length in)))) (when all (setcdr (last all) nil)) (push (mapcar (function substring-no-properties) all) r))) (cons (car completion-styles) (nreverse r)))) (error (list (quote ERROR) e)))'
check "orderless completion filters candidates" "$(ec "$COMPLETION_EL")" '^\(orderless \("foo bar" "foobar" "baz qux"\) \("foo bar" "foobar"\) \("baz qux"\)\)$'
check "text-mode has no ispell completion" "$(ec '(with-temp-buffer (text-mode) (and (memq (function ispell-completion-at-point) completion-at-point-functions) t))')" '^nil$'
echo "## leader key bindings (informational)"
ec "(with-current-buffer (find-file-noselect \"$TMP/proj/notes.txt\") (mapcar (lambda (k) (cons k (key-binding (kbd k)))) '(\"SPC SPC\" \"SPC p p\" \"SPC b b\" \"SPC /\" \"SPC g g\")))"
files=$(ec "(mapcar (lambda (f) (condition-case e (with-current-buffer (find-file-noselect (expand-file-name f \"$TMP/proj/\")) (list f major-mode)) (error (list f 'ERROR e)))) '(\"Foo.java\" \"main.go\"))")
check "Java and Go modes" "$files" '^\(\("Foo.java" java-ts-mode\) \("main.go" go-ts-mode\)\)$'
check "*Messages* clean after opening files" "$(ec "$LINES_EL")" '^"none"$'
echo "## features after opening files (baseline: 375) (informational)"; ec '(length features)'

[[ $fails -eq 0 ]] || { echo "$fails check(s) failed"; exit 1; }
echo "smoke passed"
