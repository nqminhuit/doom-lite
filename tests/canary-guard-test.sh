#!/usr/bin/env bash
# Checks tests/canary.sh against a throwaway repo, HOME and stub emacsclient/bin/doom; never runs Emacs or touches real dirs.
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

export HOME=$TMP/home GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
mkdir -p "$HOME/.config/doom-lite" "$TMP/stubs"
unset DOOM_CANARY_DIR DOOM_CANARY_REF DOOM_LITE_CONFIG DOOM_CANARY_RESULT XDG_STATE_HOME
export XDG_STATE_HOME=$TMP/state

# shellcheck disable=SC2016  # the stub must expand its own variables
printf '#!/bin/sh\n[ "$STUB_LIVE" = 1 ]\n' >"$TMP/stubs/emacsclient"
chmod +x "$TMP/stubs/emacsclient"
export PATH=$TMP/stubs:$PATH STUB_LIVE=0

# Each stub appends "STEP DOOM_CANARY_RESULT-or-unset" to $STUB_LOG, so the order and environment of the steps can be checked.
calls=$TMP/calls
export STUB_LOG=$calls

# Source checkout with an origin whose steps are stubs: bin/doom (bump and sync), tests/smoke.sh and tests/run.sh.
git init -q --bare -b master "$TMP/origin.git"
src=$TMP/src
git clone -q "$TMP/origin.git" "$src" 2>/dev/null
mkdir -p "$src/bin" "$src/tests" "$src/config"
touch "$src/config/init.el"
cp "$ROOT/tests/canary.sh" "$ROOT/tests/canary-result.sh" "$ROOT/tests/lib.sh" "$src/tests/"
cat >"$src/bin/doom" <<'STUB'
#!/bin/sh
case "$1" in
  -!)
    echo "sync ${DOOM_CANARY_RESULT-unset}" >>"$STUB_LOG"
    exit "${STUB_SYNC:-0}" ;;
  bump)
    echo "bump ${DOOM_CANARY_RESULT-unset}" >>"$STUB_LOG"
    case "$STUB_DOOM" in
      ok) printf 'updated=2\ntotal=9\npin=alpha 1111 2222\npin=beta 3333 4444\n' >"$DOOM_CANARY_RESULT"; exit 0 ;;
      none) printf 'updated=0\ntotal=9\n' >"$DOOM_CANARY_RESULT"; exit 0 ;;
      cfg) printf 'updated=0\ntotal=9\n' >"$DOOM_CANARY_RESULT"; echo "$DOOMDIR" >"$STUB_OUT"; exit 0 ;;
      noresult) exit 0 ;;
      unresolved) echo "Could not resolve 1 repo(s)" >&2; exit 1 ;;
      *) exit 1 ;;
    esac ;;
esac
STUB
cat >"$src/tests/smoke.sh" <<'STUB'
#!/bin/sh
echo "smoke ${DOOM_CANARY_RESULT-unset}" >>"$STUB_LOG"
exit "${STUB_SMOKE:-0}"
STUB
cat >"$src/tests/run.sh" <<'STUB'
#!/bin/sh
echo "tests ${DOOM_CANARY_RESULT-unset}" >>"$STUB_LOG"
exit "${STUB_TESTS:-0}"
STUB
chmod +x "$src/bin/doom" "$src/tests/smoke.sh" "$src/tests/run.sh"
git -C "$src" checkout -q -b master
git -C "$src" add -A
git -C "$src" commit -q -m init
git -C "$src" push -q origin master
canary=$src/tests/canary.sh
dir=$TMP/canary-wt
state=$XDG_STATE_HOME/doom-lite-canary
export DOOM_CANARY_DIR=$dir

