#!/bin/bash
# Scripts/ci/ios-connect-retry-selftest.sh: tests ios-connect-retry.sh with a
# FAKE runner standing in for xcodebuild. The runner prints canned excerpts of
# real ios-test logs (testdata/ios-connect-retry/, from CI run 48068125904 and
# the green run 48063324584) and exits 65 when a bundle fails. Exit 0 when
# every case behaved. IOS_DRIVER overrides the script under test (the RED run
# points it at a no-retry copy of the old step).
set -u
here="$(cd "$(dirname "$0")" && pwd)"
driver="${IOS_DRIVER:-$here/ios-connect-retry.sh}"
data="$here/testdata/ios-connect-retry"
repo="$(cd "$here/../.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/ios-retry-selftest.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
bad=0
check() { # name, ok-condition result
    if [ "$2" = ok ]; then echo "PASS: $1"; else echo "FAIL: $1 ($2)"; bad=$((bad + 1)); fi
}

# The fake xcodebuild runner. Called like the real one: RUNNER RESULT BUNDLE...
# FAKE_PLAN has one line per call: "Bundle=pass|hang|fail ..." (a bundle not
# named passes). Every call is appended to $FAKE_CALLS.
cat > "$tmp/runner.sh" <<'RUNNER'
#!/bin/bash
result="$1"; shift
n=$(($(wc -l < "$FAKE_CALLS") + 1))
echo "$*" >> "$FAKE_CALLS"
plan="$(sed -n "${n}p" "$FAKE_PLAN")"
mkdir -p "$result"
hang=0; fail=0; nhang=0
for b in "$@"; do
    o=pass
    for kv in $plan; do [ "${kv%%=*}" = "$b" ] && o="${kv#*=}"; done
    case "$b" in
        OwlinkCoreTests) f=core-pass.txt ;;
        OwlinkAITests) f=ai-pass.txt ;;
        OwlinkSnapshotTests) f=snapshot-pass.txt ;;
    esac
    case "$o" in
        pass) cat "$FAKE_DATA/$f" ;;
        hang) hang=1; nhang=$((nhang + 1)) ;;
        # short: the bundle's own suites and tests print and the run "passes", but
        # without the bundle's own pass line (2-digit count): name attribution would
        # call it done; the fail-closed check must not (HK-47 2026-12-08)
        # flaky: a real XCTest failure on iteration 1 that passed on iteration 2
        # (run 48078377347), then the bundle's normal pass output
        flaky) cat "$FAKE_DATA/snapshot-recovered.txt" "$FAKE_DATA/$f" ;;
        # recovered: the real Snapshot excerpt of run 48085420464: flake iteration 1 failed,
        # iteration 2 passed, suite 'failed', "Executed 661 tests, with 1 failure (0 unexpected)"
        recovered) cat "$FAKE_DATA/snapshot-recovered-real.txt" ;;
        # recovered-last-failed: the same excerpt but the last iteration failed (a real failure)
        # recovered-unexpected: the same excerpt but xctest says "(1 unexpected)"
        # recovered-noexec: the same excerpt without its Executed line (truncated log)
        recovered-last-failed) sed -E "s/(testPageScriptRunsOnlyWhenJavaScriptIsAllowed\]' )passed/\1failed/" "$FAKE_DATA/snapshot-recovered-real.txt" ;;
        recovered-unexpected) sed -E 's/with 1 failure \(0 unexpected\)/with 1 failure (1 unexpected)/' "$FAKE_DATA/snapshot-recovered-real.txt" ;;
        recovered-noexec) grep -v 'Executed 661 tests' "$FAKE_DATA/snapshot-recovered-real.txt" ;;
        # compile: a compiler diagnostic in the log (a real build error)
        compile) echo "/Users/runner/work/owlink/owlink/ios/Owlink/Foo.swift:12:5: error: cannot find 'x' in scope"; cat "$FAKE_DATA/$f" ;;
        short) sed -E 's/Test run with [0-9]+ tests/Test run with 15 tests/' "$FAKE_DATA/$f" ;;
        # grown: the bundle's real pass output with a 4-digit count (CI run 51407202378: AI reached
        # 1006 tests, and a pass line told apart by its number of digits was no longer AI's)
        grown) sed -E 's/Test run with [0-9]+ tests/Test run with 1006 tests/' "$FAKE_DATA/$f" ;;
        # skipped: the bundle's pass output with one skipped test (CI run 51824778562: xctest then says
        # "with 1 test skipped and 0 failures"); mostly-skipped: nearly nothing ran
        skipped) sed -E 's/tests, with 0 failures/tests, with 1 test skipped and 0 failures/' "$FAKE_DATA/$f" ;;
        mostly-skipped) sed -E 's/tests, with 0 failures/tests, with 640 tests skipped and 0 failures/' "$FAKE_DATA/$f" ;;
        fail) cat "$FAKE_DATA/fail-excerpt.txt"; fail=1 ;;
    esac
