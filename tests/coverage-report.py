#!/usr/bin/env python3
"""Print the merged simplecov JSON from tests/coverage.el as Markdown."""
import json
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REPORT = ROOT / ".coverage" / "resultset.json"
MODULE_DEPTH = 3  # modules/<category>/<module>


def sources():
    # Must match the file selection in coverage.el.
    for top in ("lisp", "modules"):
        for f in sorted((ROOT / top).rglob("*.el")):
            if f.name != "packages.el":
                yield f


def group(f):
    parts = f.relative_to(ROOT).parts[:-1]
    return "/".join(parts[:MODULE_DEPTH] if parts[0] == "modules" else parts) + "/"


def main():
    data = json.loads(REPORT.read_text())["undercover.el"]["coverage"]
    by_path = {str(Path(k).resolve()): v for k, v in data.items()}
    stats = defaultdict(lambda: [0, 0, 0])  # files, relevant, covered
    missing = 0
    for f in sources():
        s = stats[group(f)]
        s[0] += 1
        lines = by_path.get(str(f.resolve()))
        if lines is None:
            missing += 1
            continue
        hits = [n for n in lines if n is not None]
        s[1] += len(hits)
        s[2] += sum(1 for n in hits if n > 0)

    def pct(s):
        return 100 * s[2] / s[1] if s[1] else 0.0

    rel = sum(s[1] for s in stats.values())
    cov = sum(s[2] for s in stats.values())
    print("## Line coverage\n")
    print(f"**{100 * cov / rel:.1f}%** ({cov} of {rel} lines in files the tests loaded)\n")
    print("| Directory | Files | Lines | Covered | % |")
    print("|---|---:|---:|---:|---:|")
    for name, s in sorted(stats.items(), key=lambda kv: (pct(kv[1]), kv[0])):
        print(f"| `{name}` | {s[0]} | {s[1]} | {s[2]} | {pct(s):.1f} |")
    print(f"\n{missing} of {sum(s[0] for s in stats.values())} source files have no coverage data (never loaded by any test).")


if __name__ == "__main__":
    sys.exit(main())
