#!/bin/bash
# Self-test for Scripts/release-candidate.sh (the candidate and tag jobs' logic),
# runnable locally with no secrets: a stub `gh` answers the GitHub API, fixtures
# are signed with THROWAWAY Ed25519 keys, and `source` is judged in temp git
# repos. RC=<script> runs the same cases against another copy of the script
# (to show a case fails against an older one). Needs an OpenSSL 3+ (Ed25519).
set -uo pipefail
# astra-638: this test runs git on scratch repos; an exported GIT_DIR / GIT_WORK_TREE (a git hook, or a caller) would
# make those git commands act on the caller's repo instead. Scripts/verify-git-env-check.sh holds this to account.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR
HERE=$(cd "$(dirname "$0")/.." && pwd)
RC=${RC:-$HERE/Scripts/release-candidate.sh}
# No `set -e` here (each case reports and goes on), so a failed mktemp must stop the run: the cases
# git-init and commit in $T, which would otherwise be the real checkout (mktemp-guard-check.sh).
T=$(mktemp -d) && [ -n "$T" ] && [ -d "$T" ] || { echo "FAIL mktemp -d failed"; exit 1; }
# chmod first: a case makes a directory unreadable (astra-666), and rm -rf could not empty it.
trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
fails=0
n_ok=0
ok() { echo "ok: $*"; n_ok=$((n_ok+1)); }
bad() { echo "FAIL: $*" >&2; fails=1; }

OSSL=""
for c in "${OPENSSL:-}" "$(command -v openssl || true)" /opt/homebrew/bin/openssl /usr/local/bin/openssl; do
    [ -n "$c" ] && [ -x "$c" ] && [[ $("$c" version) =~ ^OpenSSL\ [3-9] ]] && { OSSL=$c; break; }
done
[ -n "$OSSL" ] || { echo "release-candidate-check: no OpenSSL 3+ (Ed25519) found; set OPENSSL" >&2; exit 1; }
export OPENSSL=$OSSL

V=9.9.9 SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa OTHER=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb RUN=424242
TAGOBJ=dddddddddddddddddddddddddddddddddddddddd
STAMP="sha=$SHA tree=cccccccccccccccccccccccccccccccccccccccc verify_kind=tag ios_build=ran ios_tests=ran ios_core=ran ios_ai=ran"

# --- fixture feeds, signed like Sparkle's sign_update does (feed = signed part + comment) ---
cat > "$T/fx.py" <<'PY'
import base64, subprocess, sys, tempfile, os
OS = os.environ["OPENSSL"]
def sign(seed, msg):
    with tempfile.TemporaryDirectory() as d:
        open(f"{d}/k", "wb").write(bytes.fromhex("302e020100300506032b657004220420") + seed)
        open(f"{d}/m", "wb").write(msg)
        subprocess.run([OS, "pkeyutl", "-sign", "-inkey", f"{d}/k", "-keyform", "DER", "-rawin", "-in", f"{d}/m", "-out", f"{d}/s"], check=True)
        return open(f"{d}/s", "rb").read()
def pub(seed):
    with tempfile.TemporaryDirectory() as d:
        open(f"{d}/k", "wb").write(bytes.fromhex("302e020100300506032b657004220420") + seed)
        r = subprocess.run([OS, "pkey", "-inform", "DER", "-in", f"{d}/k", "-pubout", "-outform", "DER"], capture_output=True, check=True)
        return r.stdout[-32:]
cmd = sys.argv[1]
if cmd == "pub":
    print(base64.b64encode(pub(base64.b64decode(open(sys.argv[2]).read()))).decode())
else:
    out, zipf, seedf, version = sys.argv[2:6]
    opts = sys.argv[6:]
    seed = base64.b64decode(open(seedf).read())
    base = version.split("-")[0]
    url = f"https://github.com/d4rkwyng/owlink/releases/download/v{version}/Owlink-{base}.zip"
    items = 1; extra = ""; desc = "<p>Fixture notes &lt;ok&gt;</p>"; i = 0
    while i < len(opts):
        o = opts[i]
        if o == "--url": url = opts[i + 1]; i += 2
        elif o == "--items": items = int(opts[i + 1]); i += 2
        elif o == "--extra-link": extra = f"<sparkle:releaseNotesLink>{opts[i + 1]}</sparkle:releaseNotesLink>"; i += 2
        elif o == "--no-desc": desc = None; i += 1
        else: raise SystemExit("bad option " + o)
    z = open(zipf, "rb").read()
    zs = base64.b64encode(sign(seed, z)).decode()
    d = f"<description><![CDATA[{desc}]]></description>" if desc else ""
    item = (f'<item><title>Version {base}</title><sparkle:version>{base}</sparkle:version>'
            f'<sparkle:shortVersionString>{base}</sparkle:shortVersionString>{d}{extra}'
            f'<enclosure url="{url}" length="{len(z)}" type="application/octet-stream" sparkle:edSignature="{zs}"/></item>')
    body = ('<?xml version="1.0" encoding="utf-8"?>\n<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">'
            '<channel><title>Owlink</title>' + item * items + '</channel></rss>').encode()
    sig = base64.b64encode(sign(seed, body)).decode()
    open(out, "wb").write(body + f"<!-- sparkle-signatures:\nedSignature: {sig}\nlength: {len(body)}\n-->\n".encode())
