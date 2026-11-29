#!/usr/bin/env bash
# Checks tests/canary.sh against a throwaway repo, HOME and stub emacsclient/bin/doom; never runs Emacs or touches real dirs.
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

export HOME=$TMP/home GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
mkdir -p "$HOME/.config/doom-lite" "$TMP/stubs"
unset DOOM_CANARY_DIR DOOM_CANARY_REF DOOM_LITE_CONFIG XDG_STATE_HOME
export XDG_STATE_HOME=$TMP/state

# shellcheck disable=SC2016  # the stub must expand its own variables
printf '#!/bin/sh\n[ "$STUB_LIVE" = 1 ]\n' >"$TMP/stubs/emacsclient"
chmod +x "$TMP/stubs/emacsclient"
export PATH=$TMP/stubs:$PATH STUB_LIVE=0

# Source checkout with an origin whose bin/doom is a stub driven by STUB_DOOM.
git init -q --bare -b master "$TMP/origin.git"
src=$TMP/src
git clone -q "$TMP/origin.git" "$src" 2>/dev/null
mkdir -p "$src/bin" "$src/tests" "$src/config"
touch "$src/config/init.el"
cp "$ROOT/tests/canary.sh" "$src/tests/canary.sh"
cat >"$src/bin/doom" <<'STUB'
#!/bin/sh
case "$STUB_DOOM" in
  ok) echo "2 of 9 repos have updates"; echo "## canary step: sync"; echo "## canary step: smoke"; echo "## canary step: tests" ;;
  none) echo "All pins are current"; echo "## canary step: sync"; echo "## canary step: smoke"; echo "## canary step: tests" ;;
  nonesmoke) echo "All pins are current"; echo "## canary step: sync"; echo "## canary step: smoke"; exit 1 ;;
  cfg) echo "$DOOMDIR" >"$STUB_OUT"; echo "All pins are current" ;;
  smoke) echo "1 of 9 repos have updates"; echo "## canary step: sync"; echo "## canary step: smoke"; exit 1 ;;
  bump) echo "Could not resolve everything"; exit 1 ;;
esac
STUB
chmod +x "$src/bin/doom"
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
expect "reset keeps .local" test -e "$dir/.local/keep"
expect "reset drops untracked files" test ! -e "$dir/junk"
check "smoke failure" 1 "FAILED at step smoke" STUB_DOOM=smoke
status_is "fail $today smoke $state/$today.log"
check "no-updates smoke failure" 1 "FAILED at step smoke" STUB_DOOM=nonesmoke
status_is "fail $today smoke $state/$today.log"
check "bump failure" 1 "FAILED at step bump" STUB_DOOM=bump
status_is "fail $today bump $state/$today.log"
expect "same-day runs append to one log" test "$(grep -c '^=== canary' "$state/$today.log")" -eq 7

for i in $(seq -w 1 35); do : >"$state/2020-01-$i.log"; done
check "run after old logs" 0 "no updates" STUB_DOOM=none
expect "log rotation keeps 30" test "$(find "$state" -name '*.log' | wc -l)" -eq 30
expect "log rotation keeps today's, drops the oldest" test -e "$state/$today.log" -a ! -e "$state/2020-01-01.log"

flock "$state/lock" sleep 5 &
holder=$!
sleep 0.5
check "overlapping run refused" 2 "holds" STUB_DOOM=ok
kill "$holder" 2>/dev/null
wait "$holder" 2>/dev/null

[[ $fails -eq 0 ]] || { echo "$fails failure(s)"; exit 1; }
echo "all passed"