done
# one hang report per hung bundle, as xcodebuild prints
i=0; while [ "$i" -lt "$nhang" ]; do cat "$FAKE_DATA/hang-tail.txt"; i=$((i + 1)); done
[ "$hang$fail" = 00 ] && exit 0
echo "** TEST EXECUTE FAILED **"
exit 65
RUNNER
chmod +x "$tmp/runner.sh"

run_case() { # plan lines (printf format) -> sets rc, out, calls
    local d="$tmp/c$RANDOM"
    mkdir -p "$d"
    : > "$d/calls"
    printf '%b' "$1" > "$d/plan"
    out="$(FAKE_PLAN="$d/plan" FAKE_CALLS="$d/calls" FAKE_DATA="$data" \
        IOS_RUNNER="$tmp/runner.sh" IOS_SIM_REBOOT="echo SIM-REBOOT" IOS_REPO="$repo" IOS_BUILD_DIR="$d/build" \
        GITHUB_STEP_SUMMARY="$d/summary" "$driver" 2>&1)"
    rc=$?
    ncalls=$(wc -l < "$d/calls" | tr -d ' ')
    call1="$(sed -n 1p "$d/calls")"
    call2="$(sed -n 2p "$d/calls")"
    summary="$(cat "$d/summary" 2>/dev/null)"
}
has() { case "$out" in *"$1"*) return 0 ;; *) return 1 ;; esac; }
all="OwlinkCoreTests OwlinkAITests OwlinkSnapshotTests"
warn="::warning::ios-test INFRA RETRY (tools-07): OwlinkCoreTests (runner never connected); simulator rebooted; retrying once"

# 1: never connects, every time -> retried exactly once, then fails clearly
run_case 'OwlinkCoreTests=hang\nOwlinkCoreTests=hang\n'
{ [ "$rc" = 1 ] && [ "$ncalls" = 2 ] && [ "$call1" = "$all" ] && [ "$call2" = OwlinkCoreTests ] \
    && has "$warn" && has "SIM-REBOOT" && has "::error::ios-test: OwlinkCoreTests runner never connected twice"; } && r=ok || r="rc=$rc calls=$ncalls [$call1] [$call2]"
check "1 never connects twice -> one retry, then ::error:: 'runner never connected twice'" "$r"

# 2: never connects first, passes on retry -> pass, warning printed, only the missing bundle rerun
run_case 'OwlinkCoreTests=hang\n\n'
{ [ "$rc" = 0 ] && [ "$ncalls" = 2 ] && [ "$call2" = OwlinkCoreTests ] && has "$warn" \
    && [ "$summary" = "${warn#::warning::}" ]; } && r=ok || r="rc=$rc calls=$ncalls [$call2] summary=[$summary]"
check "2 hang then pass -> exit 0, INFRA RETRY warning (log and summary), only the missing bundle rerun" "$r"

# 2b: two bundles never connect -> both rerun, named in the warning
run_case 'OwlinkCoreTests=hang OwlinkAITests=hang\n\n'
{ [ "$rc" = 0 ] && [ "$call2" = "OwlinkCoreTests OwlinkAITests" ] \
    && has "::warning::ios-test INFRA RETRY (tools-07): OwlinkCoreTests (runner never connected), OwlinkAITests (runner never connected); simulator rebooted"; } && r=ok || r="rc=$rc [$call2]"
check "2b two bundles never connect -> both (and only they) rerun" "$r"

# 3: a real test failure, no connection line -> not retried, fails with the old status
run_case 'OwlinkAITests=fail\n'
{ [ "$rc" = 65 ] && [ "$ncalls" = 1 ] && ! has "INFRA RETRY" && ! has "SIM-REBOOT"; } && r=ok || r="rc=$rc calls=$ncalls"
check "3 real failure (exit 65, no connection line) -> NOT retried, status 65" "$r"