fails=0
# check NAME EXPECTED_CODE OUTPUT_SUBSTRING [VAR=VALUE...]; runs the canary with those variables.
check() {
  local name=$1 code=$2 want=$3 out rc
  shift 3
  : >"$calls"
  out=$(env "$@" "$canary" 2>&1 </dev/null)
  rc=$?
  if [[ $rc -eq $code && $out == *"$want"* ]]; then
    echo "ok   $name"
  else
    echo "FAIL $name (exit $rc, want $code; output: $out)"
    fails=$((fails + 1))
  fi
}
# expect NAME CONDITION...: runs the test command and counts a failure if it is false.
expect() {
  local name=$1
  shift
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; fails=$((fails + 1)); fi
}
status_is() {
  local got
  got=$(cat "$state/last-status" 2>/dev/null)
  if [[ $got == "$1" ]]; then echo "ok   last-status: $1"; else echo "FAIL last-status '$got', want '$1'"; fails=$((fails + 1)); fi
}
# steps_are NAME WANT: the stubs must have run exactly the steps WANT (space-separated, in order).
steps_are() {
  local got
  got=$(awk '{print $1}' "$calls" | paste -sd' ' -)
  if [[ $got == "$2" ]]; then echo "ok   $1"; else echo "FAIL $1 (steps '$got', want '$2')"; fails=$((fails + 1)); fi
}
# only_bump_sees_result: sync, smoke and tests must not see DOOM_CANARY_RESULT; bump must.
only_bump_sees_result() {
  ! grep -v '^bump ' "$calls" | grep -qv ' unset$' && grep -q '^bump /' "$calls"
}
pins_kept() { grep -qx 'pin=alpha 1111 2222' "$state/last-result" && grep -qx 'pin=beta 3333 4444' "$state/last-result"; }
today=$(date +%F)

check "source checkout refused" 2 "source checkout" DOOM_CANARY_DIR="$src"
check "live install refused" 2 "live install" DOOM_CANARY_DIR="$HOME/.config/doom-lite"
check "live install refused via .." 2 "live install" DOOM_CANARY_DIR="$HOME/.config/x/../doom-lite"
mkdir "$TMP/plain"
check "plain directory refused" 2 "not a git worktree" DOOM_CANARY_DIR="$TMP/plain"
git init -q "$TMP/foreign"
check "foreign repo refused" 2 "not a worktree of" DOOM_CANARY_DIR="$TMP/foreign"
check "live smoke daemon refused" 2 "already live" STUB_LIVE=1 STUB_DOOM=ok
check "missing config refused" 2 "no init.el" DOOM_LITE_CONFIG="$TMP/nocfg" STUB_DOOM=ok
expect "refusals created no worktree" test ! -e "$dir"

mkdir -p "$HOME/.config/doom-lite/.local/etc/tree-sitter"
touch "$HOME/.config/doom-lite/.local/etc/tree-sitter/libtree-sitter-go.so"
check "ok run" 0 "2 repos updated" STUB_DOOM=ok
status_is "ok $today 2 updated"
steps_are "ok run: bump, then sync, smoke and tests in order" "bump sync smoke tests"
expect "ok run: steps do not see DOOM_CANARY_RESULT" only_bump_sees_result
expect "ok run keeps the pin lines as last-result" pins_kept
expect "worktree created" test -f "$dir/.git"
expect "grammars are seeded from the live install" test -e "$dir/.local/etc/tree-sitter/libtree-sitter-go.so"
mkdir "$TMP/grammars" && touch "$TMP/grammars/libtree-sitter-java.so"
check "grammars dir run" 0 "no updates" STUB_DOOM=none DOOM_CANARY_GRAMMARS="$TMP/grammars"
expect "grammars are copied from DOOM_CANARY_GRAMMARS" test -e "$dir/.local/etc/tree-sitter/libtree-sitter-java.so"
check "default config run" 0 "no updates" STUB_DOOM=cfg STUB_OUT="$TMP/doomdir"
expect "default config is the worktree's own" test "$(cat "$TMP/doomdir")" = "$dir/config/"
mkdir -p "$dir/.local" && touch "$dir/.local/keep" "$dir/junk"
check "no-updates run" 0 "no updates" STUB_DOOM=none
status_is "no-updates $today"
steps_are "no-updates run still runs sync, smoke and tests" "bump sync smoke tests"
expect "reset keeps .local" test -e "$dir/.local/keep"
expect "reset drops untracked files" test ! -e "$dir/junk"
check "smoke failure" 1 "FAILED at step smoke" STUB_DOOM=ok STUB_SMOKE=1
status_is "fail $today smoke $state/$today.log"
steps_are "smoke failure: tests not run" "bump sync smoke"
expect "smoke failure keeps last-result" pins_kept
check "no-updates smoke failure" 1 "FAILED at step smoke" STUB_DOOM=none STUB_SMOKE=1
status_is "fail $today smoke $state/$today.log"
steps_are "no-updates smoke failure: tests not run" "bump sync smoke"
check "sync failure" 1 "FAILED at step sync" STUB_DOOM=ok STUB_SYNC=1
status_is "fail $today sync $state/$today.log"
steps_are "sync failure: smoke and tests not run" "bump sync"
expect "sync failure keeps last-result" pins_kept
check "tests failure" 1 "FAILED at step tests" STUB_DOOM=ok STUB_TESTS=1
status_is "fail $today tests $state/$today.log"
steps_are "tests failure: all steps before it ran" "bump sync smoke tests"
expect "tests failure keeps last-result" pins_kept
expect "last-result from the previous run is there before the bump failure" test -f "$state/last-result"
check "bump failure" 1 "FAILED at step bump" STUB_DOOM=bump
status_is "fail $today bump $state/$today.log"
steps_are "bump failure: no step ran" "bump"
expect "bump failure removes the stale last-result" test ! -e "$state/last-result"
check "bump exits 0 without a result" 1 "FAILED at step bump" STUB_DOOM=noresult
status_is "fail $today bump $state/$today.log"
steps_are "missing result: no step ran" "bump"
expect "missing result leaves no last-result" test ! -e "$state/last-result"
expect "same-day runs append to one log" test "$(grep -c '^=== canary' "$state/$today.log")" -eq 10
check "unresolved repo fails at bump" 1 "FAILED at step bump" STUB_DOOM=unresolved
status_is "fail $today bump $state/$today.log"
steps_are "unresolved repo: no step ran" "bump"
expect "unresolved repo leaves no last-result" test ! -e "$state/last-result"

