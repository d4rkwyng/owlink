#!/bin/bash
# Scripts/ci/ios-test-run.sh: one xcodebuild test-without-building run of the
# named bundles under the silence watchdog (astra-637). Used by
# ios-connect-retry.sh for the first run (all bundles) and the retry (only the
# bundles that never connected).
#
#   Scripts/ci/ios-test-run.sh RESULT_BUNDLE_PATH BUNDLE [BUNDLE ...]
#
# The output goes to stdout (the caller tees it). Exit status: the watchdog's,
# which is xcodebuild's (65 for a failed run) or 1 for a silence kill.
set -u
result="$1"; shift
only=()
for b in "$@"; do only+=("-only-testing:$b"); done
rm -rf "$result"
here="$(cd "$(dirname "$0")" && pwd)"
# At most this many test cases at once, as in Scripts/test.sh (the reason is there).
# xcodebuild hands TEST_RUNNER_ variables to the test process without the prefix.
export TEST_RUNNER_SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=6
set -o pipefail
"$here/silence-watchdog.sh" \
    --first-test-limit 1200 \
    --evidence-dir build/ios-watchdog \
    --evidence-cmd Scripts/ci/ios-sim-evidence.sh \
    600 -- \
    xcodebuild test-without-building \
    -project ios/Owlink.xcodeproj -scheme Owlink \
    -destination 'platform=iOS Simulator,name=iPhone 17,OS=27.2' \
    -derivedDataPath build/dd \
    -resultBundlePath "$result" \
    "${only[@]}" \
    -retry-tests-on-failure -test-iterations 3 \
    -test-timeouts-enabled YES \
    -default-test-execution-time-allowance 420 \
    -maximum-test-execution-time-allowance 420 \
    CODE_SIGNING_ALLOWED=NO 2>&1
