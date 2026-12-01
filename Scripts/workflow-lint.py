#!/usr/bin/env python3
"""Scripts/workflow-lint.py: fail if a workflow has a comment or blank line
right after a backslash-continued shell line. Inside a `run:` block such a
line ends the command there; the rest runs as a separate command or not at
all. No dependencies (works on a bare CI runner).
Usage: Scripts/workflow-lint.py [files...]  (default: .github/workflows/*.y*ml)
"""
import glob, sys

files = sys.argv[1:] or sorted(glob.glob(".github/workflows/*.yml") + glob.glob(".github/workflows/*.yaml"))
bad = 0
for f in files:
    lines = open(f, encoding="utf-8").read().split("\n")
    for i in range(len(lines) - 1):
        if lines[i].rstrip().endswith("\\"):
            nxt = lines[i + 1].strip()
            if nxt.startswith("#") or nxt == "":
                print(f"{f}:{i + 2}: breaks the continued command on line {i + 1}: {nxt or '(blank line)'!r}")
                bad += 1
print("workflow-lint: OK" if not bad else f"workflow-lint: {bad} problem(s)")
sys.exit(1 if bad else 0)