# 4: connection hang AND a real failure in the same log -> not retried
run_case 'OwlinkCoreTests=hang OwlinkAITests=fail\n'
{ [ "$rc" = 65 ] && [ "$ncalls" = 1 ] && ! has "INFRA RETRY" && has "not retried (NO test failures"; } && r=ok || r="rc=$rc calls=$ncalls"
check "4 hang plus a real failure -> NOT retried" "$r"

# 5: everything passes first time -> no retry
run_case '\n'
{ [ "$rc" = 0 ] && [ "$ncalls" = 1 ] && ! has "INFRA RETRY" && [ -z "$summary" ]; } && r=ok || r="rc=$rc calls=$ncalls"
check "5 all bundles pass first time -> no retry, no warning" "$r"

# 6: retry fails for a real reason -> fails, says so
run_case 'OwlinkCoreTests=hang\nOwlinkCoreTests=fail\n'
{ [ "$rc" = 1 ] && [ "$ncalls" = 2 ] && has "::error::ios-test: OwlinkCoreTests failed on the retry" && ! has "never connected twice"; } && r=ok || r="rc=$rc calls=$ncalls"
check "6 hang, then a real failure on the retry -> fails (not 'never connected twice')" "$r"

# 8 (HK-47 2026-12-08, fail closed): exit status 0 but Core has no own pass line
# (its names print, so attribution would call it done) -> non-zero, no retry
run_case 'OwlinkCoreTests=short\n'
{ [ "$rc" != 0 ] && [ "$ncalls" = 1 ] && has "failing closed" && has "MISSING OwlinkCoreTests"; } && r=ok || r="rc=$rc calls=$ncalls"
check "8 exit 0 but no Core pass line (attribution says done) -> non-zero, fails closed" "$r"

# 8b: hang on AI, Core 'short' in the same first run -> Core is NOT counted done:
# both are retried; if the retry passes properly the job passes
run_case 'OwlinkCoreTests=short OwlinkAITests=hang\n\n'
{ [ "$rc" = 0 ] && [ "$call2" = "OwlinkCoreTests OwlinkAITests" ]; } && r=ok || r="rc=$rc [$call2]"
check "8b Core without its pass line is retried with the hung bundle, not counted done" "$r"

# 8c: the retry exits 0 but still prints no Core pass line -> non-zero
run_case 'OwlinkCoreTests=hang\nOwlinkCoreTests=short\n'
{ [ "$rc" != 0 ] && [ "$ncalls" = 2 ] && has "failing closed"; } && r=ok || r="rc=$rc calls=$ncalls"
check "8c retry exits 0 without the Core pass line -> non-zero, fails closed" "$r"

# 9 (live proof run 48078377347): a hang plus an XCTest failure that RECOVERED on
# its retry iteration ("file:line: error: -[...]" then "passed") -> still retried
run_case 'OwlinkCoreTests=hang OwlinkSnapshotTests=flaky\n\n'
{ [ "$rc" = 0 ] && [ "$call2" = OwlinkCoreTests ] && has "$warn"; } && r=ok || r="rc=$rc [$call2] $(printf '%s' "$out" | grep 'not retried')"
check "9 hang plus a recovered XCTest failure line -> retried (not a build error)" "$r"

# 9b: a hang plus a compiler diagnostic -> NOT retried
run_case 'OwlinkCoreTests=hang OwlinkSnapshotTests=compile\n'
{ [ "$rc" != 0 ] && [ "$ncalls" = 1 ] && has "not retried (NO build error"; } && r=ok || r="rc=$rc calls=$ncalls"
check "9b hang plus a compiler error line -> NOT retried" "$r"

# 10 (HK-47 2026-12-08): NO hang; Snapshot recovers a flake (iteration 1 failed, 2 passed;
# xctest prints the suite 'failed' and "1 failure (0 unexpected)"); the run exits 0 and
# main is green -> must pass, no retry
run_case 'OwlinkSnapshotTests=recovered\n'
{ [ "$rc" = 0 ] && [ "$ncalls" = 1 ] && ! has "INFRA RETRY" && ! has "failing closed"; } && r=ok || r="rc=$rc calls=$ncalls verdict=[$(printf '%s' "$out" | grep -E 'MISSING|ALL PASSED')]"
check "10 no hang, Snapshot recovered a flake (real excerpt) -> exit 0, no retry" "$r"

