#!/usr/bin/env bash
# Canary: bumps pins in a scratch worktree and runs sync, smoke and unit tests there (also when nothing bumped).
# `doom bump --canary` only rewrites pins and reports through the file $DOOM_CANARY_RESULT (tests/canary-result.sh reads it);
# this script runs the steps itself and keeps the result as $STATE/last-result for the CI summary.
# DOOM_CANARY_REF (default origin/master) picks the ref to test.
# Never commits or pushes; only reads ~/.config/doom-lite (or $DOOM_CANARY_GRAMMARS for tree-sitter grammars), and never touches this checkout or the config repo.
# Exit: 0 ok or nothing to bump, 1 a step failed, 2 refused to run.
set -uo pipefail

SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
# shellcheck source=lib.sh
source "$SRC/tests/lib.sh"
DEFAULT_DIR=$HOME/worktrees/doom-lite/doom-lite-canary
DIR=${DOOM_CANARY_DIR:-$DEFAULT_DIR}
CONFIG=${DOOM_LITE_CONFIG:-} # default: the worktree's own config/, so core and config come from the same ref
STATE=${XDG_STATE_HOME:-$HOME/.local/state}/doom-lite-canary
LIVE=$HOME/.config/doom-lite
GRAMMARS=${DOOM_CANARY_GRAMMARS:-$LIVE/.local/etc/tree-sitter} # where to copy tree-sitter grammars from
REF=${DOOM_CANARY_REF:-origin/master}
KEEP_LOGS=30
TODAY=$(date +%F)
LOG=$STATE/$TODAY.log
STATUS=$STATE/last-status
RESULT_KEEP=$STATE/last-result

# shellcheck source=canary-result.sh
source "$SRC/tests/canary-result.sh"

refuse() { echo "canary: refusing to run: $*" >&2; exit 2; }

mkdir -p "$STATE" || refuse "cannot create $STATE"
exec 9>"$STATE/lock"
flock -n 9 || refuse "another canary run holds $STATE/lock"

real() { realpath -m -- "$1"; }
dir=$(real "$DIR")
[[ $dir != "$(real "$SRC")" ]] || refuse "$DIR is the source checkout"
[[ $dir != "$(real "$LIVE")" ]] || refuse "$DIR is the live install $LIVE"
[[ -z $CONFIG || -f ${CONFIG%/}/init.el ]] || refuse "no init.el in $CONFIG (set DOOM_LITE_CONFIG)"
if daemon_live; then refuse "daemon $SOCK already live"; fi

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
# The canary's own worktree is always dirty (rewritten pins), so a marker in its git dir says it is ours; `git reset --hard` and `git clean` must never reach another checkout.
gitdir=$(git -C "$dir" rev-parse --absolute-git-dir)
if [[ ! -e $gitdir/doom-canary && $dir != "$(real "$DEFAULT_DIR")" ]]; then
  if git -C "$dir" symbolic-ref -q HEAD >/dev/null || [[ -n $(git -C "$dir" status --porcelain) ]]; then
    refuse "$dir is not a canary worktree (it is on a branch or has changes)"
  fi
fi
touch "$gitdir/doom-canary"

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

rm -f "$RESULT_KEEP"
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
scrub_doom_env
result=$(mktemp)
rm -f "$result"
trap 'rm -f "$result" "$RESULT_KEEP.tmp"' EXIT
# Keep the result for the CI summary even when a later step fails.
keep_result() { [[ -f $result ]] && cp "$result" "$RESULT_KEEP.tmp" && mv "$RESULT_KEEP.tmp" "$RESULT_KEEP"; }
# run_step NAME COMMAND...: run one step, appending to the log; fail with its name if it fails.
run_step() {
  local name=$1
  shift
  echo "## canary step: $name" >>"$LOG"
  "$@" </dev/null >>"$LOG" 2>&1 || { keep_result; fail "$name"; }
}

DOOM_CANARY_RESULT=$result "$dir/bin/doom" bump --canary >>"$LOG" 2>&1 </dev/null
rc=$?
n=$(canary_result_get "$result" updated)
if [[ $rc -ne 0 || -z $n ]]; then fail bump; fi
keep_result

# Run even when nothing bumped, to catch config and environment drift.
run_step sync "$dir/bin/doom" -! sync
run_step smoke env DOOM_LITE_CONFIG="$CONFIG" "$dir/tests/smoke.sh"
run_step tests "$dir/tests/run.sh"

if [[ $n -eq 0 ]]; then
  finish "no-updates $TODAY" 0 "no updates"
fi
finish "ok $TODAY $n updated" 0 "ok, $n repos updated, all steps passed"
