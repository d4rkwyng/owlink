#!/usr/bin/env python3
"""Copy testGateScreenshots' attachments out of an exported xcresult folder.

Usage: ios-gate-import.py <attachments-dir> <out-dir> <device> <expected-count>

Reads <attachments-dir>/manifest.json (written by `xcresulttool export
attachments`) and copies every attachment named gate-<screen>.png to
<out-dir>/<device>-<screen>.png. Fails closed: exit status 0 only when
exactly <expected-count> images were exported and copied. A missing or
unreadable manifest, a missing exported file, or any other count (including
zero) exits 1 and says why.
"""
import json
import os
import re
import shutil
import sys


def main(argv):
    if len(argv) != 5:
        print(__doc__, file=sys.stderr)
        return 2
    att, out, device, expected = argv[1:5]
    try:
        expected = int(expected)
    except ValueError:
        print(f"IMPORT FAIL {device}: expected count {argv[4]!r} is not a number", file=sys.stderr)
        return 2
    if expected < 1:
        print(f"IMPORT FAIL {device}: expected count must be at least 1, got {expected}", file=sys.stderr)
        return 1
    try:
        with open(os.path.join(att, "manifest.json")) as f:
            manifest = json.load(f)
    except (OSError, ValueError) as e:
        print(f"IMPORT FAIL {device}: no readable manifest.json in {att}: {e}", file=sys.stderr)
        return 1
    copied = 0
    try:
        for test in manifest:
            for a in test.get("attachments", []):
                m = re.match(r"gate-([A-Za-z0-9-]+?)(_\d+_[0-9A-F-]+)?\.png$", a.get("suggestedHumanReadableName", ""))
                if m:
                    shutil.copyfile(os.path.join(att, a["exportedFileName"]), os.path.join(out, f"{device}-{m.group(1)}.png"))
                    copied += 1
    except (OSError, KeyError, TypeError, AttributeError) as e:
        print(f"IMPORT FAIL {device}: bad manifest or missing exported file: {e!r}", file=sys.stderr)
        return 1
    if copied != expected:
        print(f"IMPORT FAIL {device}: exported {copied} image(s), expected {expected}", file=sys.stderr)
        return 1
    print(f"import ok {device}: {copied} of {expected} image(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
