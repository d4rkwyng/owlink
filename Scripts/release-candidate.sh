#!/bin/bash
# The release-candidate logic of .github/workflows/release.yml, as a script so
# a local self-test runs the same code the workflow calls (docs/updates.md,
# "Release candidates").
#
#   release-candidate.sh source VERSION SHA STAMP
#       Candidate job, in a full checkout at SHA: refuses unless HEAD is SHA,
#       VERSION is Version.swift's CedricVersion.source and every
#       MARKETING_VERSION in the iOS project (VERSION without any -rcN),
#       CHANGELOG.md has a "## [VERSION]" section with notes, SHA is on
#       origin/main, and STAMP (the key fields of the local VERIFY_TAG=1
#       verify stamp for SHA, one line of key=value words) says sha=SHA,
#       tree=<SHA's tree>, verify_kind=tag and the iOS stages ran.
#   release-candidate.sh stage DIST OUT VERSION SHA STAMP RUN_ID
#       Copies the four files that will ship (Owlink-V.dmg, Owlink-V.zip,
#       appcast.xml, release-notes.md) from DIST into OUT and writes
#       OUT/candidate-manifest.txt: version, commit, run id, the stamp line
#       and the sha256 of each file. OUT is what the workflow uploads.
#   release-candidate.sh attach TAG RUN_ID_OR_EMPTY OUT
#       Tag job: finds the candidate by an EXPLICIT run id (the argument, or
#       the "candidate-run: <id>" line of the annotated tag's message, never
#       "the latest"), downloads its artifact to OUT, and refuses unless the
#       run is a successful run of release.yml on main, the artifact has not
#       expired, the tag's commit is the manifest's commit, the manifest's
#       version and run are the tag's and the run's, the folder holds exactly
#       the listed files, and every sha256 matches. It signs nothing and
#       rebuilds nothing. Any doubt exits 1 with the reason; OUT then holds
#       nothing to attach. With VERIFY_ONLY=true it runs the same checks, prints
#       exactly "candidate verified: run <id> commit <sha> version <v>" and
#       exits 0 (the workflow then skips every release write).
#   release-candidate.sh verify DIR VERSION SHA RUN_ID     (attach's last step)
#   release-candidate.sh --self-test
#
# Needs gh (GH_TOKEN, GITHUB_REPOSITORY) for `attach`; shasum, git, xmllint.
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
fail() { echo "::error::candidate: $*" >&2; exit 1; }
DEFAULT_BRANCH=${DEFAULT_BRANCH:-main}
HEX40='^[0-9a-f]{40}$'