# 10b-d: the same excerpt, but fail closed
for v in last-failed unexpected noexec; do
    run_case "OwlinkSnapshotTests=recovered-$v\\n"
    { [ "$rc" != 0 ] && [ "$ncalls" = 1 ] && has "failing closed" && has "MISSING OwlinkSnapshotTests"; } && r=ok || r="rc=$rc calls=$ncalls"
    check "10 $v (no hang) -> non-zero, fails closed" "$r"
done

# 11 (HK-47 2026-12-08): truthful reason per bundle. Core hangs (never connected), Snapshot
# ran but has no pass line ('short' 2-digit run for AI stands in: AI ran, no own line)
run_case 'OwlinkCoreTests=hang OwlinkAITests=short\n\n'
{ [ "$rc" = 0 ] && has "::warning::ios-test INFRA RETRY (tools-07): OwlinkCoreTests (runner never connected), OwlinkAITests (no pass line); simulator rebooted; retrying once"; } && r=ok || r="rc=$rc warn=[$(printf '%s' "$out" | grep 'INFRA RETRY')]"
check "11 per-bundle reasons: Core (runner never connected), AI (no pass line)" "$r"

# 12 (Copilot on c0fcbf2c): Core hangs AND Snapshot recovered a flake in the same call ->
# only Core is retried (a recovered Snapshot is complete, as in passed_bundles)
run_case 'OwlinkCoreTests=hang OwlinkSnapshotTests=recovered\n\n'
{ [ "$rc" = 0 ] && [ "$ncalls" = 2 ] && [ "$call2" = OwlinkCoreTests ] && has "$warn"; } && r=ok || r="rc=$rc calls=$ncalls [$call2] warn=[$(printf '%s' "$out" | grep 'INFRA RETRY')]"
check "12 hang plus a recovered Snapshot flake -> only Core retried" "$r"

# 14 (CI run 51407202378): everything passed and AI has 1006 tests -> pass, no retry
run_case 'OwlinkAITests=grown\n'
{ [ "$rc" = 0 ] && [ "$ncalls" = 1 ] && ! has "INFRA RETRY" && ! has "failing closed"; } && r=ok || r="rc=$rc calls=$ncalls verdict=[$(printf '%s' "$out" | grep -E 'MISSING|ALL PASSED')]"
check "14 all pass, AI has 1006 tests -> exit 0, no retry" "$r"

# 14b: AI's 4-digit line must not stand in for Core's missing one
run_case 'OwlinkCoreTests=short OwlinkAITests=grown\n'
{ [ "$rc" != 0 ] && [ "$ncalls" = 1 ] && has "failing closed" && has "MISSING OwlinkCoreTests"; } && r=ok || r="rc=$rc calls=$ncalls verdict=[$(printf '%s' "$out" | grep -E 'MISSING|ALL PASSED')]"
check "14b AI has 1006 tests, Core has no pass line of its own -> non-zero, fails closed" "$r"

# 14c: the same with Core's runner hung -> only Core is retried
run_case 'OwlinkCoreTests=hang OwlinkAITests=grown\n\n'
{ [ "$rc" = 0 ] && [ "$ncalls" = 2 ] && [ "$call2" = OwlinkCoreTests ] && has "$warn"; } && r=ok || r="rc=$rc calls=$ncalls [$call2]"
check "14c Core hangs, AI has 1006 tests -> only Core retried" "$r"

# 15 (CI run 51824778562): a test that skips itself doesn't take the bundle's pass line away
run_case 'OwlinkSnapshotTests=skipped\n'
{ [ "$rc" = 0 ] && [ "$ncalls" = 1 ] && ! has "INFRA RETRY" && ! has "failing closed"; } && r=ok || r="rc=$rc calls=$ncalls verdict=[$(printf '%s' "$out" | grep -E 'MISSING|ALL PASSED')]"
check "15 all pass, Snapshot skipped 1 test -> exit 0, no retry" "$r"

# 15b: a run that skipped 10 or more is no pass
run_case 'OwlinkSnapshotTests=mostly-skipped\n'
{ [ "$rc" != 0 ] && has "failing closed" && has "MISSING OwlinkSnapshotTests"; } && r=ok || r="rc=$rc calls=$ncalls verdict=[$(printf '%s' "$out" | grep -E 'MISSING|ALL PASSED')]"
check "15b Snapshot skipped 640 tests -> non-zero, fails closed" "$r"