PY
head -c 32 /dev/urandom | base64 > "$T/seed";  head -c 32 /dev/urandom | base64 > "$T/seed2"
PUB=$(python3 "$T/fx.py" pub "$T/seed")
export OWLINK_TEST_PUBKEY=$PUB
head -c 3000 /dev/urandom > "$T/zip"

# A dist laid out as the workflow lays it out: notes by `notes` into dist/, the rest from the build.
mkdist() { # DIR [feed opts...]
    local d=$1; shift
    mkdir -p "$d"
    echo dmg > "$d/Owlink-$V.dmg"; cp "$T/zip" "$d/Owlink-$V.zip"
    python3 "$T/fx.py" feed "$d/appcast.xml" "$T/zip" "$T/seed" $V "$@"
}
mkrepo() { # DIR  Version.swift-version  MARKETING_VERSION  CHANGELOG-version [after-main-commit]
    local d=$1
    mkdir -p "$d/Sources/CedricCore" "$d/ios/Owlink.xcodeproj"
    printf 'public enum CedricVersion {\n    public static let source = "%s"\n}\n' "$2" > "$d/Sources/CedricCore/Version.swift"
    printf '\t\t\t\tMARKETING_VERSION = "%s";\n\t\t\t\tMARKETING_VERSION = "%s";\n' "$3" "$3" > "$d/ios/Owlink.xcodeproj/project.pbxproj"
    # shellcheck disable=SC2016  # the backticks are markdown
    printf '# Changelog\n\n## [Unreleased]\n\n## [%s]\n\n### Fixed\n- **A** fix with `code`.\n\n[%s]: https://x\n' "$4" "$4" > "$d/CHANGELOG.md"
    git -C "$d" init -q; git -C "$d" add -A
    git -C "$d" -c user.name=t -c user.email=t@t commit -q -m c1
    git -C "$d" update-ref refs/remotes/origin/main HEAD
    if [ -n "${5-}" ]; then echo x > "$d/x"; git -C "$d" add -A; git -C "$d" -c user.name=t -c user.email=t@t commit -q -m c2; fi
}
realstamp() { # REPO  [ios_ai]  -> a stamp file in verify-stamp.sh's real format
    local sha tree; sha=$(git -C "$1" rev-parse HEAD); tree=$(git -C "$1" rev-parse 'HEAD^{tree}')
    cat > "$T/stampfile" <<EOS
sha=$sha
clean=1
tree=${3:-$tree}
verified_at=2026-12-06T22:41:39Z
host=geonosis.local
worktree=/Users/droid/GitHub-wt/x
verify_kind=tag
ios_build=ran
ios_tests=ran
ios_core=ran
ios_ai=${2:-ran}
ios_tests_OwlinkSnapshotTests=638
ios_xctest_hash_OwlinkSnapshotTests=ba3c4f144e006630
ios_tests_OwlinkCoreTests=2185
ios_xctest_hash_OwlinkCoreTests=e5cdb9c5d04c2884
ios_tests_OwlinkAITests=532
ios_xctest_hash_OwlinkAITests=ce76ca1bbffb7823
ios_tests_log=/Users/droid/GitHub/owlink/.git/verify-stamps/$sha.ios.log
ios_dd=/Users/droid/GitHub-wt/x/.dd/verify-ios
EOS
}
expect_fail() { # NAME WANT-SUBSTRING command...
    local name=$1 want=$2; shift 2
    local out rc=0; out=$("$@" 2>&1) || rc=$?
    if [ $rc != 0 ] && grep -qF -- "$want" <<<"$out"; then ok "refused: $name"; else bad "$name: rc=$rc, wanted [$want], got: $out"; fi
}

