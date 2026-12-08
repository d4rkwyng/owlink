#!/bin/bash
# Scripts/ci/ios-sim-evidence.sh: evidence hook for silence-watchdog.sh
# (--evidence-cmd). Saves the booted simulator's last 15 minutes of log to
# $WATCHDOG_EVIDENCE_DIR/sim-log.txt, bounded to 120 s by perl alarm.
set -u
dir="${WATCHDOG_EVIDENCE_DIR:?}"
mkdir -p "$dir"
perl -e 'alarm 120; exec @ARGV or exit 127' xcrun simctl spawn booted log show --last 15m > "$dir/sim-log.txt" 2>&1
echo "ios-sim-evidence: log show exit $? ($(wc -c < "$dir/sim-log.txt") bytes)"
