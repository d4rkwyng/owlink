#!/bin/bash
# Scripts/verify-test-width-check.sh: on GitHub's small Macs the suites must run with a limit
# on how many test cases run at once, and every test must still be asked for. Without the
# limit all ~5,400 start together, single tests wait over 60 s for a turn, and a different
# timing test gives up on each run (the 0.7.9 and 0.8.0 release builds, 2026-12-30).
# Runs copies of Scripts/test.sh and Scripts/ci/ios-test-run.sh with stub tools; nothing is built.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/.." && pwd)"
bad=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; bad=$((bad + 1)); }
is() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1: got '$2', want '$3'"; fi; }
d=$(mktemp -d) && [ -n "$d" ] && [ -d "$d" ] || { echo "FAIL mktemp -d failed; not continuing (astra-202 family)"; exit 1; }
trap 'rm -r "$d"' EXIT
mkdir -p "$d/bin" "$d/home/Library/Preferences" "$d/tmp" "$d/repo/Scripts/ci"
cp "${TEST_SH_UNDER_TEST:-$here/test.sh}" "$d/repo/Scripts/test.sh"
cp "${IOS_RUN_UNDER_TEST:-$here/ci/ios-test-run.sh}" "$d/repo/Scripts/ci/ios-test-run.sh"
cat > "$d/bin/swift" <<'S'
#!/bin/bash
echo "width=${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH:-none} args=$*"
exit "${STUB_RC:-0}"
S
cat > "$d/bin/xcodebuild" <<'S'
#!/bin/bash
echo "width=${TEST_RUNNER_SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH:-none} args=$*"
S
printf '#!/bin/bash\necho /Applications/Xcode.app/Contents/Developer\n' > "$d/bin/xcode-select"
printf '#!/bin/bash\nwhile [ "$1" != -- ]; do shift; done; shift; exec "$@"\n' > "$d/repo/Scripts/ci/silence-watchdog.sh"
chmod +x "$d"/bin/* "$d"/repo/Scripts/*.sh "$d"/repo/Scripts/ci/*.sh
mac() { env -u GITHUB_ACTIONS -u SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH PATH="$d/bin:$PATH" HOME="$d/home" TMPDIR="$d/tmp" "$@" 2>&1 | grep '^width='; }
ios() { (cd "$d/repo" && env -u TEST_RUNNER_SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH PATH="$d/bin:$PATH" bash Scripts/ci/ios-test-run.sh "$d/out.xcresult" A B 2>&1 | grep '^width='); }

# --- 1. The Mac suite ---------------------------------------------------------------------
got=$(mac GITHUB_ACTIONS=true "$d/repo/Scripts/test.sh")
w=${got%% *}; w=${w#width=}
case "$w" in ''|none|*[!0-9]*) no "on GitHub, test.sh limits the tests running at once: got '$got'" ;;
    *) if [ "$w" -ge 2 ] && [ "$w" -le 32 ]; then ok "on GitHub, test.sh runs at most $w test cases at once"; else no "a limit of $w is not between 2 and 32"; fi ;; esac
is "on GitHub, test.sh leaves no test out" "${got#* }" "args=test"
is "a limit set by hand is kept" "$(mac GITHUB_ACTIONS=true SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=3 "$d/repo/Scripts/test.sh")" "width=3 args=test"
is "on our own Macs, everything still runs at once" "$(mac "$d/repo/Scripts/test.sh" --jobs 4)" "width=none args=test --jobs 4"
env GITHUB_ACTIONS=true STUB_RC=1 PATH="$d/bin:$PATH" HOME="$d/home" TMPDIR="$d/tmp" "$d/repo/Scripts/test.sh" >/dev/null 2>&1
is "a failed test still fails test.sh" "$?" 1

# --- 2. The iPhone suite ------------------------------------------------------------------
got=$(ios)
is "ios-test-run.sh uses the same limit" "${got%% *}" "width=${w/none/(no limit set)}"
case "$got" in *"-only-testing:A -only-testing:B "*) ok "ios-test-run.sh still runs every bundle it is given" ;; *) no "a bundle is missing: '$got'" ;; esac

# --- 3. No workflow goes around them ------------------------------------------------------
if grep -nE '^[^#]*(swift test|xcodebuild test)' "$root"/.github/workflows/*.yml; then no "a workflow runs tests without the limit (use Scripts/test.sh or Scripts/ci/ios-test-run.sh)"; else ok "every workflow runs its tests through these scripts"; fi

[ "$bad" = 0 ] && echo "=== verify-test-width-check: PASS" || echo "=== verify-test-width-check: $bad FAILED"
exit "$bad"