# ===== source, in temp git repos (astra-610 LA-11, astra-601 LA-2) =====
src() { CANDIDATE_ROOT=$1 "$RC" source "$V" "$(git -C "$1" rev-parse HEAD)" "${2-}"; }
R=$T/repo-good; mkrepo "$R" $V $V $V; realstamp "$R"
line=$("$RC" stamp-line "$T/stampfile" 2>&1) || true
case "$line" in *ios_tests_log*|*" ") bad "stamp-line kept ios_tests_log or a trailing space: [$line]" ;; *) ok "stamp-line drops ios_tests_log, ios_dd and the trailing space" ;; esac
rc=0; out=$(src "$R" "$line" 2>&1) || rc=$?
if [ $rc = 0 ]; then ok "source accepts a good candidate with a REAL verify.sh stamp (via stamp-line)"; else bad "good source refused: $out"; fi
rc=0; out=$(src "$R" "  $line  " 2>&1) || rc=$?
if [ $rc = 0 ]; then ok "source ignores whitespace around the stamp line"; else bad "padded stamp refused: $out"; fi
rc=0; out=$(src "$R" "$line ios_tests_log=/x/y.log" 2>&1) || rc=$?
if [ $rc != 0 ]; then ok "refused: a stamp line that still holds ios_tests_log=<path>"; else bad "stamp with a path accepted"; fi
expect_fail "a version with a line break" "line break" env CANDIDATE_ROOT="$R" "$RC" source $'9.9.9\nx' "$(git -C "$R" rev-parse HEAD)" "$line"
expect_fail "a stamp with a line break inside" "line break" env CANDIDATE_ROOT="$R" "$RC" source $V "$(git -C "$R" rev-parse HEAD)" $'sha=1\nios_ai=ran'
R2=$T/repo-notmain; mkrepo "$R2" $V $V $V yes; realstamp "$R2"
expect_fail "a commit that is not on origin/main" "not on origin/main" src "$R2" "$("$RC" stamp-line "$T/stampfile")"
realstamp "$R" ran 1111111111111111111111111111111111111111
expect_fail "a stamp for another tree" "tree is not" src "$R" "$("$RC" stamp-line "$T/stampfile")"
realstamp "$R" skipped
expect_fail "a stamp with ios_ai not ran" "ios_ai!=ran" src "$R" "$("$RC" stamp-line "$T/stampfile")"
R3=$T/repo-mv; mkrepo "$R3" $V 9.9.8 $V; realstamp "$R3"
expect_fail "a MARKETING_VERSION that is not the version" "MARKETING_VERSION" src "$R3" "$("$RC" stamp-line "$T/stampfile")"
R6=$T/repo-sdk; mkrepo "$R6" $V $V $V
printf '\t\t\t\t"MARKETING_VERSION[sdk=iphoneos*]" = 9.9.8;\n' >> "$R6/ios/Owlink.xcodeproj/project.pbxproj"
git -C "$R6" -c user.name=t -c user.email=t@t commit -q -a -m sdk; git -C "$R6" update-ref refs/remotes/origin/main HEAD; realstamp "$R6"
expect_fail "a MARKETING_VERSION for one SDK that is not the version" "MARKETING_VERSION" src "$R6" "$("$RC" stamp-line "$T/stampfile")"
R4=$T/repo-cl; mkrepo "$R4" $V $V 9.9.8; realstamp "$R4"
expect_fail "a CHANGELOG with no section for the version" "CHANGELOG.md has no" src "$R4" "$("$RC" stamp-line "$T/stampfile")"
R5=$T/repo-vs; mkrepo "$R5" 9.9.8 $V $V; realstamp "$R5"
expect_fail "a Version.swift that is not the version" "Version.swift source" src "$R5" "$("$RC" stamp-line "$T/stampfile")"

# ===== notes into dist, then stage (astra-600 LA-1) =====
N=$T/notes-repo; mkrepo "$N" $V $V $V
mkdir -p "$T/wf"; mkdist "$T/wf/dist"
rc=0; out=$(CANDIDATE_ROOT="$N" "$RC" notes v$V "$T/wf/dist" 2>&1) || rc=$?
if [ $rc = 0 ] && [ -s "$T/wf/dist/release-notes.md" ] && grep -q '<strong>A</strong> fix with <code>code</code>' "$T/wf/dist/release-notes.html"; then
    ok "notes writes release-notes.md and the HTML into dist/, as the workflow does"
else bad "notes: rc=$rc $out"; fi
rc=0; out=$("$RC" stage "$T/wf/dist" "$T/wf/out" $V $SHA "$STAMP" $RUN 2>&1) || rc=$?
if [ $rc = 0 ] && [ -f "$T/wf/out/release-notes.md" ] && [ -f "$T/wf/out/candidate-manifest.txt" ]; then
    ok "stage works from a dist laid out exactly as the workflow lays it out (no hand-placed notes)"
else bad "stage from the workflow's dist: rc=$rc $out"; fi
{ cp "$T/wf/dist/release-notes.md" "$T/dist-notes.md" 2>/dev/null || echo notes > "$T/dist-notes.md"; }
mkdist "$T/dist"; cp "$T/dist-notes.md" "$T/dist/release-notes.md"
"$RC" stage "$T/dist" "$T/good" $V $SHA "$STAMP" $RUN >/dev/null || { echo "release-candidate-check: cannot stage the base fixture" >&2; exit 1; }

