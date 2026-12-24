#!/bin/bash
# Scripts/mac-jobs-needed.sh BASE HEAD: which release checks the changes between
# BASE and HEAD need. GitHub runs at most 5 Mac jobs at once for the account, so
# two of tests.yml's Mac jobs run on a pull request only when it can affect them.
#
# Prints three key=value lines on stdout (tests.yml appends them to $GITHUB_OUTPUT)
# and the reason for each on stderr:
#   release_config=true|false   tests.yml's release-config job
#   appcast_notes=true|false    tests.yml's appcast-notes-selftest job
#   release_build=true|false    verify.sh's local release build (stage 4b). Also true
#                               for any change under Sources/: GitHub does not run
#                               release-config for ordinary app code, so the same
#                               release build runs on the Mac that verifies the push.
#
# Used by tests.yml (the `changes` job), by Scripts/verify.sh and by the merge gate,
# which refuses a skipped job this script says was needed.
#
# Fails safe: with a missing or unknown commit, no merge-base, HEAD already on BASE,
# a failed or empty diff, or a path git had to quote, everything is needed (exit 0).
# The lists are held to what the jobs really run by Scripts/verify-mac-jobs-check.sh.
set -u

# Both jobs: the workflow, this script, and the pinned packages (Sparkle, llama.cpp).
BOTH=(".github/workflows/tests.yml" "Scripts/mac-jobs-needed.sh" "Package.swift" "Package.resolved")

# release-config: an exact path, or a folder ending in "/". The scripts that build, sign
# and launch the app, everything copied into the bundle, and the sources that decide what
# a release build leaves out and what its launch checks look at.
RELEASE_CONFIG=(
    "Resources/"
    "Sources/CLlamaLoader/"
    "Sources/CedricApp/DevHooks.swift"
    "Sources/CedricApp/MoveToApplications.swift"
    "Sources/CedricApp/Owl/OwlResourcesCheck.swift"
    "Sources/CedricApp/Updater.swift"
    "Sources/CedricCore/DevEnvironment.swift"
    "Sources/CedricCore/UpdateCheckPolicy.swift"
    "Sources/CedricCore/UpdateConfig.swift"
    "Sources/CedricCore/Version.swift"
    "Scripts/bundle-app.sh"
    "Scripts/cedric"
    "Scripts/check-env.sh"
    "Scripts/copy-preview.sh"
    "Scripts/doc-types-rows.sh"
    "Scripts/doctypes-check.sh"
    "Scripts/launch-check.sh"
    "Scripts/owl-check-bundle.sh"
    "Scripts/release.sh"
    "Scripts/sign-adhoc.sh"
    "Scripts/sign-sparkle.sh"
    "Scripts/sparkle-defaults.sh"
)

# appcast-notes-selftest: Scripts/appcast-notes-check.sh and all it runs.
APPCAST_NOTES=(
    "Scripts/appcast-check.py"
    "Scripts/appcast-insert.swift"
    "Scripts/appcast-item.sh"
    "Scripts/appcast-notes-check.sh"
    "Scripts/appcast-versions.sh"
    "Scripts/changelog-html.py"
    "Scripts/sparkle-defaults.sh"
    "Scripts/sparkle-public-key.swift"
)

emit() { # release_config appcast_notes release_build
    echo "release_config=$1"; echo "appcast_notes=$2"; echo "release_build=$3"
}
all() { echo "mac-jobs-needed: all needed: $1" >&2; emit true true true; exit 0; }

# 0 when path $1 is one of the remaining arguments, or inside one ending in "/".
# Case-insensitive, like the volume the repo is edited on.
listed() {
    local p e
    p="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"; shift
    for e in "$@"; do
        e="$(printf '%s' "$e" | tr '[:upper:]' '[:lower:]')"
        case "$e" in
            */) case "$p" in "$e"*) return 0 ;; esac ;;
            *) [ "$p" = "$e" ] && return 0 ;;
        esac
    done
    return 1
}

# For the check script: print a list and stop.
case "${1:-}" in
    --list-release-config) printf '%s\n' "${BOTH[@]}" "${RELEASE_CONFIG[@]}"; exit 0 ;;
    --list-appcast-notes) printf '%s\n' "${BOTH[@]}" "${APPCAST_NOTES[@]}"; exit 0 ;;
esac

base="${1:-}"; head="${2:-}"
[ -n "$base" ] && [ -n "$head" ] || all "no base or head commit given"
base="$(git rev-parse --verify -q "$base^{commit}")" || all "the base commit is not here"
head="$(git rev-parse --verify -q "$head^{commit}")" || all "the head commit is not here"
mb="$(git merge-base "$base" "$head" 2>/dev/null)" && [ -n "$mb" ] || all "no merge-base"
[ "$mb" != "$head" ] || all "the head is already on the base (nothing to diff)"

# --no-renames lists both sides of a move; -z with quotepath off gives raw paths. Through
# a file, not a pipe, so git's own status is checked.
tmp="$(mktemp)" || all "mktemp failed"
trap 'rm -f "$tmp"' EXIT
git -c core.quotepath=false diff --no-renames --name-only -z "$mb" "$head" > "$tmp" 2>/dev/null || all "git diff failed"

n=0; rc=""; an=""; rb=""
while IFS= read -r -d '' f; do
    n=$((n + 1))
    case "$f" in ""|\"*) all "a path that can't be read ($f)" ;; esac
    if listed "$f" "${BOTH[@]}"; then rc="${rc:-$f}"; an="${an:-$f}"; fi
    if listed "$f" "${RELEASE_CONFIG[@]}"; then rc="${rc:-$f}"; fi
    if listed "$f" "${APPCAST_NOTES[@]}"; then an="${an:-$f}"; fi
    if listed "$f" "Sources/"; then rb="${rb:-$f}"; fi
done < "$tmp"
[ "$n" -gt 0 ] || all "the diff is empty"
rb="${rb:-$rc}"

{
    echo "mac-jobs-needed: $n changed path(s)"
    echo "mac-jobs-needed: release-config: ${rc:-not needed}"
    echo "mac-jobs-needed: appcast-notes-selftest: ${an:-not needed}"
    echo "mac-jobs-needed: local release build: ${rb:-not needed}"
} >&2
yn() { [ -n "$1" ] && echo true || echo false; }
emit "$(yn "$rc")" "$(yn "$an")" "$(yn "$rb")"
