#!/bin/bash
# Scripts/ci-collect-crash-reports.sh <dest> [--wait SECS] [--since <marker file>]
#
# Copies crash reports (*.ips, *.crash) newer than a marker file into <dest>.
# ReportCrash writes a report some seconds AFTER the crashed process is gone
# (run 49632348813: a one-shot find right after the test died copied nothing),
# so this polls up to SECS (default 60) every POLL_SECS (default 2) and stops
# early once at least one report exists and no new one has appeared for
# SETTLE_SECS (default 5).
#
# Always exits 0: a missing report must never fail the job or change its result.
#
# --since  marker file (the job-start marker); falls back to Package.swift when
#          missing. With neither, nothing is filtered by age (a warning says so).
# --known  file of report basenames (one per line) that existed at job start. Only a
#          report NOT in it starts the settle window (a pre-existing report whose mtime
#          ReportCrash bumped must not end the wait before the real one is written).
#          Every report newer than the marker is still copied. Without it: unchanged.
# --list-names <file>
#          instead of collecting: write the basenames of every report in the scanned
#          dirs (and Retired/) to <file>, then exit 0. The job-start step uses this.
# Env      CRASH_DIRS  colon-separated directories to scan (default: the user and
#                      system DiagnosticReports); each one's Retired/ is scanned too.
#          POLL_SECS, SETTLE_SECS  (tests shorten these)
#
# Bash 3.2 compatible (macOS runner /bin/bash): no mapfile, no associative arrays.

dest=""
wait_secs=60
since=""
known=""
names_out=""
while [ $# -gt 0 ]; do
    case "$1" in
        --wait) wait_secs="${2:-}"; shift 2 || break ;;
        --since) since="${2:-}"; shift 2 || break ;;
        --known) known="${2:-}"; shift 2 || break ;;
        --list-names) names_out="${2:-}"; shift 2 || break ;;
        -*) echo "ci-collect-crash-reports: unknown option $1 (ignored)" >&2; shift ;;
        *) if [ -z "$dest" ]; then dest="$1"; fi; shift ;;
    esac
done
case "$wait_secs" in ''|*[!0-9]*) echo "ci-collect-crash-reports: bad --wait, using 60" >&2; wait_secs=60 ;; esac
poll="${POLL_SECS:-2}"; settle="${SETTLE_SECS:-5}"
case "$poll" in ''|*[!0-9]*|0) poll=2 ;; esac
case "$settle" in ''|*[!0-9]*) settle=5 ;; esac
dirs="${CRASH_DIRS:-$HOME/Library/Logs/DiagnosticReports:/Library/Logs/DiagnosticReports}"
if [ -n "$names_out" ]; then
    : > "$names_out" 2>/dev/null || { echo "ci-collect-crash-reports: cannot write $names_out"; exit 0; }
    oldifs="$IFS"; IFS=:
    for d in $dirs; do
        IFS="$oldifs"
        for sub in "$d" "$d/Retired"; do
            [ -d "$sub" ] || continue
            find "$sub" -maxdepth 1 -type f \( -name '*.ips' -o -name '*.crash' \) -exec basename {} \; 2>/dev/null >> "$names_out"
        done
        IFS=:
    done
    IFS="$oldifs"
    echo "ci-collect-crash-reports: $(wc -l < "$names_out" | tr -d ' ') existing report name(s) recorded in $names_out"
    exit 0
fi
if [ -z "$dest" ]; then echo "ci-collect-crash-reports: usage: <dest> [--wait SECS] [--since FILE]" >&2; exit 0; fi
mkdir -p "$dest" 2>/dev/null || { echo "ci-collect-crash-reports: cannot create $dest"; exit 0; }

marker=""
if [ -n "$since" ] && [ -e "$since" ]; then marker="$since"
elif [ -e Package.swift ]; then
    marker="Package.swift"
    echo "ci-collect-crash-reports: marker '${since:-none}' missing, using Package.swift"
else
    echo "ci-collect-crash-reports: no marker and no Package.swift: age is not filtered"
fi

dirs="${CRASH_DIRS:-$HOME/Library/Logs/DiagnosticReports:/Library/Logs/DiagnosticReports}"
# The match list lives in dest (no mktemp: this script must never fail the job).
list="$dest/.ccr-list.$$"
trap 'rm -f "$list"' EXIT

scan() { # fills $list with NUL-separated paths of matching files; prints the count
    : > "$list"
    local oldifs="$IFS" d sub
    IFS=:
    for d in $dirs; do
        IFS="$oldifs"
        for sub in "$d" "$d/Retired"; do
            [ -d "$sub" ] || continue
            if [ -n "$marker" ]; then
                find "$sub" -maxdepth 1 -type f -newer "$marker" \( -name '*.ips' -o -name '*.crash' \) -print0 2>/dev/null >> "$list"
            else
                find "$sub" -maxdepth 1 -type f \( -name '*.ips' -o -name '*.crash' \) -print0 2>/dev/null >> "$list"
            fi
        done
        IFS=:
    done
    IFS="$oldifs"
    if [ -z "$known" ]; then
        tr -cd '\0' < "$list" | wc -c | tr -d ' '
    else # only reports whose name was not there at job start count as "found"
        local f fresh=0
        while IFS= read -r -d '' f; do
            grep -qxF -- "$(basename "$f")" "$known" 2>/dev/null || fresh=$((fresh + 1))
        done < "$list"
        echo "$fresh"
    fi
}

start=$SECONDS
count=$(scan)
sig=$(tr '\0' '\n' < "$list" | sort | cksum)
last_change=$SECONDS
while :; do
    now=$SECONDS
    if [ "$count" -gt 0 ] && [ $((now - last_change)) -ge "$settle" ]; then break; fi
    if [ $((now - start)) -ge "$wait_secs" ]; then break; fi
    left=$((wait_secs - (SECONDS - start)))
    if [ "$left" -lt "$poll" ]; then sleep "$left"; else sleep "$poll"; fi
    new=$(scan)
    nsig=$(tr '\0' '\n' < "$list" | sort | cksum)
    if [ "$nsig" != "$sig" ]; then sig="$nsig"; last_change=$SECONDS; fi
    count="$new"
done

if [ ! -s "$list" ]; then
    echo "ci-collect-crash-reports: no crash report appeared in $((SECONDS - start)) s (dirs: $dirs)"
    exit 0
fi

copied=0
while IFS= read -r -d '' f; do
    base="$(basename "$f")"
    target="$dest/$base"
    n=1
    while [ -e "$target" ]; do target="$dest/$n-$base"; n=$((n + 1)); done
    if cp -p "$f" "$target" 2>/dev/null; then
        echo "ci-collect-crash-reports: copied $f"
        copied=$((copied + 1))
    else
        echo "ci-collect-crash-reports: could not copy $f"
    fi
done < "$list"
echo "ci-collect-crash-reports: $copied crash report(s) copied to $dest after $((SECONDS - start)) s"
exit 0