# ===== attach, with a stub gh =====
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'GH'
#!/bin/bash
fx=$FX
echo "$*" >> "$FX/../calls"
case "$*" in
  "api repos/o/r/git/ref/tags/v9.9.9 --jq .object.type") [ -f $fx/reftype ] && cat $fx/reftype || exit 1 ;;
  "api repos/o/r/git/ref/tags/v9.9.9 --jq .object.sha") cat $fx/refsha ;;
  "api repos/o/r/git/tags/$TAGOBJ --jq .message") cat $fx/message ;;
  "api repos/o/r/git/tags/$TAGOBJ --jq .object.type") echo commit ;;
  "api repos/o/r/git/tags/$TAGOBJ --jq .object.sha") cat $fx/tagcommit ;;
  "api -i repos/o/r/releases/tags/v9.9.9 "*) printf 'HTTP/2.0 200 OK\r\n\r\ndraft=false\n' ;;
  "api -i repos/o/r/commits/refs/tags/v9.9.9 --jq .sha") cat $fx/tagguard 2>/dev/null; exit $(cat $fx/tagguard.rc 2>/dev/null || echo 1) ;;
  "api -i repos/o/r/git/ref/tags/v9.9.9 --jq .ref") cat $fx/tagref 2>/dev/null; exit $(cat $fx/tagref.rc 2>/dev/null || echo 1) ;;
  "api repos/o/r/compare/main..."*" --jq .status") [ -f $fx/compare ] && cat $fx/compare || { echo "gh: HTTP 500" >&2; exit 1; } ;;
  "api repos/o/r/actions/runs/"*"/artifacts --jq "*) [ -f $fx/artifact ] && cat $fx/artifact || true ;;
  "api repos/o/r/actions/runs/"*" --jq "*) [ -f $fx/run ] && cat $fx/run || exit 1 ;;
  "run download "*) cp -R "$FX/artifactdir/." "${@: -1}" ;;
  *) echo "stub gh: unexpected call: $*" >&2; exit 97 ;;
esac
GH
chmod +x "$T/bin/gh"
reset() {
    rm -rf "$T/fx" "$T/calls" "$T/out"; mkdir -p "$T/fx"; : > "$T/calls"; cp -R "$T/good" "$T/fx/artifactdir"
    echo tag > "$T/fx/reftype"; echo $TAGOBJ > "$T/fx/refsha"; echo $SHA > "$T/fx/tagcommit"
    printf 'Owlink %s\n\ncandidate-run: %s\n' $V $RUN > "$T/fx/message"
    echo "completed success workflow_dispatch main .github/workflows/release.yml" > "$T/fx/run"
    echo "7 false" > "$T/fx/artifact"
}
export TAGOBJ
gh_env() { PATH="$T/bin:$PATH" FX="$T/fx" GITHUB_REPOSITORY=o/r env "$@"; }
attach() { gh_env GITHUB_EVENT_NAME=push GITHUB_SHA="${GSHA:-$SHA}" "$RC" attach v$V "${1-}" "$T/out" 2>&1; }
expect_ref() { # name, want-substring, run-id arg
    local name=$1 want=$2; shift 2
    local out rc=0; out=$(attach "$@") || rc=$?
    if [ $rc != 0 ] && grep -qF "$want" <<<"$out"; then ok "refused: $name"; else bad "$name: rc=$rc, wanted [$want], got: $out"; fi
}
no_writes() { ! grep -Eq '(^| )(release|--method|-X|-f|-F|--field|--input)( |$)|api .*/releases' "$T/calls"; }
swap_artifact() { # replace the artifact dir with a freshly staged one built from a dist dir
    rm -rf "$T/fx/artifactdir"; "$RC" stage "$1" "$T/fx/artifactdir" $V $SHA "$STAMP" $RUN >/dev/null
}

