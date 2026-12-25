#!/usr/bin/env python3
"""Scripts/ci/ios-connect-retry.py: decision logic for the ios-test connect retry (tools-07).

  ios-connect-retry.py classify --log LOG [--log LOG ...] [--xcresult DIR]
                                [--repo ROOT] [--bundles "A B C"]
  ios-connect-retry.py sim-udid NAME OS        (reads `simctl list devices -j` on stdin)
  ios-connect-retry.py passed --log LOG [--log LOG ...] [--repo ROOT]
                             exit 0 only if Core, AI and Snapshot each have their
                             OWN pass line (fail closed; HK-47 2026-12-08). Snapshot
                             may have recovered a flake (see passed_bundles).

classify prints ONE line and exits 0:
  DONE                       every bundle has its pass marker in the log
  RETRY <bundle> [<bundle>]  the NO-CONNECTION case: the log says "hung before
                             establishing connection", nothing failed, and these
                             bundles did not complete; a second line
                             "WHY <bundle> (<reason>), ..." says why per bundle
  NO <reason>                anything else: do not retry, fail as before

NO-CONNECTION means ALL of: the log has "hung before establishing connection";
no watchdog "::error::ios-test silent" line; no build failure; no test whose
last event is a failure (a test that failed once and passed on the
-retry-tests-on-failure repetition is recovered); the result bundle, if given
and readable, reports failedTests == 0; and at least one bundle is incomplete.

A bundle is complete when its own pass marker is in the log:
  OwlinkSnapshotTests  Test Suite 'OwlinkSnapshotTests.xctest' passed
  OwlinkCoreTests      the LAST Swift Testing run (block between "Test run
  OwlinkAITests        started" lines) that belongs to it ends in
                       "Test run with N tests ... passed". The log does not name
                       the bundle, so a run belongs to the bundle whose test
                       directory declares most of the suite and test names the
                       run printed (Tests/CedricCoreTests, Tests/CedricAITests).
"""
import json
import os
import re
import subprocess
import sys

DEFAULT_BUNDLES = ["OwlinkCoreTests", "OwlinkAITests", "OwlinkSnapshotTests"]
SWIFT_TESTING_DIRS = {"OwlinkCoreTests": "Tests/CedricCoreTests", "OwlinkAITests": "Tests/CedricAITests"}
SNAPSHOT = "OwlinkSnapshotTests"
HUNG = "hung before establishing connection"
# The result bundle's own record of the runner hang: BOTH must match exactly (tools-07b, HK-47
# 2026-12-13); a real test failure that merely quotes or contains the sentence is a real failure.
HANG_TEXT = "The test runner hung before establishing connection."
HANG_NAME = re.compile(r"xctest \(\d+\) encountered an error")

RUN_START = re.compile(r"◇ Test run started\.")
RUN_END = re.compile(r"Test run with \d+ tests?\b.*\b(passed|failed)\b")  # any prefix: '━' on pass, '✘' on fail
NAMES = re.compile(r"◇ (?:Suite (\w+) started|Test (\w+)\(\) started)")
ST_PASS = re.compile(r"✔ Test (\w+\([^)]*\)) passed")
ST_FAIL = re.compile(r"✘ Test (\w+\([^)]*\)) (?:failed after|recorded an issue)")
X_PASS = re.compile(r"Test Case '(-\[[^\]]+\])' passed")
X_FAIL = re.compile(r"Test Case '(-\[[^\]]+\])' failed")
FAILING_ENTRY = re.compile(r"^\s+(?:\w+\.)?(\w+\([^)]*\))\s*$")
SNAP_PASS = re.compile(r"Test Suite 'OwlinkSnapshotTests\.xctest' passed")
SNAP_END_FAILED = re.compile(r"Test Suite 'OwlinkSnapshotTests\.xctest' failed")
SNAP_STARTED = re.compile(r"Test Suite 'OwlinkSnapshotTests\.xctest' started|\[OwlinkSnapshotTests\.")
# Own pass lines (HK-47 2026-12-08, fail closed; the same lines land-pr2.sh checks). A bundle
# counts as PASSED only with its own line. Core and AI print the same kind of line, so whose
# it is comes from the names the run printed (last_runs), never from the size of the count: AI
# passed 1000 tests and was then taken for Core (run 51407202378). The minimum refuses a run
# cut short, such as the few tests left after a crash and restart.
ST_PASS_LINE = re.compile(r"Test run with ([0-9]+) tests in [0-9]+ suites passed")
MIN_TESTS = {"OwlinkCoreTests": 1000, "OwlinkAITests": 100}
# Up to 9 skipped tests: the Keychain test skips itself where a test bundle has no entitlements (run 51824778562).
SNAP_PASS_LINE = re.compile(r"Executed [0-9]{3,} tests, with (?:[0-9] tests? skipped and )?[0-9]+ failures? \(0 unexpected\)")


