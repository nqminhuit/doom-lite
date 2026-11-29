#!/usr/bin/env bash
# Runs every test; keeps going after a failure and exits non-zero if any failed.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

failed=()
run() {
  echo "== $*"
  "$@" || failed+=("$*")
}

# COVERAGE=1 instruments the sources first and merges into .coverage/ (see tests/coverage.el).
pre=()
if [[ "${COVERAGE:-}" == 1 ]]; then
  rm -f .coverage/resultset.json # merging into a stale report would inflate it
  pre=(-l tests/coverage.el)
fi

run tests/smoke-guard-test.sh
run tests/canary-guard-test.sh
for f in tests/unit/*-tests.el; do
  run emacs --batch -Q "${pre[@]}" -l "$f" -f ert-run-tests-batch-and-exit
done

if [[ ${#failed[@]} -gt 0 ]]; then
  printf 'FAILED: %s\n' "${failed[@]}"
  exit 1
fi
echo "all tests passed"