rc=0; reset; out=$(attach) || rc=$?; if [ $rc = 0 ]; then ok "a matching candidate is accepted (run id from the tag message, signed appcast verified)"; else bad "good candidate refused: $out"; fi
rc=0; reset; out=$(attach $RUN) || rc=$?; if [ $rc = 0 ]; then ok "a matching candidate is accepted (explicit run id)"; else bad "good candidate with explicit id refused: $out"; fi
reset; echo $OTHER > "$T/fx/tagcommit"; GSHA=$OTHER expect_ref "wrong SHA (tag commit is not the candidate's)" "not the same commit"
reset; echo x >> "$T/fx/artifactdir/Owlink-$V.zip"; expect_ref "wrong hash (zip changed after staging)" "sha256 of Owlink-$V.zip does not match"
reset; echo x >> "$T/fx/artifactdir/appcast.xml"; expect_ref "wrong hash (appcast changed)" "sha256 of appcast.xml does not match"
reset; rm -f "$T/fx/artifact"; expect_ref "no candidate (run has no artifact)" "no candidate"
reset; rm -f "$T/fx/run"; expect_ref "no candidate (run does not exist)" "no candidate"
reset; printf 'Owlink\n' > "$T/fx/message"; expect_ref "no candidate (no candidate-run line, no run id)" "no candidate"
reset; echo "7 true" > "$T/fx/artifact"; expect_ref "expired candidate" "candidate expired: re-run candidate"
reset; echo "completed failure workflow_dispatch main .github/workflows/release.yml" > "$T/fx/run"; expect_ref "a failed run" "not completed/success"
reset; echo "completed success workflow_dispatch some-branch .github/workflows/release.yml" > "$T/fx/run"; expect_ref "a run from another branch" "not main"
reset; echo "completed success push main .github/workflows/release.yml" > "$T/fx/run"; expect_ref "a run that is not a candidate dispatch" "not a candidate"
reset; expect_ref "a manifest from another run" "not run 999" 999
reset; echo extra > "$T/fx/artifactdir/extra.bin"; expect_ref "an extra file in the artifact" "holds ["
reset; echo extra > "$T/fx/artifactdir/candidate-manifestXtxt"; expect_ref "a near-match of the manifest's name (exact names only)" "holds ["
reset; sed 's/^version=.*/version=1.0.0/' "$T/good/candidate-manifest.txt" > "$T/fx/artifactdir/candidate-manifest.txt"; expect_ref "a manifest for another version" "not $V"
reset; grep -v '^sha256 .*release-notes.md' "$T/good/candidate-manifest.txt" > "$T/fx/artifactdir/candidate-manifest.txt"; expect_ref "a manifest that omits a file" "the manifest lists"
# candidate-run lines (astra-604 LA-5)
reset; printf 'Owlink\n\ncandidate-run: %s\ncandidate-run: 999\n' $RUN > "$T/fx/message"; expect_ref "two candidate-run lines in the tag message" "exactly one"
# push SHA: the commit or the tag object, nothing else (astra-609 LA-10)
reset; rc=0; out=$(GSHA=$TAGOBJ attach) || rc=$?; if [ $rc = 0 ]; then ok "a push event whose SHA is the TAG OBJECT is accepted"; else bad "tag-object GITHUB_SHA refused: $out"; fi
reset; rc=0; out=$(GSHA=$SHA attach) || rc=$?; if [ $rc = 0 ]; then ok "a push event whose SHA is the peeled COMMIT is accepted"; else bad "commit GITHUB_SHA refused: $out"; fi
reset; GSHA=$OTHER expect_ref "a push event SHA that is neither" "neither"
reset; echo commit > "$T/fx/reftype"; echo $OTHER > "$T/fx/refsha"; rc=0; out=$(GSHA=$OTHER attach) || rc=$?
if [ $rc != 0 ] && grep -qF "no candidate" <<<"$out"; then ok "refused: a lightweight tag with no run id"; else bad "lightweight tag: $out"; fi
reset; rm -f "$T/fx/reftype"; expect_ref "a tag that does not exist" "does not exist"
reset; expect_ref "a run id with a line break" "line break" $'1\n2'
# the appcast: structure and signature (astra-605 LA-6)
mkdist "$T/d-wrongkey"; python3 "$T/fx.py" feed "$T/d-wrongkey/appcast.xml" "$T/zip" "$T/seed2" $V; cp "$T/dist-notes.md" "$T/d-wrongkey/release-notes.md"
reset; swap_artifact "$T/d-wrongkey"; expect_ref "an appcast signed with another key" "does NOT verify with the committed public key"
mkdist "$T/d-url" --url "https://github.com/d4rkwyng/owlink/releases/download/v$V/Owlink-$V.zip.evil"; cp "$T/dist-notes.md" "$T/d-url/release-notes.md"
reset; swap_artifact "$T/d-url"; expect_ref "an appcast enclosure url that is only a near match" "not exactly"
mkdist "$T/d-other" --url "https://evil.example/Owlink-$V.zip"; cp "$T/dist-notes.md" "$T/d-other/release-notes.md"
reset; swap_artifact "$T/d-other"; expect_ref "an appcast enclosure on another host" "not exactly"
mkdist "$T/d-two" --items 2; cp "$T/dist-notes.md" "$T/d-two/release-notes.md"
reset; swap_artifact "$T/d-two"; expect_ref "an appcast with two items" "not exactly one"
mkdist "$T/d-link" --extra-link "https://evil.example/notes"; cp "$T/dist-notes.md" "$T/d-link/release-notes.md"
reset; swap_artifact "$T/d-link"; expect_ref "an appcast with a notes link outside the release's download folder" "points outside"
mkdist "$T/d-nodesc" --no-desc; cp "$T/dist-notes.md" "$T/d-nodesc/release-notes.md"
reset; swap_artifact "$T/d-nodesc"; expect_ref "an appcast with no description (release notes)" "no <description>"
mkdist "$T/d-edit"; sed 's/Fixture notes/Fixture n0tes/' "$T/d-edit/appcast.xml" > "$T/d-edit/a2"; mv "$T/d-edit/a2" "$T/d-edit/appcast.xml"; cp "$T/dist-notes.md" "$T/d-edit/release-notes.md"
reset; swap_artifact "$T/d-edit"; expect_ref "an appcast whose description was edited after signing" "does NOT verify"
# verify_only
reset; rc=0; out=$(VERIFY_ONLY=true attach $RUN) || rc=$?
if [ $rc = 0 ] && [ "$(tail -1 <<<"$out")" = "candidate verified: run $RUN commit $SHA version $V" ] && [ "$(wc -l <<<"$out" | tr -d ' ')" = 1 ] && [ -s "$T/calls" ] && no_writes; then
    ok "verify_only: a matching candidate prints the verified line, exits 0, and no gh write was attempted ($(wc -l < "$T/calls" | tr -d ' ') gh calls, all reads)"
