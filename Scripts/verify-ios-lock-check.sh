#!/bin/bash
# Checks verify.sh's lock on the iOS build folder: a lock left without a pid is
# broken after 2 minutes, a new one is waited for, a dead holder's is broken.
# Runs the real loop, cut out of verify.sh, with a `sleep` that ends the wait.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
[ -n "$tmp" ] && [ -d "$tmp" ] || { echo "verify-ios-lock-check: no temp dir" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
loop="$(sed -n '/^    until mkdir "\$IOS_LOCK"/,/^    done$/p' Scripts/verify.sh)"
[ -n "$loop" ] || { echo "verify-ios-lock-check: verify.sh's lock loop wasn't found" >&2; exit 1; }
fails=0
# takes <what> <want: taken|waits>
takes() {
    local got
    got="$(IOS_LOCK="$tmp/lock" LOOP="$loop" bash -c '
        sleep() { echo waits; exit 0; }
        waited=0
        eval "$LOOP"
        echo taken' 2>/dev/null)"
    if [ "$got" = "$2" ]; then echo "ok   $1: $got"; else echo "FAIL $1: $got, not $2"; fails=1; fi
    rm -rf "$tmp/lock"
}
takes "no lock" taken
mkdir "$tmp/lock"
takes "a new lock with no pid yet" waits
mkdir "$tmp/lock"; touch -t "$(date -v-5M +%Y%m%d%H%M)" "$tmp/lock"
takes "a 5-minute-old lock with no pid" taken
mkdir "$tmp/lock"; echo $$ > "$tmp/lock/pid"; touch -t "$(date -v-5M +%Y%m%d%H%M)" "$tmp/lock"
takes "a 5-minute-old lock of a running check" waits
bash -c 'exit 0' & dead=$!; wait "$dead"
mkdir "$tmp/lock"; echo "$dead" > "$tmp/lock/pid"
takes "the lock of a check that ended" taken
# The iOS gate builds inside its own checkout, never in a folder two worktrees share.
if grep -q '^DD=\$REPO/' Scripts/ios-gate.sh; then echo "ok   ios-gate.sh builds in its checkout"
else echo "FAIL ios-gate.sh builds in a shared folder"; fails=1; fi
exit $fails
