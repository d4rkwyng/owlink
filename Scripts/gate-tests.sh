#!/bin/bash
# Scripts/gate-tests.sh: runs the shell tests of the release and test GATES
# (each builds temporary inputs and shows its gate failing on bad input and
# passing on good), and the repo's other script tests. Run by CI (tests.yml)
# and by GateScriptsTests in the Swift suite, so
# Scripts/test.sh (and so verify.sh and CI) covers them.
#
#   Scripts/gate-tests.sh
#
# Exit status: 0 when every test passed.
set -u
here="${GATE_TESTS_DIR:-$(cd "$(dirname "$0")" && pwd)}"   # GATE_TESTS_DIR: only for gate-tests-check.sh
bad=0
# The gate tests by name, plus every script test that matches a script-test
# pattern (prepush-hook-check.sh, verify-stamp-check.sh and verify-*-check.sh
# arrive or exist on their own branches): a new one is picked up on landing.
# Not the *-check.sh scripts that launch or measure the app (launch-check.sh,
# perf-check.sh, ...): those are not script tests.
# REQUIRED tests are listed explicitly: a missing or renamed one fails (bash cannot open it) instead of
# silently dropping out of CI. The glob below only ADDS new ones.
# REQUIRED tests are listed explicitly: a missing or renamed one fails (bash cannot open it) instead of
# silently dropping out of CI. The glob below only ADDS new ones.
tests=" ios-gate-check perf-gate-check launch-gate-check release-zip-check verify-ios-trigger-check prepush-hook-check verify-stamp-check mktemp-guard-check preview-copy-check perf-compare-check verify-git-env-check verify-owl-bin-info-check gate-tests-check "
for f in "$here"/*-hook-check.sh "$here"/verify-*-check.sh; do
    [ -f "$f" ] || continue
    n="$(basename "$f" .sh)"
    case "$tests" in *" $n "*) ;; *) tests="$tests$n " ;; esac
done
for t in $tests; do
    echo "=== $t"
    if bash "$here/$t.sh"; then echo "=== $t: PASS"; else echo "=== $t: FAIL"; bad=$((bad + 1)); fi
done
[ "$bad" = 0 ] && echo "gate-tests: all passed" || echo "gate-tests: $bad FAILED" >&2
exit "$bad"