base_of() { local v=$1; echo "${v%%-*}"; }
valid_version() { grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$' <<<"$1"; }
files_for() { local b; b=$(base_of "$1"); echo "Owlink-$b.dmg Owlink-$b.zip appcast.xml release-notes.md"; }
sha_of() { if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1"; else sha256sum "$1"; fi | cut -d' ' -f1; }
stamp_ok_chars() { grep -Eq '^[A-Za-z0-9_=.:-]+( [A-Za-z0-9_=.:-]+)*$' <<<"$1"; }
stamp_get() { # STAMP KEY
    printf '%s\n' "$1" | tr ' ' '\n' | sed -n "s/^$2=//p" | head -1
}

cmd_source() {
    local version=${1:?VERSION} sha=${2:?SHA} stamp=${3-}
    valid_version "$version" || fail "'$version' is not a version (X.Y.Z or X.Y.Z-rcN)"
    grep -Eq "$HEX40" <<<"$sha" || fail "'$sha' is not a full lowercase 40-character commit SHA"
    local base; base=$(base_of "$version")
    cd "$HERE"
    [ "$(git rev-parse HEAD)" = "$sha" ] || fail "the checkout is $(git rev-parse HEAD), not $sha"
    local src; src=$(sed -n 's/^ *public static let source = "\([^"]*\)".*/\1/p' Sources/CedricCore/Version.swift | head -1)
    [ "$src" = "$base" ] || fail "version $version needs Version.swift source \"$base\", but it is \"$src\" at $sha"
    local pbx=ios/Owlink.xcodeproj/project.pbxproj mv
    mv=$(sed -n 's/^[[:space:]]*MARKETING_VERSION = "\{0,1\}\([^";]*\)"\{0,1\};.*/\1/p' "$pbx" | sort -u)
    [ "$mv" = "$base" ] || fail "version $version needs every MARKETING_VERSION in $pbx to be \"$base\"; found: $(tr '\n' ' ' <<<"$mv")"
    Scripts/changelog-section.sh "$base" >/dev/null 2>&1 || fail "CHANGELOG.md has no '## [$base]' section with notes at $sha (rename [Unreleased] in the version-bump commit first)"
    git rev-parse -q --verify refs/remotes/origin/main >/dev/null || fail "no origin/main in this checkout (fetch full history)"
    git merge-base --is-ancestor "$sha" refs/remotes/origin/main || fail "$sha is not on origin/main"
    [ -n "$stamp" ] || fail "no verify stamp fields given (run VERIFY_TAG=1 Scripts/verify.sh at $sha first; see docs/updates.md)"
    stamp_ok_chars "$stamp" || fail "the verify stamp line has characters outside A-Za-z0-9_=.:- and spaces"
    local tree; tree=$(git rev-parse "$sha^{tree}")
    [ "$(stamp_get "$stamp" sha)" = "$sha" ] || fail "the verify stamp is for another commit (sha= must be $sha)"
    [ "$(stamp_get "$stamp" tree)" = "$tree" ] || fail "the verify stamp's tree is not $tree"
    [ "$(stamp_get "$stamp" verify_kind)" = tag ] || fail "the verify stamp is not a VERIFY_TAG=1 stamp (verify_kind=tag)"
    local k
    for k in ios_build ios_tests ios_core ios_ai; do
        [ "$(stamp_get "$stamp" $k)" = ran ] || fail "the verify stamp has $k!=ran"
    done
    echo "candidate source ok: $version at $sha (Version.swift, MARKETING_VERSION, CHANGELOG, origin/main, VERIFY_TAG stamp)"
}

cmd_stage() {
    local dist=${1:?DIST} out=${2:?OUT} version=${3:?VERSION} sha=${4:?SHA} stamp=${5:?STAMP} run=${6:?RUN_ID}
    valid_version "$version" || fail "'$version' is not a version"
    grep -Eq "$HEX40" <<<"$sha" || fail "'$sha' is not a 40-character SHA"
    grep -Eq '^[0-9]+$' <<<"$run" || fail "run id '$run' is not a number"
    stamp_ok_chars "$stamp" || fail "bad stamp line"
    mkdir -p "$out"
    [ -z "$(ls -A "$out")" ] || fail "$out is not empty"
    local f
    for f in $(files_for "$version"); do
        [ -f "$dist/$f" ] || fail "$dist/$f is missing"
        cp "$dist/$f" "$out/$f"
    done
    {
        echo "owlink-candidate-manifest 1"
        echo "version=$version"
        echo "tag=v$version"
        echo "commit=$sha"
        echo "run=$run"
        echo "stamp=$stamp"
        for f in $(files_for "$version"); do echo "sha256 $(sha_of "$out/$f")  $f"; done
    } > "$out/candidate-manifest.txt"
    echo "staged candidate $version ($sha) in $out"
    cat "$out/candidate-manifest.txt"
}

mval() { sed -n "s/^$2=//p" "$1" | head -1; }

cmd_verify() {
    local dir=${1:?DIR} version=${2:?VERSION} sha=${3:?SHA} run=${4:?RUN_ID}
    local m="$dir/candidate-manifest.txt"
    [ -f "$m" ] || fail "no candidate-manifest.txt in the artifact"
    [ "$(head -1 "$m")" = "owlink-candidate-manifest 1" ] || fail "the manifest is not a version 1 candidate manifest"
    [ "$(mval "$m" version)" = "$version" ] || fail "the candidate is for version '$(mval "$m" version)', not $version"
    [ "$(mval "$m" tag)" = "v$version" ] || fail "the manifest's tag is not v$version"
    [ "$(mval "$m" commit)" = "$sha" ] || fail "the candidate was built from $(mval "$m" commit), but the tag is at $sha: not the same commit"
    [ "$(mval "$m" run)" = "$run" ] || fail "the manifest says run $(mval "$m" run), not run $run"
    [ -n "$(mval "$m" stamp)" ] || fail "the manifest has no verify stamp line"
    local want have f listed
    want=$(files_for "$version" | tr ' ' '\n' | sort)
    listed=$(sed -n 's/^sha256 [0-9a-f]\{64\}  //p' "$m" | sort)
    [ "$listed" = "$want" ] || fail "the manifest lists [$(tr '\n' ' ' <<<"$listed")], expected [$(tr '\n' ' ' <<<"$want")]"
    have=$(find "$dir" -mindepth 1 -maxdepth 1 -exec basename {} \; | grep -vx candidate-manifest.txt | sort)
    [ "$have" = "$want" ] || fail "the artifact holds [$(tr '\n' ' ' <<<"$have")], expected [$(tr '\n' ' ' <<<"$want")]"
    for f in $want; do
        [ -f "$dir/$f" ] && [ ! -L "$dir/$f" ] || fail "$f is not a plain file"
        [ "$(sha_of "$dir/$f")" = "$(sed -n "s/^sha256 \([0-9a-f]\{64\}\)  $f\$/\1/p" "$m")" ] || fail "sha256 of $f does not match the manifest"
    done
    # The appcast must be the one signed for THIS tag: its enclosure and notes link.
    grep -qF "/releases/download/v$version/Owlink-$(base_of "$version").zip" "$dir/appcast.xml" || fail "appcast.xml's enclosure does not point at v$version"
    grep -qF "/releases/tag/v$version<" "$dir/appcast.xml" || fail "appcast.xml has no release-notes link for v$version"
    echo "candidate verified: $version at $sha from run $run; every sha256 matches the manifest"
}

repo() { echo "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY}"; }

cmd_attach() {
    local tag=${1:?TAG} run=${2-} out=${3:?OUT}
    grep -Eq '^v[0-9][0-9A-Za-z._-]*$' <<<"$tag" || fail "'$tag' is not a release tag name"
    local version=${tag#v} r; r=$(repo)
    # The tag's commit (an annotated tag is one object deeper than a lightweight one).
    local otype osha tagsha msg
    otype=$(gh api "repos/$r/git/ref/tags/$tag" --jq .object.type 2>/dev/null) || fail "refs/tags/$tag does not exist"
    osha=$(gh api "repos/$r/git/ref/tags/$tag" --jq .object.sha)
    msg=""
    if [ "$otype" = tag ]; then
        msg=$(gh api "repos/$r/git/tags/$osha" --jq .message)
        [ "$(gh api "repos/$r/git/tags/$osha" --jq .object.type)" = commit ] || fail "tag $tag does not point at a commit"
        tagsha=$(gh api "repos/$r/git/tags/$osha" --jq .object.sha)
    elif [ "$otype" = commit ]; then
        tagsha=$osha
    else
        fail "tag $tag points at a $otype, not a commit"
    fi
    grep -Eq "$HEX40" <<<"$tagsha" || fail "could not read the tag's commit"
    if [ -n "${GITHUB_EVENT_NAME-}" ] && [ "$GITHUB_EVENT_NAME" = push ] && [ -n "${GITHUB_SHA-}" ] && [ "$GITHUB_SHA" != "$tagsha" ]; then
        fail "the push event's commit $GITHUB_SHA is not the tag's commit $tagsha"
    fi
    if [ -z "$run" ]; then
        run=$(printf '%s\n' "$msg" | sed -n 's/^candidate-run: *\([0-9][0-9]*\) *$/\1/p' | head -1)
        [ -n "$run" ] || fail "no candidate: tag $tag has no 'candidate-run: <run id>' line in its message (make the tag annotated: git tag -a $tag -m \"...\" with that line), and no run id was given"
    fi
    grep -Eq '^[0-9]+$' <<<"$run" || fail "run id '$run' is not a number"
    # That run: a finished, successful candidate run of this workflow on main.
    local info
    info=$(gh api "repos/$r/actions/runs/$run" --jq '[.status, .conclusion, .event, .head_branch, .path] | join(" ")' 2>/dev/null) \
        || fail "no candidate: run $run does not exist"
    read -r st concl ev branch path <<<"$info"
    [ "${st-}" = completed ] && [ "${concl-}" = success ] || fail "no candidate: run $run is ${st:-?}/${concl:-?}, not completed/success"
    [ "${ev-}" = workflow_dispatch ] || fail "run $run is a ${ev:-?} run, not a candidate (workflow_dispatch)"
    [ "${branch-}" = "$DEFAULT_BRANCH" ] || fail "run $run ran from branch '${branch:-?}', not $DEFAULT_BRANCH"
    case "${path-}" in .github/workflows/release.yml|.github/workflows/release.yml@*) ;; *) fail "run $run is not a run of release.yml (${path:-?})" ;; esac
    local name="candidate-$version" art expired
    art=$(gh api "repos/$r/actions/runs/$run/artifacts" --jq ".artifacts[] | select(.name==\"$name\") | \"\\(.id) \\(.expired)\"" | head -1)
    [ -n "$art" ] || fail "no candidate: run $run has no artifact named $name"
    expired=${art##* }
    [ "$expired" = false ] || fail "candidate expired: re-run candidate (run $run's artifact $name is past its retention; dispatch a candidate for the same commit again, then re-run with the new run id)"
    rm -rf "$out"; mkdir -p "$out"
    gh run download "$run" --repo "$r" -n "$name" -D "$out" || fail "candidate expired: re-run candidate (or the download of $name from run $run failed)"
    # VERIFY_ONLY=true (the workflow's verify_only input): check everything,
    # say so, and stop. This script never writes to a release in either mode;
    # the workflow skips its summary and upload steps in this mode.
    if [ "${VERIFY_ONLY-}" = true ] || [ "${VERIFY_ONLY-}" = 1 ]; then
        cmd_verify "$out" "$version" "$tagsha" "$run" >/dev/null
        echo "candidate verified: run $run commit $tagsha version $version"
        exit 0
    fi
    cmd_verify "$out" "$version" "$tagsha" "$run"
    echo "attach: tag $tag at $tagsha <- candidate run $run"
}

# ---------------------------------------------------------------------------
self_test() {
    T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
    local fails=0 self="$HERE/Scripts/release-candidate.sh"
    ok() { echo "ok: $*"; }
    bad() { echo "FAIL: $*" >&2; fails=1; }
    local V=9.9.9 SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa OTHER=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb RUN=424242
    local STAMP="sha=$SHA tree=cccccccccccccccccccccccccccccccccccccccc verify_kind=tag ios_build=ran ios_tests=ran ios_core=ran ios_ai=ran"
    mkdir -p "$T/dist" "$T/bin" "$T/fx"
    echo dmg > "$T/dist/Owlink-$V.dmg"; echo zip > "$T/dist/Owlink-$V.zip"; echo notes > "$T/dist/release-notes.md"
    printf '<item><enclosure url="https://github.com/o/r/releases/download/v%s/Owlink-%s.zip"/><sparkle:releaseNotesLink>https://github.com/o/r/releases/tag/v%s</sparkle:releaseNotesLink></item>\n' $V $V $V > "$T/dist/appcast.xml"
    ( "$self" stage "$T/dist" "$T/good" $V $SHA "$STAMP" $RUN >/dev/null ) || bad "stage failed"
    # A stub gh whose answers come from files in $T/fx (one file per answer).
    cat > "$T/bin/gh" <<'GH'
#!/bin/bash
fx=$FX
echo "$*" >> "$FX/../calls"
case "$*" in
  "api -i repos/o/r/releases/tags/v9.9.9 "*) printf 'HTTP/2.0 200 OK\r\n\r\ndraft=false\n' ;;
  "api repos/o/r/git/ref/tags/v9.9.9 --jq .object.type") [ -f $fx/reftype ] && cat $fx/reftype || exit 1 ;;
  "api repos/o/r/git/ref/tags/v9.9.9 --jq .object.sha") cat $fx/refsha ;;
  "api repos/o/r/git/tags/tagobj --jq .message") cat $fx/message ;;
  "api repos/o/r/git/tags/tagobj --jq .object.type") echo commit ;;
  "api repos/o/r/git/tags/tagobj --jq .object.sha") cat $fx/tagcommit ;;
  "api repos/o/r/actions/runs/"*"/artifacts --jq "*) [ -f $fx/artifact ] && cat $fx/artifact || true ;;
  "api repos/o/r/actions/runs/"*" --jq "*) [ -f $fx/run ] && cat $fx/run || exit 1 ;;
  "run download "*) cp -R "$FX/artifactdir/." "${@: -1}" ;;
  *) echo "stub gh: unexpected call: $*" >&2; exit 97 ;;
