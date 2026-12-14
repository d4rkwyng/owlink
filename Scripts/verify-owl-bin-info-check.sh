#!/bin/bash
# Scripts/verify-owl-bin-info-check.sh: owl-check.sh with a caller-supplied BIN prints its sha256/mtime
# line and warns (stdout and stderr, exit 0) when BIN is older than the HEAD commit; a fresh BIN does not.
# Runs OWL_CHECK_BIN_INFO_ONLY=1 so nothing is staged or launched.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
script="${OWL_CHECK_SCRIPT:-$here/owl-check.sh}"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/owl-bin-info.XXXXXX")" && [ -d "$tmp" ] || { echo "FAIL mktemp -d failed"; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fails=0
check() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3 (got $1, want $2)"; fails=$((fails+1)); fi; }
has() { case "$1" in *"$2"*) echo yes ;; *) echo no ;; esac; }
printf 'fake binary\n' > "$tmp/stale"; touch -t 200001010000 "$tmp/stale"
printf 'fake binary\n' > "$tmp/fresh"; touch "$tmp/fresh"
run() { OWL_CHECK_BIN_INFO_ONLY=1 BIN="$1" "$script" 2>"$tmp/err"; echo "rc=$?"; }
out=$(run "$tmp/stale"); err=$(cat "$tmp/err")
check "$(has "$out" 'owl-check: BIN='"$tmp"'/stale sha256=')" yes "stale: BIN/sha256/mtime line on stdout"
check "$(has "$out" 'WARNING BIN is older than HEAD commit')" yes "stale: warning on stdout"
check "$(has "$err" 'WARNING BIN is older than HEAD commit')" yes "stale: warning on stderr"
check "$(has "$out" 'rc=0')" yes "stale: exit code stays 0"
out=$(run "$tmp/fresh"); err=$(cat "$tmp/err")
check "$(has "$out" 'owl-check: BIN='"$tmp"'/fresh sha256=')" yes "fresh: BIN line on stdout"
check "$(has "$out$err" 'WARNING')" no "fresh: no warning"
check "$(has "$out" 'rc=0')" yes "fresh: exit code 0"
# Not a repo: the function itself, with a repo dir that is not one.
. "$here/owl-check-bin-info.sh" 2>/dev/null
if declare -F owl_check_bin_info >/dev/null; then
    out=$(owl_check_bin_info "$tmp/fresh" "$tmp" 2>/dev/null)
    check "$(has "$out" 'cannot read HEAD time; BIN staleness unchecked')" yes "not a repo: unchecked warning"
else echo "FAIL owl_check_bin_info not defined"; fails=$((fails+1)); fi
if [ "$fails" = 0 ]; then echo "verify-owl-bin-info-check: all ok, 0 FAIL"; else echo "verify-owl-bin-info-check: $fails FAIL"; exit 1; fi