for i in $(seq -w 1 35); do : >"$state/2020-01-$i.log"; done
check "run after old logs" 0 "no updates" STUB_DOOM=none
expect "log rotation keeps 30" test "$(find "$state" -name '*.log' | wc -l)" -eq 30
expect "log rotation keeps today's, drops the oldest" test -e "$state/$today.log" -a ! -e "$state/2020-01-01.log"

# Only a worktree the canary made, or a clean detached one, may be reset: anything else is refused untouched.
wt_branch=$TMP/wt-branch
git -C "$src" worktree add -q -b wt-branch "$wt_branch" master
echo work >"$wt_branch/branch-file"
git -C "$wt_branch" add branch-file
git -C "$wt_branch" commit -q -m "branch work"
branch_head=$(git -C "$wt_branch" rev-parse HEAD)
check "unmarked branch worktree refused" 2 "is not a canary worktree" DOOM_CANARY_DIR="$wt_branch" STUB_DOOM=ok
expect "refused branch worktree keeps its commit" test "$(git -C "$wt_branch" rev-parse HEAD)" = "$branch_head"
expect "refused branch worktree keeps its files" test -f "$wt_branch/branch-file"

wt_dirty=$TMP/wt-dirty
git -C "$src" worktree add -q --detach "$wt_dirty" master
echo edit >>"$wt_dirty/config/init.el"
check "unmarked dirty detached worktree refused" 2 "is not a canary worktree" DOOM_CANARY_DIR="$wt_dirty" STUB_DOOM=ok
expect "refused dirty worktree keeps the change" grep -qx edit "$wt_dirty/config/init.el"

wt_clean=$TMP/wt-clean
git -C "$src" worktree add -q --detach "$wt_clean" master
check "unmarked clean detached worktree accepted" 0 "no updates" DOOM_CANARY_DIR="$wt_clean" STUB_DOOM=none
expect "accepted clean worktree is marked" test -e "$(git -C "$wt_clean" rev-parse --absolute-git-dir)/doom-canary"
echo edit >>"$wt_clean/config/init.el"
check "marked dirty worktree accepted" 0 "no updates" DOOM_CANARY_DIR="$wt_clean" STUB_DOOM=none

flock "$state/lock" sleep 5 &
holder=$!
for _ in $(seq 100); do flock -n "$state/lock" true || break; sleep 0.1; done
check "overlapping run refused" 2 "holds" STUB_DOOM=ok
kill "$holder" 2>/dev/null
wait "$holder" 2>/dev/null

[[ $fails -eq 0 ]] || { echo "$fails failure(s)"; exit 1; }
echo "all passed"