def passed_bundles(lines, repo):
    """bundles whose own pass line is in the log.

    Core and AI: the bundle's LAST run ended in a pass line with at least MIN_TESTS tests.

    Snapshot also needs its xctest suite line. A suite that ended 'passed' counts.
    A suite that ended 'failed' counts only as a RECOVERED flake (xcodebuild
    -retry-tests-on-failure: iteration 1 failed, a later one passed; xctest still
    prints the suite 'failed' and "with 1 failure (0 unexpected)"): the Executed
    line (0 unexpected) is present, at least one failed iteration was logged, and
    no test has a FINAL failure (final_failures: its last iteration failed).
    Same rule as t3-m4 ios-bundle-check.sh. Anything else stays missing.
    """
    got = {b for b, blk in last_runs(lines, repo).items() if blk["passed"] >= MIN_TESTS[b]}
    if any(SNAP_PASS_LINE.search(l) for l in lines):
        got.add(SNAPSHOT)
    if SNAPSHOT in got and not any(SNAP_PASS.search(l) for l in lines):
        recovered = (any(SNAP_END_FAILED.search(l) for l in lines)
                     and any(X_FAIL.search(l) for l in lines)
                     and not [t for t in final_failures(lines) if t.startswith("-[")])
        if not recovered:
            got.discard(SNAPSHOT)
    return got


def passed(argv):
    """passed --log LOG [--log LOG ...] [--repo ROOT]: exit 0 only if all three bundles have their own pass line"""
    logs = [argv[i + 1] for i in range(0, len(argv) - 1, 2) if argv[i] == "--log"]
    repos = [argv[i + 1] for i in range(0, len(argv) - 1, 2) if argv[i] == "--repo"]
    got = passed_bundles(read(logs), repos[-1] if repos else os.getcwd()) if logs else set()
    missing = [b for b in DEFAULT_BUNDLES if b not in got]
    if missing:
        print("MISSING " + " ".join(missing))
        return 1
    print("ALL PASSED " + " ".join(DEFAULT_BUNDLES))
    return 0


def read(paths):
    out = []
    for p in paths:
        with open(p, errors="replace") as f:
            out.extend(l.rstrip("\n") for l in f)
    return out


def final_failures(lines):
    """Tests whose last event is a failure (or a listed failing test that never passed)."""
    status = {}
    ever_passed = set()
    listed = []
    in_list = False
    for l in lines:
        for rx, ok in ((ST_PASS, True), (X_PASS, True), (ST_FAIL, False), (X_FAIL, False)):
            for m in rx.finditer(l):
                status[m.group(1)] = ok
                if ok:
                    ever_passed.add(m.group(1))
        if l.startswith("Failing tests:"):
            in_list = True
            continue
        if in_list:
            m = FAILING_ENTRY.match(l)
            if m:
                listed.append(m.group(1))
            elif l.strip():
                in_list = False
    bad = sorted(t for t, ok in status.items() if not ok)
    bad += sorted(t for t in set(listed) if t not in ever_passed and t not in bad)
    return bad


def declared_names(repo, rel):
    names = set()
    root = os.path.join(repo, rel)
    for dp, _, fs in os.walk(root):
        for fn in fs:
            if fn.endswith(".swift"):
                with open(os.path.join(dp, fn), errors="replace") as f:
                    txt = f.read()
                names.update(re.findall(r"\b(?:struct|class|enum|actor)\s+(\w+)", txt))
                names.update(re.findall(r"\bfunc\s+(\w+)\s*\(", txt))
    return names


def swift_testing_blocks(lines):
    blocks = []
    for l in lines:
        if RUN_START.search(l):
            blocks.append({"names": set(), "end": None, "passed": 0})
        elif blocks:
            for m in NAMES.finditer(l):
                blocks[-1]["names"].add(m.group(1) or m.group(2))
            m = RUN_END.search(l)
            if m and blocks[-1]["end"] is None:
                blocks[-1]["end"] = m.group(1)
                p = ST_PASS_LINE.search(l)
                blocks[-1]["passed"] = int(p.group(1)) if p else 0
    return blocks


def last_runs(lines, repo):
    """{bundle: its last Swift Testing run}; a run whose names fit no single bundle is nobody's."""
    decl = {b: declared_names(repo, d) for b, d in SWIFT_TESTING_DIRS.items()}
    last = {}
    for blk in swift_testing_blocks(lines):
        votes = {b: len(blk["names"] & n) for b, n in decl.items()}
        best = max(votes.values(), default=0)
        winners = [b for b, v in votes.items() if v == best and v > 0]
        if len(winners) == 1:
            last[winners[0]] = blk
    return last


def completed_bundles(lines, bundles, repo):
    done = set()
    # same rule as passed_bundles: a recovered flake (suite "failed", 0 unexpected, no
    # final failure) is complete, so a hang elsewhere does not re-run Snapshot
    if SNAPSHOT in bundles and SNAPSHOT in passed_bundles(lines, repo):
        done.add(SNAPSHOT)
    for b, blk in last_runs(lines, repo).items():
        if b in bundles and blk["end"] == "passed":
            done.add(b)
    return done


