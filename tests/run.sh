#!/usr/bin/env bash
# Runs every test; keeps going after a failure and exits non-zero if any failed.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# TEST_JOBS=N runs N checks at once (default: all cores); each writes its own log, printed in order below.
njobs=${TEST_JOBS:-$(nproc)}
[[ $njobs =~ ^[1-9][0-9]*$ ]] || { echo "TEST_JOBS must be a positive integer, got: $njobs" >&2; exit 2; }
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT

# COVERAGE=1 instruments the sources first and merges into .coverage/ (see tests/coverage.el).
# Concurrent Emacs processes would race on that one resultset.json, so coverage runs serially.
pre=()
if [[ "${COVERAGE:-}" == 1 ]]; then
  rm -f .coverage/resultset.json # merging into a stale report would inflate it
  pre=(-l tests/coverage.el)
  njobs=1
fi

cmds=(
  "tests/smoke-guard-test.sh"
  "tests/canary-guard-test.sh"
  "tests/canary-result-test.sh"
  "tests/compile-check-test.sh"
  "tests/compile-check.sh"
)
for f in tests/unit/*-tests.el; do
  cmds+=("emacs --batch -Q ${pre[*]:+${pre[*]} }-l $f -f ert-run-tests-batch-and-exit")
done

for i in "${!cmds[@]}"; do
  while (($(jobs -rp | wc -l) >= njobs)); do wait -n || true; done
  # shellcheck disable=SC2086 # cmds hold no quoting; word splitting is intended
  { ${cmds[$i]} >"$dir/$i.log" 2>&1 && echo 0 || echo $?; } >"$dir/$i.rc" &
done
wait

failed=()
log="$dir/all.log"
: >"$log"
for i in "${!cmds[@]}"; do
  echo "== ${cmds[$i]}"
  cat "$dir/$i.log" | tee -a "$log"
  [[ "$(<"$dir/$i.rc")" == 0 ]] || failed+=("${cmds[$i]}")
done

# ERT summary: "Ran N tests, M results as expected, K unexpected, S skipped".
skipped=$(sed -nE 's/^Ran .*, ([0-9]+) skipped.*/\1/p' "$log" | awk '{ s += $1 } END { print s + 0 }')

if [[ ${#failed[@]} -gt 0 ]]; then
  printf 'FAILED: %s\n' "${failed[@]}"
  echo "$skipped skipped"
  exit 1
fi
echo "all tests passed ($skipped skipped)"
