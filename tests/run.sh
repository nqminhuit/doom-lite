#!/usr/bin/env bash
# Runs every test; keeps going after a failure and exits non-zero if any failed.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

failed=()
log=$(mktemp)
trap 'rm -f "$log"' EXIT
run() {
  echo "== $*"
  "$@" 2>&1 | tee -a "$log" || failed+=("$*")
}

# COVERAGE=1 instruments the sources first and merges into .coverage/ (see tests/coverage.el).
pre=()
if [[ "${COVERAGE:-}" == 1 ]]; then
  rm -f .coverage/resultset.json # merging into a stale report would inflate it
  pre=(-l tests/coverage.el)
fi

run tests/smoke-guard-test.sh
run tests/canary-guard-test.sh
run tests/canary-result-test.sh
run tests/compile-check-test.sh
run tests/compile-check.sh
for f in tests/unit/*-tests.el; do
  run emacs --batch -Q "${pre[@]}" -l "$f" -f ert-run-tests-batch-and-exit
done

# ERT summary: "Ran N tests, M results as expected, K unexpected, S skipped".
skipped=$(sed -nE 's/^Ran .*, ([0-9]+) skipped.*/\1/p' "$log" | awk '{ s += $1 } END { print s + 0 }')

if [[ ${#failed[@]} -gt 0 ]]; then
  printf 'FAILED: %s\n' "${failed[@]}"
  echo "$skipped skipped"
  exit 1
fi
echo "all tests passed ($skipped skipped)"
