#!/usr/bin/env bash
# Canary: bumps pins in a scratch worktree and runs sync, smoke and unit tests there (also when nothing bumped).
# DOOM_CANARY_REF (default origin/master) picks the ref to test.
# Never commits or pushes; only reads ~/.config/doom-lite (or $DOOM_CANARY_GRAMMARS for tree-sitter grammars), and never touches this checkout or the config repo.
# Exit: 0 ok or nothing to bump, 1 a step failed, 2 refused to run.
set -uo pipefail

SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
DIR=${DOOM_CANARY_DIR:-$HOME/worktrees/doom-lite/doom-lite-canary}
CONFIG=${DOOM_LITE_CONFIG:-} # default: the worktree's own config/, so core and config come from the same ref
STATE=${XDG_STATE_HOME:-$HOME/.local/state}/doom-lite-canary
LIVE=$HOME/.config/doom-lite
GRAMMARS=${DOOM_CANARY_GRAMMARS:-$LIVE/.local/etc/tree-sitter} # where to copy tree-sitter grammars from
SOCK=doom-smoke
REF=${DOOM_CANARY_REF:-origin/master}
KEEP_LOGS=30
STEP_MARKER='## canary step: '
TODAY=$(date +%F)
LOG=$STATE/$TODAY.log
STATUS=$STATE/last-status

refuse() { echo "canary: refusing to run: $*" >&2; exit 2; }

mkdir -p "$STATE" || refuse "cannot create $STATE"
exec 9>"$STATE/lock"
flock -n 9 || refuse "another canary run holds $STATE/lock"

real() { realpath -m -- "$1"; }
dir=$(real "$DIR")
[[ $dir != "$(real "$SRC")" ]] || refuse "$DIR is the source checkout"
[[ $dir != "$(real "$LIVE")" ]] || refuse "$DIR is the live install $LIVE"
[[ -z $CONFIG || -f ${CONFIG%/}/init.el ]] || refuse "no init.el in $CONFIG (set DOOM_LITE_CONFIG)"
if emacsclient -s "$SOCK" --eval t >/dev/null 2>&1; then refuse "daemon $SOCK already live"; fi

if [[ -e $dir ]]; then
  [[ $(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) == "$dir" ]] ||
    refuse "$dir exists but is not a git worktree root"
  [[ $(real "$(git -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)") == "$(real "$(git -C "$SRC" rev-parse --path-format=absolute --git-common-dir)")" ]] ||
    refuse "$dir is not a worktree of $SRC"
else
  mkdir -p "$(dirname "$dir")"
  git -C "$SRC" fetch -q origin || refuse "git fetch failed in $SRC"
  git -C "$SRC" worktree add -q --detach "$dir" "$REF" || refuse "cannot create worktree $dir"
fi

write_status() { echo "$1" >"$STATUS.tmp" && mv "$STATUS.tmp" "$STATUS"; }
# finish STATUS_LINE EXIT_CODE MESSAGE
finish() {
  write_status "$1"
  echo "canary: $3" | tee -a "$LOG"
  # shellcheck disable=SC2012  # log names are plain dates
  ls -1 "$STATE"/*.log 2>/dev/null | sort -r | tail -n +$((KEEP_LOGS + 1)) | xargs -r rm -f --
  exit "$2"
}
fail() { finish "fail $TODAY $1 $LOG" 1 "FAILED at step $1 (log: $LOG)"; }

{ echo "=== canary $(date -Is) in $dir"; } >>"$LOG"
git -C "$dir" fetch -q origin >>"$LOG" 2>&1 || fail fetch
git -C "$dir" reset -q --hard "$REF" >>"$LOG" 2>&1 || fail reset
git -C "$dir" clean -qfd -e .local >>"$LOG" 2>&1 || fail clean
CONFIG=${CONFIG:-$dir/config}
[[ -f $CONFIG/init.el ]] || refuse "no init.el in $CONFIG (set DOOM_LITE_CONFIG)"

# Grammars are installed by hand (an interactive prompt), so smoke would fail on a fresh .local; copy them read-only from $GRAMMARS.
if [[ -d $GRAMMARS ]]; then
  mkdir -p "$dir/.local/etc/tree-sitter" && cp --update=none "$GRAMMARS"/* "$dir/.local/etc/tree-sitter/" 2>/dev/null ||
    echo "warning: copying tree-sitter grammars from $GRAMMARS failed" | tee -a "$LOG" >&2
else
  echo "canary: warning: no grammars at $GRAMMARS to copy; smoke will likely fail on missing tree-sitter grammars" | tee -a "$LOG" >&2
fi

export EMACSDIR="$dir/" DOOMDIR="${CONFIG%/}/" DOOM_LITE_CONFIG="$CONFIG"
unset DOOMLOCALDIR DOOMPROFILE
out=$(mktemp)
trap 'rm -f "$out"' EXIT
"$dir/bin/doom" bump --canary 2>&1 </dev/null | tee "$out" >>"$LOG"
rc=${PIPESTATUS[0]}

if [[ $rc -ne 0 ]]; then
  step=$(grep -o "^$STEP_MARKER.*" "$out" | tail -n 1)
  step=${step#"$STEP_MARKER"}
  # No marker means the bump itself failed (resolve, rewrite or verify).
  fail "${step:-bump}"
fi
n=$(grep -Eo '[0-9]+ of [0-9]+ repos have updates' "$out" | tail -n 1 | cut -d' ' -f1)
if [[ -z $n ]]; then
  grep -q 'All pins are current' "$out" || fail bump
  finish "no-updates $TODAY" 0 "no updates"
fi
finish "ok $TODAY $n updated" 0 "ok, $n repos updated, all steps passed"