# 7: the classifier alone, on the unedited real logs
cls() { python3 -I "$here/ios-connect-retry.py" classify --repo "$repo" "$@"; }
real="${IOS_REAL_FAIL_LOG:-}"
if [ -n "$real" ] && [ -f "$real" ]; then
    v="$(cls --log "$real" | sed -n 1p)"
    # Core never ran; AI crashed and restarted, so its only run line is a 30-test one,
    # not its own pass line: both are retried (fail closed, HK-47 2026-12-08)
    [ "$v" = "RETRY OwlinkCoreTests OwlinkAITests" ] && r=ok || r="got [$v]"
    check "7 classifier on the real failing log (run 48068125904) -> RETRY OwlinkCoreTests OwlinkAITests" "$r"
fi

# 13 (tools-07 follow-up, CI run 48514517569 / PR #171): the real runner hang. Snapshot (680/680)
# and AI passed; Core never connected. The result bundle counts the hang report itself as ONE
# failed test ("xctest (10345) encountered an error", failureText "The test runner hung before
# establishing connection."). That is the infra failure, not a test failing: still RETRY Core.
# A fake xcrun serves the real `xcresulttool get test-results summary` fields (trimmed).
mkdir -p "$tmp/bin" "$tmp/xc.xcresult"
cat > "$tmp/bin/xcrun" <<'XCRUN'
#!/bin/bash
[ "$1 $2 $3 $4 $5 $7" = "xcresulttool get test-results summary --path --compact" ] || exit 64
cat "$FAKE_SUMMARY"
XCRUN
chmod +x "$tmp/bin/xcrun"
xcls() { PATH="$tmp/bin:$PATH" FAKE_SUMMARY="$1" python3 -I "$here/ios-connect-retry.py" classify --repo "$repo" \
    --log "$data/real-hang-core.log" --xcresult "$tmp/xc.xcresult"; }
v="$(xcls "$data/real-hang-core.summary.json")"
[ "$(printf '%s\n' "$v" | sed -n 1p)" = "RETRY OwlinkCoreTests" ] && r=ok || r="got [$v]"
check "13 real hang: result bundle's only failed test is the hang report -> RETRY OwlinkCoreTests" "$r"

# 13b (guard): the same hang, but the result bundle ALSO holds a real failed test -> NO retry
python3 -I - "$data/real-hang-core.summary.json" "$tmp/real-failure.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["failedTests"] = 2
d["testFailures"].append({"failureText": "XCTAssertEqual failed: (\"1\") is not equal to (\"2\")",
    "targetName": "OwlinkSnapshotTests", "testIdentifier": 2,
    "testIdentifierString": "WritingModeTests/testWholeTextReplacementLeavesLargeMode()",
    "testName": "testWholeTextReplacementLeavesLargeMode()"})
json.dump(d, open(sys.argv[2], "w"))
PY
v="$(xcls "$tmp/real-failure.json")"
case "$v" in "NO result bundle reports"*) r=ok ;; *) r="got [$v]" ;; esac
check "13b same hang plus a real failed test in the result bundle -> NO retry" "$r"

# 13c (guard, tools-07b): a REAL failure whose text merely CONTAINS the hang sentence (quoted in an
# assertion message, or with extra text around it) must stay a real failure -> NO retry. Also the
# exact sentence under a normal test name, and a hang-style name with a different message.
for variant in quoted prefixed suffixed realname othertext; do
python3 -I - "$data/real-hang-core.summary.json" "$tmp/c-$variant.json" "$variant" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
f = d["testFailures"][0]
hang = f["failureText"]
v = sys.argv[3]
if v == "quoted":
    f["failureText"] = 'XCTAssertEqual failed: ("%s") is not equal to ("ok")' % hang
    f["testName"] = f["testIdentifierString"] = "ParserTests/testQuotesHangMessage()"
elif v == "prefixed":
    f["failureText"] = "Extra: " + hang
elif v == "suffixed":
    f["failureText"] = hang + " Retrying."
elif v == "realname":
    f["testName"] = f["testIdentifierString"] = "ParserTests/testQuotesHangMessage()"
elif v == "othertext":
    f["failureText"] = "XCTAssertTrue failed"
json.dump(d, open(sys.argv[2], "w"))
PY
v="$(xcls "$tmp/c-$variant.json")"
case "$v" in "NO result bundle reports"*) r=ok ;; *) r="got [$v]" ;; esac
check "13c $variant: not exactly the runner's hang report -> NO retry" "$r"
done

echo "$bad failure(s)"
[ "$bad" -eq 0 ]
