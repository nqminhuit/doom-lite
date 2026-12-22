#!/usr/bin/env bash
# Checks tests/compile-check.sh on throwaway copies of lisp/, config/modules/minh, modules/doom and the allow-list; the probes are appended to the copies only.
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# The checker writes its temp dir under TMPDIR, so a private one shows whether a run left anything behind.
export TMPDIR=$TMP/tmp
mkdir "$TMPDIR"

STRINGS=lisp/lib/strings.el
UTILS=config/modules/minh/utils/autoload.el
ALLOW=tests/compile-allow.eld
CLI_ENTRY='("lisp/doom-cli.el" "Unused lexical variable ‘i’" "False positive: test")'
OPERATOR_ENTRY='("config/modules/minh/utils/config.el" "evil-change-without-register" "false positive")'
PROBE_FN='(defun doom--cc-probe () (doom--no-such-fn-xyz))'
OBSOLETE_FN='(defun doom--cc-obsolete () (point-at-bol))'
FREE_FN='(defun doom--cc-free () doom--no-such-var-xyz)'

fails=0
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
# check NAME COMMAND...: passes when COMMAND succeeds.
check() {
  local name=$1
  shift
  if "$@"; then pass "$name"; else fail "$name"; fi
}

# new_copy NAME: makes a fresh copy of the checker's inputs under $TMP/NAME and prints its path.
new_copy() {
  local dir=$TMP/$1
  mkdir -p "$dir/tests"
  cp -r "$ROOT/lisp" "$dir/"
  mkdir -p "$dir/config/modules" "$dir/modules"
  cp -r "$ROOT/config/modules/minh" "$dir/config/modules/"
  cp -r "$ROOT/modules/doom" "$dir/modules/"
  cp "$ROOT/tests/compile-check.el" "$ROOT/tests/compile-check.sh" "$ROOT/tests/compile-allow.eld" "$dir/tests/"
  echo "$dir"
}

# append_line FILE TEXT: appends TEXT as the file's new last line.
append_line() { printf '\n%s\n' "$2" >>"$1"; }

# write_allow DIR ENTRY...: replaces the copy's allow-list with the given entries.
write_allow() {
  local dir=$1
  shift
  { echo '('; printf '%s\n' "$@"; echo ')'; } >"$dir/$ALLOW"
}

# run_check DIR: runs the copy's checker; sets OUT (stdout and stderr) and RC.
run_check() {
  OUT=$(bash "$1/tests/compile-check.sh" 2>&1)
  RC=$?
}

last_line() { tail -n 1 <<<"$OUT"; }

copies=()

# a. unmodified copy
dir=$(new_copy clean)
copies+=("$dir")
run_check "$dir"
check "unmodified copy exits 0" [ "$RC" -eq 0 ]
check "unmodified copy ends with ok" [ "$(last_line)" = "compile-check: ok" ]

# b. undefined function
dir=$(new_copy undefined-fn)
copies+=("$dir")
append_line "$dir/$STRINGS" "$PROBE_FN"
probe_line=$(wc -l <"$dir/$STRINGS")
run_check "$dir"
check "undefined function exits 1" [ "$RC" -eq 1 ]
check "undefined function reported at the probe line" grep -qF "$STRINGS:$probe_line: [function not known to be defined]" <<<"$OUT"
check "undefined function names the probe callee" grep -qF 'doom--no-such-fn-xyz' <<<"$OUT"

# c. obsolete function
dir=$(new_copy obsolete)
copies+=("$dir")
append_line "$dir/$STRINGS" "$OBSOLETE_FN"
run_check "$dir"
check "obsolete function exits 1" [ "$RC" -eq 1 ]
check "obsolete function reported as obsolete" grep -qE "^$STRINGS:[0-9]+: \[obsolete\].*point-at-bol" <<<"$OUT"

# d. free variable
dir=$(new_copy free-var)
copies+=("$dir")
append_line "$dir/$STRINGS" "$FREE_FN"
run_check "$dir"
check "free variable exits 1" [ "$RC" -eq 1 ]
check "free variable reported as free variable" grep -qE "^$STRINGS:[0-9]+: \[free variable\].*doom--no-such-var-xyz" <<<"$OUT"

# d2. undefined repo function in a config file
dir=$(new_copy config-undefined-fn)
copies+=("$dir")
append_line "$dir/$UTILS" '(defun m--cc-probe () (m--no-such-fn-xyz))'
run_check "$dir"
check "config undefined function exits 1" [ "$RC" -eq 1 ]
check "config undefined function is reported" grep -qE "^$UTILS:[0-9]+: \[function not known to be defined\].*m--no-such-fn-xyz" <<<"$OUT"

# d3. undefined repo function with a prefix that the repo list must cover
dir=$(new_copy config-containerfile-fn)
copies+=("$dir")
append_line "$dir/$UTILS" '(defun containerfile--cc-probe () (containerfile-nope))'
run_check "$dir"
check "config containerfile function exits 1" [ "$RC" -eq 1 ]
check "config containerfile function is reported" grep -qE "^$UTILS:[0-9]+: \[function not known to be defined\].*containerfile-nope" <<<"$OUT"

# e. allow-list entry that matches nothing
dir=$(new_copy unused-entry)
copies+=("$dir")
write_allow "$dir" "$CLI_ENTRY" "$OPERATOR_ENTRY" '("lisp/doom.el" "no such warning" "test")'
run_check "$dir"
check "unused allow-list entry exits 1" [ "$RC" -eq 1 ]
check "unused allow-list entry is reported" grep -qF 'unused entry' <<<"$OUT"

# f. allow-list entry without a reason
dir=$(new_copy no-reason)
copies+=("$dir")
write_allow "$dir" '("lisp/doom-cli.el" "Unused lexical variable ‘i’")'
run_check "$dir"
check "allow-list entry without reason exits 1" [ "$RC" -eq 1 ]
check "allow-list entry without reason is reported" grep -qF 'has no reason' <<<"$OUT"

# f2. allow-list entry with a blank reason
dir=$(new_copy blank-reason)
copies+=("$dir")
write_allow "$dir" '("lisp/doom-cli.el" "Unused lexical variable ‘i’" " ")'
run_check "$dir"
check "allow-list entry with blank reason exits 1" [ "$RC" -eq 1 ]
check "allow-list entry with blank reason is reported" grep -qF 'has no reason' <<<"$OUT"

# g. undefined function, allow-listed
dir=$(new_copy allowed)
copies+=("$dir")
append_line "$dir/$STRINGS" "$PROBE_FN"
write_allow "$dir" "$CLI_ENTRY" "$OPERATOR_ENTRY" '("lisp/lib/strings.el" "doom--no-such-fn-xyz" "test")'
run_check "$dir"
check "allow-listed probe exits 0" [ "$RC" -eq 0 ]
check "allow-listed probe ends with ok" [ "$(last_line)" = "compile-check: ok" ]

# h. no .elc written into lisp/ and no checker temp dir left in TMPDIR
for dir in "${copies[@]}"; do
  check "no .elc under $(basename "$dir")/lisp" [ -z "$(find "$dir/lisp" -name '*.elc' -print -quit)" ]
done
check "no compile-check temp dir left in TMPDIR" [ -z "$(find "$TMPDIR" -mindepth 1 -maxdepth 1 -name 'compile-check*' -print -quit)" ]

[[ $fails -eq 0 ]] || { echo "$fails failure(s)"; exit 1; }
echo "all passed"
