#!/bin/bash
# Scripts/verify-mac-jobs-check.sh: tests Scripts/mac-jobs-needed.sh in a throwaway repo, and
# holds its two lists to the scripts tests.yml's release-config and appcast-notes-selftest
# jobs really run (followed through the scripts those call), so a new helper can't go unlisted.
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/.." && pwd)"
tool="${MAC_JOBS_UNDER_TEST:-$here/mac-jobs-needed.sh}"
bad=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; bad=$((bad + 1)); }

# --- 1. The lists cover what the jobs run -----------------------------------------------
python3 - "$root" "$tool" <<'PY' || bad=$((bad + 1))
import os, re, subprocess, sys
root, tool = sys.argv[1], sys.argv[2]
wf = open(os.path.join(root, ".github/workflows/tests.yml"), encoding="utf-8").read()
# Named in these scripts without being run by them on this path.
NOT_RUN = {
    "release-config": {"Scripts/release.sh"},             # check-env.sh's refusal text (listed anyway)
    "appcast-notes-selftest": {"Scripts/release-candidate.sh"},   # appcast-check.py's docstring
}
def code(text):
    return "\n".join(l for l in text.split("\n") if not re.match(r"\s*(#|//)", l))
def job(name):
    m = re.search(r"^  %s:\n(.*?)(?=^  [A-Za-z0-9_-]+:\n|\Z)" % re.escape(name), wf, re.S | re.M)
    if not m: sys.exit("FAIL no job %s in tests.yml" % name)
    return m.group(1)
def refs(text):
    out = set()
    for m in re.finditer(r"(?:Scripts|\$HERE|\$\{HERE\}|\$here)/([A-Za-z0-9_./-]+)", code(text)):
        p = "Scripts/" + m.group(1).rstrip(".")
        if os.path.isfile(os.path.join(root, p)): out.add(p)
    return out
fail = 0
for name, flag in (("release-config", "--list-release-config"), ("appcast-notes-selftest", "--list-appcast-notes")):
    listed = subprocess.run(["bash", tool, flag], capture_output=True, text=True, check=True).stdout.split("\n")
    listed = [l for l in listed if l]
    seen, todo = set(), refs(job(name))
    if not todo: print("FAIL %s runs no Scripts/ file (scan broken?)" % name); fail = 1
    while todo:
        p = todo.pop()
        if p in seen or p in NOT_RUN[name]: continue
        seen.add(p)
        todo |= refs(open(os.path.join(root, p), encoding="utf-8", errors="replace").read())
    for p in sorted(seen):
        if p in listed: print("ok   %s runs %s: listed" % (name, p))
        else: print("FAIL %s runs %s, which Scripts/mac-jobs-needed.sh does not list" % (name, p)); fail = 1
    for p in listed:
        if p != "Package.resolved" and not os.path.exists(os.path.join(root, p)):
            print("FAIL %s lists %s, which does not exist (renamed?)" % (name, p)); fail = 1
sys.exit(fail)
PY

# --- 2. The workflow asks it, and runs both jobs unless the answer is a plain "false" ----
wf="$root/.github/workflows/tests.yml"
for pair in "release-config release_config" "appcast-notes-selftest appcast_notes"; do
    # shellcheck disable=SC2086
    set -- $pair
    body="$(awk -v j="  $1:" '$0 == j {p = 1; next} p && /^  [A-Za-z0-9_-]+:$/ {exit} p' "$wf")"
    want="    if: \${{ !cancelled() && needs.changes.outputs.$2 != 'false' }}"
    if grep -qxF -- "$want" <<<"$body" && grep -qxF -- "    needs: changes" <<<"$body"; then ok "$1 runs unless changes says $2=false"; else no "$1 lacks 'needs: changes' or '$want'"; fi
done
for j in test test-swift61 ios-test candidate-selftest; do
    body="$(awk -v j="  $j:" '$0 == j {p = 1; next} p && /^  [A-Za-z0-9_-]+:$/ {exit} p' "$wf")"
    if [ -n "$body" ] && ! grep -qE '^    (if|needs):' <<<"$body"; then ok "$j runs on every pull request"; else no "$j is missing or conditional"; fi
done

