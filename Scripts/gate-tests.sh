#!/bin/bash
# Scripts/gate-tests.sh: runs the shell tests of the release and test GATES
# (each builds temporary inputs and shows its gate failing on bad input and
# passing on good). Run by GateScriptsTests in the Swift suite, so
# Scripts/test.sh (and so verify.sh and CI) covers them.
#
#   Scripts/gate-tests.sh
#
# Exit status: 0 when every test passed.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
bad=0
for t in verify-ios-trigger-check ios-gate-check perf-gate-check launch-gate-check release-zip-check; do
    echo "=== $t"
    if bash "$here/$t.sh"; then echo "=== $t: PASS"; else echo "=== $t: FAIL"; bad=$((bad + 1)); fi
done
[ "$bad" = 0 ] && echo "gate-tests: all passed" || echo "gate-tests: $bad FAILED" >&2
exit "$bad"
