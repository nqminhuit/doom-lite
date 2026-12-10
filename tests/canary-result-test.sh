#!/usr/bin/env bash
# Checks the reader functions in tests/canary-result.sh against hand-written result files; runs no bump and no Emacs.
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# shellcheck source=canary-result.sh
source "$ROOT/tests/canary-result.sh"

fails=0
# check NAME WANT_OUTPUT WANT_EXIT COMMAND...: runs COMMAND; its stdout (trailing newlines dropped) and exit status must match.
check() {
  local name=$1 want=$2 code=$3 out rc
  shift 3
  out=$("$@" 2>/dev/null)
  rc=$?
  if [[ $out == "$want" && $rc -eq $code ]]; then
    echo "ok   $name"
  else
    echo "FAIL $name (exit $rc, want $code; output '$out', want '$want')"
    fails=$((fails + 1))
  fi
}

repeated=$TMP/repeated
printf 'updated=1\ntotal=3\nupdated=2\ntotal=5\npin=alpha 1111 2222\npin=beta 3333 4444\n' >"$repeated"
no_newline=$TMP/no-newline
printf 'updated=4\ntotal=7' >"$no_newline"
no_pins=$TMP/no-pins
printf 'updated=0\ntotal=3\n' >"$no_pins"

check "get returns the last value of a repeated key" "2" 0 canary_result_get "$repeated" updated
check "get returns the last total" "5" 0 canary_result_get "$repeated" total
check "get on a missing key fails with no output" "" 1 canary_result_get "$repeated" nokey
check "get on a missing file fails with no output" "" 1 canary_result_get "$TMP/missing" updated
check "get reads a last line without a trailing newline" "7" 0 canary_result_get "$no_newline" total

check "pins prints each pin as REPO OLD NEW" $'alpha 1111 2222\nbeta 3333 4444' 0 canary_result_pins "$repeated"
check "pins prints nothing when the file has no pins" "" 0 canary_result_pins "$no_pins"
check "pins prints nothing for a missing file" "" 0 canary_result_pins "$TMP/missing"

[[ $fails -eq 0 ]] || { echo "$fails failure(s)"; exit 1; }
echo "all passed"