esac
GH
    chmod +x "$T/bin/gh"
    reset() {
        rm -rf "$T/fx" "$T/calls"; mkdir -p "$T/fx"; : > "$T/calls"; cp -R "$T/good" "$T/fx/artifactdir"
        echo tag > "$T/fx/reftype"; echo tagobj > "$T/fx/refsha"; echo $SHA > "$T/fx/tagcommit"
        printf 'Owlink %s\n\ncandidate-run: %s\n' $V $RUN > "$T/fx/message"
        echo "completed success workflow_dispatch main .github/workflows/release.yml" > "$T/fx/run"
        echo "7 false" > "$T/fx/artifact"
    }
    attach() { PATH="$T/bin:$PATH" FX="$T/fx" GITHUB_REPOSITORY=o/r GITHUB_EVENT_NAME=push GITHUB_SHA=${GSHA:-$SHA} "$self" attach v$V "${1-}" "$T/out" 2>&1; }
    expect_ref() { # name, want-substring, extra args
        local name=$1 want=$2; shift 2
        local out rc=0; out=$(attach "$@") || rc=$?
        if [ $rc != 0 ] && grep -qF "$want" <<<"$out"; then ok "refused: $name"; else bad "$name: rc=$rc, wanted [$want], got: $out"; fi
    }
    # A release write is any gh release command or gh api with a write flag.
    no_writes() { ! grep -Eq '(^| )(release|--method|-X|-f|-F|--field|--input)( |$)|api .*/releases' "$T/calls"; }
    local out rc=0
    reset; out=$(VERIFY_ONLY=true attach $RUN) || rc=$?
    if [ $rc = 0 ] && [ "$(tail -1 <<<"$out")" = "candidate verified: run $RUN commit $SHA version $V" ] && [ "$(wc -l <<<"$out" | tr -d ' ')" = 1 ] && [ -s "$T/calls" ] && no_writes; then
        ok "verify_only: a matching candidate prints the verified line, exits 0, and no gh write was attempted ($(wc -l < "$T/calls" | tr -d ' ') gh calls, all reads)"
    else bad "verify_only matching: rc=$rc out=[$out] calls=[$(cat "$T/calls")]"; fi
    # The dry run against a tag whose release is already PUBLISHED: the stub
    # would answer draft=false to the guard's call, but verify_only must reach
    # the verified line without ever asking, and without any write.
    reset; touch "$T/fx/published"; rc=0; out=$(VERIFY_ONLY=true attach $RUN) || rc=$?
    if [ $rc = 0 ] && [ "$(tail -1 <<<"$out")" = "candidate verified: run $RUN commit $SHA version $V" ] && no_writes && ! grep -q "releases/tags" "$T/calls"; then
        ok "verify_only: a tag whose release is already published still reaches the verified line; no release call, no write"
    else bad "verify_only against a published tag: rc=$rc out=[$out] calls=[$(cat "$T/calls")]"; fi
    reset; rc=0; out=$(VERIFY_ONLY=true attach 999) || rc=$?
    if [ $rc != 0 ] && ! grep -q "candidate verified" <<<"$out" && no_writes; then
        ok "verify_only: a wrong run id is refused, no verified line, no gh write attempted"
    else bad "verify_only wrong run id: rc=$rc out=[$out]"; fi
    reset; echo "7 true" > "$T/fx/artifact"; rc=0; out=$(VERIFY_ONLY=true attach) || rc=$?
    if [ $rc != 0 ] && grep -qF "candidate expired: re-run candidate" <<<"$out" && no_writes; then ok "verify_only: an expired candidate is refused, no gh write attempted"; else bad "verify_only expired: $out"; fi
    reset; rc=0; out=$(attach) || rc=$?
    if [ $rc = 0 ]; then ok "a matching candidate is accepted (run id from the tag message)"; else bad "good candidate refused: $out"; fi
    reset; rc=0; out=$(attach $RUN) || rc=$?
    if [ $rc = 0 ]; then ok "a matching candidate is accepted (explicit run id)"; else bad "good candidate with explicit id refused: $out"; fi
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
    reset; echo commit > "$T/fx/reftype"; echo $OTHER > "$T/fx/refsha"; rc=0; out=$(GSHA=$OTHER attach) || rc=$?
    if [ $rc != 0 ] && grep -qF "no candidate" <<<"$out"; then ok "refused: a lightweight tag with no run id"; else bad "lightweight tag: $out"; fi
    reset; GSHA=$OTHER expect_ref "a push event commit that is not the tag's" "push event's commit"
    reset; rm -f "$T/fx/reftype"; expect_ref "a tag that does not exist" "does not exist"
    # The manifest's own checks.
    reset; sed 's/^version=.*/version=1.0.0/' "$T/good/candidate-manifest.txt" > "$T/fx/artifactdir/candidate-manifest.txt"; expect_ref "a manifest for another version" "not $V"
    reset; grep -v '^sha256 .*release-notes.md' "$T/good/candidate-manifest.txt" > "$T/fx/artifactdir/candidate-manifest.txt"; expect_ref "a manifest that omits a file" "the manifest lists"
    [ $fails = 0 ] && echo "release-candidate: self-test passed"
    return $fails
}

case "${1-}" in
    source) shift; cmd_source "$@" ;;
    stage) shift; cmd_stage "$@" ;;
    attach) shift; cmd_attach "$@" ;;
    verify) shift; cmd_verify "$@" ;;
    --self-test) self_test ;;
    *) sed -n '2,38p' "$0" >&2; exit 2 ;;
esac
