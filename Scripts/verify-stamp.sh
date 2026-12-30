#!/bin/bash
# Scripts/verify-stamp.sh <sha> <tree> [extra stamp line ...]
# Called by Scripts/verify.sh as its last step. Writes the verify stamp for <sha>
# only if the work tree still matches what was verified: HEAD is still <sha> and
# the tree is still clean. Otherwise it prints an error and exits 1 WITHOUT writing
# a stamp (other stamps are left alone). Run from inside the work tree.
set -euo pipefail
sha="${1:?usage: verify-stamp.sh <sha> <tree> [line ...]}"
tree="${2:?usage: verify-stamp.sh <sha> <tree> [line ...]}"
shift 2

now="$(git rev-parse HEAD)"
if [ "$now" != "$sha" ]; then
    echo "verify-stamp.sh: HEAD moved during the run ($sha -> $now). No stamp written. Rerun Scripts/verify.sh and leave the work tree alone while it runs." >&2
    exit 1
fi
# A failed git status (a corrupt index) is not a clean tree (astra-483).
if ! porcelain="$(git status --porcelain --untracked-files=normal)"; then
    echo "verify-stamp.sh: git status failed, so the tree cannot be shown clean. No stamp written." >&2
    exit 1
fi
if [ -n "$porcelain" ]; then
    echo "verify-stamp.sh: work tree changed during the run. No stamp written. Rerun Scripts/verify.sh and leave the work tree alone while it runs." >&2
    echo "$porcelain" >&2
    exit 1
fi

stamp_dir="$(git rev-parse --git-common-dir)/verify-stamps"
mkdir -p "$stamp_dir"
stamp="$stamp_dir/$sha"
# Whole or not at all: pre-push reads only the first lines, so a write cut short would pass (astra-444).
part="$(mktemp "$stamp_dir/.part.XXXXXX")" || { echo "verify-stamp.sh: no stamp written (mktemp in $stamp_dir failed)" >&2; exit 1; }
trap 'rm -f "$part"' EXIT
{
    echo "sha=$sha"
    echo "clean=1"
    echo "tree=$tree"
    echo "verified_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "host=$(hostname)"
    echo "worktree=$(pwd)"
    for line in "$@"; do echo "$line"; done
} > "$part" && chmod 644 "$part" && mv -f "$part" "$stamp" || { echo "verify-stamp.sh: no stamp written (writing to $stamp_dir failed)" >&2; exit 1; }
echo "verify.sh: stamped $sha -> $stamp"