else bad "verify_only matching: rc=$rc out=[$out] calls=[$(cat "$T/calls")]"; fi
reset; touch "$T/fx/published"; rc=0; out=$(VERIFY_ONLY=true attach $RUN) || rc=$?
if [ $rc = 0 ] && [ "$(tail -1 <<<"$out")" = "candidate verified: run $RUN commit $SHA version $V" ] && no_writes && ! grep -q "releases/tags" "$T/calls"; then
    ok "verify_only: a tag whose release is already published still reaches the verified line; no release call, no write"
else bad "verify_only against a published tag: rc=$rc out=[$out] calls=[$(cat "$T/calls")]"; fi
reset; rc=0; out=$(VERIFY_ONLY=true attach 999) || rc=$?
if [ $rc != 0 ] && ! grep -q "candidate verified" <<<"$out" && no_writes; then ok "verify_only: a wrong run id is refused, no verified line, no gh write attempted"; else bad "verify_only wrong run id: rc=$rc out=[$out]"; fi
reset; echo "7 true" > "$T/fx/artifact"; rc=0; out=$(VERIFY_ONLY=true attach) || rc=$?
if [ $rc != 0 ] && grep -qF "candidate expired: re-run candidate" <<<"$out" && no_writes; then ok "verify_only: an expired candidate is refused, no gh write attempted"; else bad "verify_only expired: $out"; fi

# an occupied OUT is refused before any download and never wiped (astra-639)
for vo in "" 1; do
    reset; mkdir -p "$T/out"; echo precious > "$T/out/keep.txt"; rc=0; out=$(VERIFY_ONLY=$vo attach $RUN) || rc=$?
    if [ $rc != 0 ] && grep -qF "is not empty" <<<"$out" && [ "$(cat "$T/out/keep.txt" 2>/dev/null)" = precious ] && ! grep -q "^run download" "$T/calls"; then
        ok "attach${vo:+ (VERIFY_ONLY=1)}: a non-empty OUT is refused before any download and keep.txt is untouched"
    else bad "attach${vo:+ VERIFY_ONLY} non-empty OUT: rc=$rc keep=[$(cat "$T/out/keep.txt" 2>/dev/null)] out=[$out] calls=[$(cat "$T/calls")]"; fi
done
reset; mkdir -p "$T/stg"; echo precious > "$T/stg/keep.txt"; rc=0; out=$("$RC" stage "$T/dist" "$T/stg" $V $SHA "$STAMP" $RUN 2>&1) || rc=$?
if [ $rc != 0 ] && grep -qF "is not empty" <<<"$out" && [ -f "$T/stg/keep.txt" ] && [ ! -e "$T/stg/candidate-manifest.txt" ]; then ok "stage: a non-empty OUT is still refused and left alone"; else bad "stage non-empty OUT: rc=$rc out=[$out]"; fi
# an OUT that can't be listed is refused, not taken for empty (astra-666): with no read permission
# `ls -A` printed nothing and the check passed, then cp could overwrite a file by its known name.
for mode in 000 300; do
    reset; rm -rf "$T/stg"; mkdir -p "$T/stg"; echo precious > "$T/stg/release-notes.md"; chmod $mode "$T/stg"; rc=0
    out=$("$RC" stage "$T/dist" "$T/stg" $V $SHA "$STAMP" $RUN 2>&1) || rc=$?
    chmod 755 "$T/stg"
    if [ $rc != 0 ] && grep -qF "can't be checked as empty" <<<"$out" && [ "$(cat "$T/stg/release-notes.md")" = precious ] && [ ! -e "$T/stg/candidate-manifest.txt" ]; then
        ok "stage: an OUT with mode $mode (unlistable) is refused and its release-notes.md is untouched"
    else bad "stage unlistable OUT mode $mode: rc=$rc notes=[$(cat "$T/stg/release-notes.md" 2>/dev/null)] out=[$out]"; fi