def retry_reasons(lines, missing, repo):
    """{bundle: reason} for each incomplete bundle. 'runner never connected' only for a
    bundle that printed nothing at all while the log has a hang line for it (one hang
    line per inactive bundle); a bundle that ran but lacks its own pass line is 'no
    pass line'; a bundle the log cannot attribute is 'not complete'."""
    hangs = sum(1 for l in lines if HUNG in l)
    decl = {b: declared_names(repo, d) for b, d in SWIFT_TESTING_DIRS.items()}
    active = set()
    unattributed = False
    if any(SNAP_STARTED.search(l) for l in lines):
        active.add(SNAPSHOT)
    for blk in swift_testing_blocks(lines):
        votes = {b: len(blk["names"] & n) for b, n in decl.items()}
        best = max(votes.values(), default=0)
        winners = [b for b, v in votes.items() if v == best and v > 0]
        if len(winners) == 1:
            active.add(winners[0])
        else:
            unattributed = True
    inactive = [b for b in missing if b not in active]
    out = {}
    for b in missing:
        if b in active:
            out[b] = "no pass line"
        elif hangs >= len(inactive) and not (unattributed and b in SWIFT_TESTING_DIRS):
            out[b] = "runner never connected"
        else:
            out[b] = "not complete"
    return out


def is_hang_report(f):
    """True only for the runner's own hang entry: failureText is exactly HANG_TEXT and
    testName/testIdentifierString fully match 'xctest (N) encountered an error'."""
    return (isinstance(f, dict) and f.get("failureText") == HANG_TEXT
            and HANG_NAME.fullmatch(f.get("testName") or "") is not None
            and HANG_NAME.fullmatch(f.get("testIdentifierString") or "") is not None)


def xcresult_failed(path):
    """failedTests from the result bundle: int, or None when absent or unreadable.

    The runner hang itself is recorded as a failed test (testFailures entry "xctest (N)
    encountered an error", failureText "The test runner hung before establishing
    connection.", run 48514517569). That is the infra failure classify is judging, not a
    test failing, so those entries are not counted (exact failureText and test name, see
    is_hang_report); any other failure, including one that only contains the sentence, still is."""
    if not path or not os.path.isdir(path):
        return None
    try:
        r = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", path, "--compact"],
                           capture_output=True, text=True, timeout=120)
        d = json.loads(r.stdout)
        hang_reports = sum(1 for f in d.get("testFailures") or [] if is_hang_report(f))
        return max(int(d.get("failedTests")) - hang_reports, 0)
    except Exception:
        return None


def classify(argv):
    logs, xc, repo, bundles = [], None, os.getcwd(), list(DEFAULT_BUNDLES)
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--log":
            logs.append(argv[i + 1])
        elif a == "--xcresult":
            xc = argv[i + 1]
        elif a == "--repo":
            repo = argv[i + 1]
        elif a == "--bundles":
            bundles = argv[i + 1].split()
        else:
            print("NO usage: bad argument " + a)
            return 0
        i += 2
    lines = read(logs)
    done = completed_bundles(lines, bundles, repo) & passed_bundles(lines, repo)
    missing = [b for b in bundles if b not in done]
    if not missing:
        print("DONE")
        return 0
    if not any(HUNG in l for l in lines):
        print("NO no 'hung before establishing connection' line (bundles not complete: %s)" % " ".join(missing))
        return 0
    if any("::error::ios-test silent" in l for l in lines):
        print("NO the silence watchdog fired")
        return 0
    # A build error: "** BUILD FAILED **" or a compiler diagnostic. XCTest prints
    # assertion failures as "file:line: error: -[Class test] : ...", which is a
    # test failure (judged by final_failures, recovered if a later iteration
    # passed), not a build error: the tools-07 live proof (run 48078377347) was
    # refused by a recovered XCTUnwrap line.
    if any("BUILD FAILED" in l or (": error:" in l and ": error: -[" not in l) for l in lines):
        print("NO build error in the log")
        return 0
    # backstop (T3-M4 review): a Swift Testing run that itself ended "failed" is a real
    # failure even if no per-test line matched (parameterised names, new output formats)
    if any(b["end"] == "failed" for b in swift_testing_blocks(lines)):
        print("NO a Swift Testing run ended 'failed'")
        return 0
    bad = final_failures(lines)
    if bad:
        print("NO test failures: " + ", ".join(bad[:5]))
        return 0
    n = xcresult_failed(xc)
    if n:
        print("NO result bundle reports %d failed tests" % n)
        return 0
    print("RETRY " + " ".join(missing))
    why = retry_reasons(lines, missing, repo)
    print("WHY " + ", ".join("%s (%s)" % (b, why[b]) for b in missing))
    return 0


def sim_udid(argv):
    name, os_ver = argv[0], argv[1]
    data = json.load(sys.stdin)
    want = "iOS-" + os_ver.replace(".", "-")
    for runtime, devs in data.get("devices", {}).items():
        if not runtime.endswith(want):
            continue
        for d in devs:
            if d.get("name") == name and d.get("isAvailable", True):
                print(d["udid"])
                return 0
    return 1


def main():
    cmds = {"classify": classify, "sim-udid": sim_udid, "passed": passed}
    if len(sys.argv) < 2 or sys.argv[1] not in cmds:
        print(__doc__)
        return 2
    return cmds[sys.argv[1]](sys.argv[2:])


if __name__ == "__main__":
    sys.exit(main())