# --- 3. Decisions, in a scratch repo ------------------------------------------------------
T=$(mktemp -d) && [ -n "$T" ] && [ -d "$T" ] || { echo "FAIL mktemp -d failed; not continuing"; exit 1; }
trap 'rm -rf "$T"' EXIT
cd "$T" || exit 1
g() { git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
g init -q . && g checkout -q -b base
put() { mkdir -p "$(dirname "$1")" && echo "$RANDOM$RANDOM" >> "$1"; }
for f in Sources/CedricApp/HexView.swift Resources/AI/models.json Scripts/perf-check.sh README.md; do put "$f"; done
g add -A && g commit -qm base
B=$(git rev-parse HEAD)
expect() { # label, wanted "release_config appcast_notes release_build", then args for the tool
    local label=$1 want=$2 got; shift 2
    got="$(bash "$tool" "$@" 2>/dev/null | sed 's/^[a-z_]*=//' | tr '\n' ' ')"
    [ "${got% }" = "$want" ] && ok "$label ($want)" || no "$label: got '${got% }', want '$want'"
}
change() { # label, wanted, paths...
    local label=$1 want=$2 f; shift 2
    g checkout -q --detach "$B"
    for f in "$@"; do put "$f"; done
    g add -A && g commit -qm change
    expect "$label" "$want" "$B" HEAD
}
change "app code"                    "false false true"  Sources/CedricApp/HexView.swift
change "tests and docs"              "false false false" Tests/CedricCoreTests/A.swift README.md docs/updates.md
change "iOS code"                    "false false false" ios/Owlink/A.swift
change "an unrelated script"         "false false false" Scripts/perf-check.sh
change "a bundled resource"          "true false true"   Resources/AI/models.json
change "a new resource folder"       "true false true"   Resources/New/a.txt
change "the bundle script"           "true false true"   Scripts/bundle-app.sh
change "the version"                 "true false true"   Sources/CedricCore/Version.swift
change "the feed script"             "false true false"  Scripts/appcast-item.sh
change "the update key"              "true true true"    Scripts/sparkle-defaults.sh
change "the workflow"                "true true true"    .github/workflows/tests.yml
change "the decision script"         "true true true"    Scripts/mac-jobs-needed.sh
change "the packages"                "true true true"    Package.swift
change "another case of a listed path" "true false true" scripts/Bundle-App.sh
change "a name that only starts alike" "false false false" Scripts/bundle-app.sh.txt
change "a path with a space and an accent" "true false true" "Resources/caf é.txt"
change "one listed path among many"  "true false true"   README.md Tests/a.swift Resources/z.txt Sources/CedricApp/HexView.swift
g checkout -q --detach "$B"; g rm -q Resources/AI/models.json; g commit -qm deleted
expect "a deleted resource"          "true false true"   "$B" HEAD
g checkout -q --detach "$B"; mkdir -p docs; g mv Resources/AI/models.json docs/models.json; g commit -qm moved
expect "a resource moved away"       "true false true"   "$B" HEAD
# The way GitHub sees a pull request: a merge commit, compared with its first parent.
g checkout -q --detach "$B"; put Sources/CedricApp/HexView.swift; g add -A; g commit -qm pr; P=$(git rev-parse HEAD)
g checkout -q --detach "$B"; put Resources/AI/models.json; g add -A; g commit -qm "main moved"; M=$(git rev-parse HEAD)
g merge -q --no-ff -m merge "$P" >/dev/null
expect "main's own changes don't count (merge commit)" "false false true" HEAD^1 HEAD
expect "main's own changes don't count (branch head)"  "false false true" "$M" "$P"
# Anything uncertain runs everything.
expect "no arguments"                "true true true"
expect "an unknown base"             "true true true"    0123456789012345678901234567890123456789 HEAD
expect "head on base"                "true true true"    "$M" "$B"
g checkout -q --detach "$B"; g commit -q --allow-empty -m empty
expect "an empty change"             "true true true"    "$B" HEAD
g checkout -q --orphan alone; g commit -qm alone
expect "no common history"           "true true true"    "$B" HEAD

[ "$bad" = 0 ] && echo "=== verify-mac-jobs-check: PASS" || echo "=== verify-mac-jobs-check: $bad FAILED"
exit "$bad"
