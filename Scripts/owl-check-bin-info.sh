#!/bin/bash
# Scripts/owl-check-bin-info.sh: sourced by owl-check.sh when BIN came from the caller (no build
# by this script). Prints which binary is about to be tested and warns if it is older than the
# HEAD commit, so a prebuilt BIN that predates the checkout is not tested silently.
# Warning only: never changes the exit code. Portable bash (macOS and GNU/Linux).
#
#   owl_check_bin_info [BIN [repo-dir]]   (BIN defaults to $BIN, repo-dir to ".")

_owl_mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1"; }
_owl_iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ; }

owl_check_bin_info() {
    local bin="${1:-${BIN:-}}" repo="${2:-.}" sum mt head_t msg
    sum=$(shasum -a 256 "$bin" 2>/dev/null | cut -d' ' -f1)
    mt=$(_owl_mtime "$bin" 2>/dev/null) || mt=""
    if [ -z "$sum" ] || [ -z "$mt" ]; then
        echo "owl-check: WARNING cannot read BIN=$bin; staleness unchecked" | tee /dev/stderr
        return 0
    fi
    echo "owl-check: BIN=$bin sha256=$sum mtime=$(_owl_iso "$mt")"
    head_t=$(git -C "$repo" log -1 --format=%ct HEAD 2>/dev/null) || head_t=""
    case "$head_t" in
        ''|*[!0-9]*) msg="owl-check: WARNING cannot read HEAD time; BIN staleness unchecked" ;;
        *) if [ "$mt" -lt "$head_t" ]; then
               msg="owl-check: WARNING BIN is older than HEAD commit ($(_owl_iso "$mt") < $(_owl_iso "$head_t")): it may be stale"
           fi ;;
    esac
    if [ -n "${msg:-}" ]; then
        echo "$msg" >&2
        echo "$msg"
    fi
    return 0
}