done
# an OUT that is a symlink is refused (astra-681): `find "$out" -mindepth 1` does not follow a symlinked start
# path, so a link to an occupied directory looked empty and cp / gh run download wrote through it; a dangling
# link must not be created through either. Both for stage and for attach (and VERIFY_ONLY attach).
for kind in occupied dangling; do
    for cmd in stage attach attach-vo; do
        reset; rm -rf "$T/stg" "$T/real"; mkdir -p "$T/real"; echo precious > "$T/real/release-notes.md"
        if [ $kind = occupied ]; then target="$T/real"; else target="$T/nowhere"; rm -rf "$T/nowhere"; fi
        link="$T/stg"; [ $cmd = stage ] || link="$T/out"
        ln -s "$target" "$link"; rc=0
        case $cmd in
            stage) out=$("$RC" stage "$T/dist" "$T/stg" $V $SHA "$STAMP" $RUN 2>&1) || rc=$? ;;
            attach) out=$(attach $RUN) || rc=$? ;;
            attach-vo) out=$(VERIFY_ONLY=1 attach $RUN) || rc=$? ;;
        esac
        untouched=1
        [ "$(cat "$T/real/release-notes.md")" = precious ] && [ "$(find "$T/real" -mindepth 1 | wc -l | tr -d ' ')" = 1 ] || untouched=0
        [ $kind = dangling ] && [ -e "$T/nowhere" ] && untouched=0
        if [ $rc != 0 ] && grep -qF "is a symlink" <<<"$out" && [ $untouched = 1 ] && ! grep -q "^run download" "$T/calls"; then
            ok "$cmd: an OUT that is a symlink ($kind target) is refused before any write and the target is untouched"
        else bad "$cmd symlinked OUT ($kind): rc=$rc untouched=$untouched real=[$(find "$T/real" -mindepth 1 | tr '\n' ' ')] out=[$out]"; fi
        rm -f "$link"
    done
done
reset; mkdir -p "$T/out"; rc=0; out=$(attach $RUN) || rc=$?
if [ $rc = 0 ] && [ -f "$T/out/candidate-manifest.txt" ]; then ok "attach: an existing EMPTY OUT works"; else bad "attach into empty OUT: rc=$rc $out"; fi
reset; rc=0; out=$(attach $RUN) || rc=$?
if [ $rc = 0 ] && [ -f "$T/out/candidate-manifest.txt" ]; then ok "attach: a nonexistent OUT is created and works"; else bad "attach into nonexistent OUT: rc=$rc $out"; fi

