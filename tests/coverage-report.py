#!/usr/bin/env python3
"""Print the merged simplecov JSON from tests/coverage.el as Markdown."""
import json
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REPORT = ROOT / ".coverage" / "resultset.json"
MODULE_DEPTH = {"modules": 3, "config": 4}  # modules/<category>/<module>, config/modules/<category>/<module>


def sources():
    # Must match the file selection in coverage.el.
    for top in ("lisp", "modules", "config"):
        for f in sorted((ROOT / top).rglob("*.el")):
            if f.name != "packages.el":
                yield f


def group(f):
    parts = f.relative_to(ROOT).parts[:-1]
    return "/".join(parts[:MODULE_DEPTH[parts[0]]] if parts[0] in MODULE_DEPTH else parts) + "/"


def main():
    if not REPORT.is_file():
        print(f"No coverage report at {REPORT}; did COVERAGE=1 tests/run.sh run?", file=sys.stderr)
        return 1
    data = json.loads(REPORT.read_text())["undercover.el"]["coverage"]
    by_path = {str(Path(k).resolve()): v for k, v in data.items()}
    stats = defaultdict(lambda: [0, 0, 0, 0])  # files, relevant, covered, loaded
    missing = 0
    for f in sources():
        s = stats[group(f)]
        s[0] += 1
        lines = by_path.get(str(f.resolve()))
        if lines is None:
            missing += 1
            continue
        s[3] += 1
        hits = [n for n in lines if n is not None]
        s[1] += len(hits)
        s[2] += sum(1 for n in hits if n > 0)

    def pct(s):
        return 100 * s[2] / s[1] if s[1] else 0.0

    total = sum(s[0] for s in stats.values())
    rel = sum(s[1] for s in stats.values())
    cov = sum(s[2] for s in stats.values())
    print("## Line coverage\n")
    overall = f"**{100 * cov / rel:.1f}%** " if rel else "**n/a** "
    print(f"{overall}({cov} of {rel} lines in the {total - missing} of {total} files the tests loaded)\n")
    print("| Directory | Loaded | Lines | Covered | % |")
    print("|---|---:|---:|---:|---:|")
    # Directories with no loaded file are the biggest gaps: first, then ascending by %.
    for name, s in sorted(stats.items(), key=lambda kv: (kv[1][3] > 0, pct(kv[1]), kv[0])):
        shown = f"{pct(s):.1f}" if s[3] else "—"
        print(f"| `{name}` | {s[3]}/{s[0]} | {s[1]} | {s[2]} | {shown} |")
    print(f"\n{missing} of {total} source files have no coverage data (never loaded by any test).")


if __name__ == "__main__":
    sys.exit(main())