# ===== tag-guard: fails closed on everything but "no tag yet" or the tag at SHA (astra-608 LA-9, tools-08) =====
# The stub bodies are the real GitHub answers, recorded 2026-12-07 with `gh api -i` (headers trimmed). For a tag that
# does not exist, commits/refs/tags/<tag> answers 422 "No commit found for SHA: refs/tags/<tag>", never 404 (tools-08:
# the old stub's 404 never happens, so the guard blocked every new tag), and git/ref/tags/<tag> answers a clean 404.
NOCOMMIT='HTTP/2.0 422 Unprocessable Entity\r\n\r\n{"message":"No commit found for SHA: refs/tags/v9.9.9","documentation_url":"https://docs.github.com/rest/commits/commits#get-a-commit","status":"422"}\n'
NOREF='HTTP/2.0 404 Not Found\r\n\r\n{"message":"Not Found","documentation_url":"https://docs.github.com/rest/git/refs#get-a-reference","status":"404"}\n'
# tg COMMITS-BODY COMMITS-RC [REF-BODY REF-RC]: with no REF-BODY the git/ref call is not stubbed (it fails with rc 1, no output).
tg() {
    reset; printf '%b' "$1" > "$T/fx/tagguard"; echo "$2" > "$T/fx/tagguard.rc"
    if [ $# -ge 4 ]; then printf '%b' "$3" > "$T/fx/tagref"; echo "$4" > "$T/fx/tagref.rc"; fi
    gh_env "$RC" tag-guard v$V $SHA 2>&1
}
rc=0; out=$(tg "$NOCOMMIT" 1 "$NOREF" 1) || rc=$?; if [ $rc = 0 ] && grep -qF "no tag v$V yet" <<<"$out"; then ok "tag-guard: GitHub's real answers for a missing tag (422 no commit, then ref 404) pass as no tag yet"; else bad "tag-guard missing tag: rc=$rc $out"; fi
rc=0; out=$(tg "HTTP/2.0 200 OK\\r\\n\\r\\n$SHA\\n" 0) || rc=$?; if [ $rc = 0 ]; then ok "tag-guard: an existing tag at the candidate commit passes"; else bad "tag-guard same: $out"; fi
rc=0; out=$(tg "HTTP/2.0 200 OK\\r\\n\\r\\n$OTHER\\n" 0) || rc=$?; if [ $rc != 0 ] && grep -qF "already exists at" <<<"$out"; then ok "refused: a tag at another commit"; else bad "tag-guard other: $out"; fi
rc=0; out=$(tg "$NOREF" 1 "$NOREF" 1) || rc=$?; if [ $rc != 0 ] && grep -qF "could not tell" <<<"$out"; then ok "refused: a 404 from the commits call (GitHub never sends it for a missing tag)"; else bad "tag-guard commits 404: rc=$rc $out"; fi
rc=0; out=$(tg "$NOCOMMIT" 1) || rc=$?; if [ $rc != 0 ] && grep -qF "could not tell" <<<"$out"; then ok "refused: 422 no commit, then no answer from the ref call"; else bad "tag-guard 422 + ref silent: rc=$rc $out"; fi
rc=0; out=$(tg "$NOCOMMIT" 1 'HTTP/2.0 200 OK\r\n\r\nrefs/tags/v9.9.9\n' 0) || rc=$?; if [ $rc != 0 ] && grep -qF "could not tell" <<<"$out"; then ok "refused: 422 no commit but the ref exists (a tag that names no commit)"; else bad "tag-guard 422 + ref 200: rc=$rc $out"; fi
rc=0; out=$(tg "$NOCOMMIT" 1 'HTTP/2.0 502 Bad Gateway\r\n\r\n{"message":"Server Error"}\n' 1) || rc=$?; if [ $rc != 0 ] && grep -qF "could not tell" <<<"$out"; then ok "refused: 422 no commit, then a 5xx from the ref call"; else bad "tag-guard 422 + ref 5xx: rc=$rc $out"; fi
rc=0; out=$(tg 'HTTP/2.0 422 Unprocessable Entity\r\n\r\n{"message":"Validation Failed","status":"422"}\n' 1 "$NOREF" 1) || rc=$?; if [ $rc != 0 ] && grep -qF "could not tell" <<<"$out"; then ok "refused: a 422 with another message"; else bad "tag-guard 422 other: rc=$rc $out"; fi
rc=0; out=$(tg 'HTTP/2.0 422 Unprocessable Entity\r\n\r\n{"message":"No commit found for SHA: refs/tags/v9.9.8","status":"422"}\n' 1 "$NOREF" 1) || rc=$?; if [ $rc != 0 ] && grep -qF "could not tell" <<<"$out"; then ok "refused: a 422 naming another tag"; else bad "tag-guard 422 other tag: rc=$rc $out"; fi
rc=0; out=$(tg "$NOCOMMIT" 1 'HTTP/2.0 404 Not Found\r\n\r\n{"message":"Not Found"}\n' 0) || rc=$?; if [ $rc != 0 ] && grep -qF "could not tell" <<<"$out"; then ok "refused: a ref 404 with gh exit 0 (inconsistent)"; else bad "tag-guard ref 404 rc0: rc=$rc $out"; fi
rc=0; out=$(tg 'HTTP/2.0 500 Internal Server Error\r\n\r\n{"message":"boom"}\n' 1 "$NOREF" 1) || rc=$?; if [ $rc != 0 ] && grep -qF "could not tell" <<<"$out"; then ok "refused: a 5xx from GitHub (fails closed)"; else bad "tag-guard 500: rc=$rc $out"; fi
rc=0; out=$(tg 'HTTP/2.0 403 Forbidden\r\nX-Ratelimit-Remaining: 0\r\n\r\n{"message":"API rate limit exceeded"}\n' 1 "$NOREF" 1) || rc=$?; if [ $rc != 0 ] && grep -qF "could not tell" <<<"$out"; then ok "refused: a rate-limit answer (fails closed)"; else bad "tag-guard rate limit: rc=$rc $out"; fi
rc=0; out=$(tg '' 1) || rc=$?; if [ $rc != 0 ] && grep -qF "could not tell" <<<"$out"; then ok "refused: no answer at all (no network)"; else bad "tag-guard no answer: rc=$rc $out"; fi
rc=0; out=$(tg 'HTTP/2.0 200 OK\r\n\r\nnot-a-sha\n' 0) || rc=$?; if [ $rc != 0 ]; then ok "refused: a 200 that does not name a commit"; else bad "tag-guard garbage: $out"; fi

# ===== ancestry via the compare API (astra-603 LA-4) =====
anc() { reset; [ -n "$1" ] && echo "$1" > "$T/fx/compare"; gh_env "$RC" ancestry $SHA 2>&1; }
for s in behind identical; do rc=0; out=$(anc $s) || rc=$?; if [ $rc = 0 ]; then ok "ancestry: '$s' is on main"; else bad "ancestry $s: $out"; fi; done
for s in ahead diverged; do rc=0; out=$(anc $s) || rc=$?; if [ $rc != 0 ]; then ok "refused: ancestry '$s' (not on main)"; else bad "ancestry $s accepted"; fi; done
rc=0; out=$(anc "") || rc=$?; if [ $rc != 0 ] && grep -qF "gh failed" <<<"$out"; then ok "refused: a gh error asking for ancestry (fails closed)"; else bad "ancestry gh error: $out"; fi

[ $fails = 0 ] && echo "release-candidate: self-test passed ($n_ok cases, none skipped)"
exit $fails
