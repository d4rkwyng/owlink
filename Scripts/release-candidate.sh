#!/bin/bash
# The release-candidate logic of .github/workflows/release.yml, as a script so
# a local self-test (Scripts/release-candidate-check.sh) runs the same code the
# workflow calls (docs/updates.md, "Release candidates").
#
# In the candidate job THIS script is origin/main's copy, fetched into a
# separate folder (the dispatched ref's own copy never judges its own commit);
# CANDIDATE_ROOT then names the checkout being judged. Elsewhere it judges the
# tree it lives in.
#
#   release-candidate.sh stamp-line STAMP_FILE
#       Prints the one-line verify_stamp for dispatch: only the keys `source`
#       needs, from a verify stamp (.git/verify-stamps/<sha>).
#   release-candidate.sh source VERSION SHA STAMP
#       Candidate job: refuses unless HEAD is SHA, VERSION is Version.swift's
#       CedricVersion.source and every MARKETING_VERSION (VERSION without any
#       -rcN), CHANGELOG.md has a "## [VERSION]" section with notes, SHA is on
#       origin/main, and STAMP (the stamp-line, whitespace around it ignored)
#       says sha=SHA, tree=<SHA's tree>, verify_kind=tag and the iOS stages ran.
#   release-candidate.sh ancestry SHA        (gh) SHA is behind or identical to main
#   release-candidate.sh tag-guard TAG SHA   (gh) no tag, or the tag is already at SHA;
#       fails closed on every answer but a clean 404 or a 200 naming SHA.
#   release-candidate.sh notes TAG OUTDIR
#       Writes OUTDIR/release-notes.md (the release body) and
#       OUTDIR/release-notes.html (the CHANGELOG section as HTML, for the
#       appcast's <description>). The workflow runs it with OUTDIR=dist.
#   release-candidate.sh stage DIST OUT VERSION SHA STAMP RUN_ID
#       Copies the four files that will ship (Owlink-V.dmg, Owlink-V.zip,
#       appcast.xml, release-notes.md) from DIST into OUT and writes
#       OUT/candidate-manifest.txt: version, commit, run id, the stamp line
#       and the sha256 of each file. OUT is what the workflow uploads.
#   release-candidate.sh attach TAG RUN_ID_OR_EMPTY OUT
#       Tag job: finds the candidate by an EXPLICIT run id (the argument, or
#       the one "candidate-run: <id>" line of the annotated tag's message,
#       never "the latest"), downloads its artifact to OUT, and refuses unless
#       the run is a successful run of release.yml on main, the artifact has
#       not expired, the tag's commit is the manifest's commit, the manifest's
#       version and run are the tag's and the run's, the folder holds exactly
#       the listed files, every sha256 matches, and the appcast is the signed
#       one-item feed for this tag (Scripts/appcast-check.py). It signs and
#       rebuilds nothing. Any doubt exits 1 with the reason. With
#       VERIFY_ONLY=true it runs the same checks, prints exactly "candidate
#       verified: run <id> commit <sha> version <v>" and exits 0.
#   release-candidate.sh verify DIR VERSION SHA RUN_ID     (attach's last step)
#   release-candidate.sh --self-test       (runs Scripts/release-candidate-check.sh)
#
# Needs gh (GH_TOKEN, GITHUB_REPOSITORY) for the gh subcommands; shasum or
# sha256sum, git, python3, and for `verify` an OpenSSL 3+.
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
ROOT=${CANDIDATE_ROOT:-$HERE}
fail() { echo "::error::candidate: $*" >&2; exit 1; }
DEFAULT_BRANCH=${DEFAULT_BRANCH:-main}
RE_HEX40='^[0-9a-f]{40}$'
RE_VERSION='^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$'
RE_STAMP='^[A-Za-z0-9_=.:-]+( [A-Za-z0-9_=.:-]+)*$'
RE_TAG='^v[0-9][0-9A-Za-z._-]*$'
RE_NUM='^[0-9]+$'

# No input may hold a line break (a value is one line, whole).
one_line() { # NAME VALUE
    if [[ $2 == *$'\n'* || $2 == *$'\r'* ]]; then fail "$1 contains a line break"; fi
}
trim() { local s=$1; s=${s#"${s%%[![:space:]]*}"}; s=${s%"${s##*[![:space:]]}"}; printf '%s' "$s"; }
base_of() { local v=$1; echo "${v%%-*}"; }
files_for() { local b; b=$(base_of "$1"); echo "Owlink-$b.dmg Owlink-$b.zip appcast.xml release-notes.md"; }
sha_of() { if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1"; else sha256sum "$1"; fi | cut -d' ' -f1; }
stamp_get() { # STAMP KEY
    printf '%s\n' "$1" | tr ' ' '\n' | sed -n "s/^$2=//p" | head -1
}

cmd_stamp_line() {
    local f=${1:?STAMP_FILE}
    [ -f "$f" ] || fail "$f is not a file"
    local line
    line=$(grep -E '^(sha|tree|verified_at|verify_kind|ios_build|ios_tests|ios_core|ios_ai|ios_tests_(OwlinkSnapshotTests|OwlinkCoreTests|OwlinkAITests))=' "$f" | tr '\n' ' ')
    trim "$line"; echo
}

cmd_source() {
    local version=${1:?VERSION} sha=${2:?SHA} stamp=${3-}
    one_line version "$version"; one_line sha "$sha"
    [[ $version =~ $RE_VERSION ]] || fail "'$version' is not a version (X.Y.Z or X.Y.Z-rcN)"
    [[ $sha =~ $RE_HEX40 ]] || fail "'$sha' is not a full lowercase 40-character commit SHA"
    stamp=$(trim "$stamp")
    one_line "the verify stamp line" "$stamp"
    local base; base=$(base_of "$version")
    cd "$ROOT"
    [ "$(git rev-parse HEAD)" = "$sha" ] || fail "the checkout is $(git rev-parse HEAD), not $sha"
    local src; src=$(sed -n 's/^ *public static let source = "\([^"]*\)".*/\1/p' Sources/CedricCore/Version.swift | head -1)
    [ "$src" = "$base" ] || fail "version $version needs Version.swift source \"$base\", but it is \"$src\" at $sha"
    local pbx=ios/Owlink.xcodeproj/project.pbxproj mv
    # Also a key for one SDK: "MARKETING_VERSION[sdk=iphoneos*]" = 1.2.3; (astra-640).
    mv=$(sed -n 's/^[[:space:]]*"\{0,1\}MARKETING_VERSION\(\[[^]]*\]\)*"\{0,1\} = "\{0,1\}\([^";]*\)"\{0,1\};.*/\2/p' "$pbx" | sort -u)
    [ "$mv" = "$base" ] || fail "version $version needs every MARKETING_VERSION in $pbx to be \"$base\"; found: $(tr '\n' ' ' <<<"$mv")"
    "$HERE/Scripts/changelog-section.sh" "$base" "$ROOT/CHANGELOG.md" >/dev/null 2>&1 || fail "CHANGELOG.md has no '## [$base]' section with notes at $sha (rename [Unreleased] in the version-bump commit first)"
    git rev-parse -q --verify refs/remotes/origin/main >/dev/null || fail "no origin/main in this checkout (fetch full history)"
    git merge-base --is-ancestor "$sha" refs/remotes/origin/main || fail "$sha is not on origin/main"
    [ -n "$stamp" ] || fail "no verify stamp fields given (run VERIFY_TAG=1 Scripts/verify.sh at $sha, then Scripts/release-candidate.sh stamp-line <stamp file>)"
    [[ $stamp =~ $RE_STAMP ]] || fail "the verify stamp line has characters outside A-Za-z0-9_=.:- and single spaces (use Scripts/release-candidate.sh stamp-line)"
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

repo() { echo "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY}"; }

cmd_ancestry() {
    local sha=${1:?SHA} r st
    [[ $sha =~ $RE_HEX40 ]] || fail "'$sha' is not a 40-character SHA"
    r=$(repo)
    st=$(gh api "repos/$r/compare/$DEFAULT_BRANCH...$sha" --jq .status) || fail "could not ask GitHub whether $sha is on $DEFAULT_BRANCH (gh failed); nothing was built"
    case "$st" in
        behind|identical) echo "ancestry ok: $sha is $st relative to $DEFAULT_BRANCH" ;;
        *) fail "$sha is '$st' relative to $DEFAULT_BRANCH, not behind or identical: it is not on $DEFAULT_BRANCH" ;;
    esac
}

# The tag may not exist yet; if it does it must be this commit. Fails closed on
# every answer but "no tag yet" (below) or a 200 naming SHA, like the published-
# release guard in the workflow. The commits endpoint is kept for an existing tag
# because it dereferences an annotated tag to its commit (a git/ref answer names
# the tag object). For a tag that does not exist it answers 422 "No commit found
# for SHA: refs/tags/<tag>", never 404 (tools-08: the guard once waited for a 404
# and so blocked every new tag), so "no tag yet" needs exactly that 422 AND a
# clean 404 from git/ref/tags/<tag>.
http_status() { printf '%s\n' "$1" | sed -n '1s/^HTTP\/[0-9.]* \([0-9][0-9][0-9]\).*/\1/p'; }
cmd_tag_guard() {
    local tag=${1:?TAG} sha=${2:?SHA} r RC=0 OUT STATUS LAST RRC=0 ROUT RSTATUS
    one_line tag "$tag"
    [[ $tag =~ $RE_TAG ]] || fail "'$tag' is not a release tag name"
    r=$(repo)
    OUT=$(gh api -i "repos/$r/commits/refs/tags/$tag" --jq .sha) || RC=$?
    STATUS=$(http_status "$OUT")
    LAST=$(printf '%s\n' "$OUT" | tail -n 1 | tr -d '\r')
    if [ "$STATUS" = 200 ] && [ "$RC" -eq 0 ] && [[ $LAST =~ $RE_HEX40 ]]; then
        [ "$LAST" = "$sha" ] || fail "$tag already exists at $LAST, not $sha. A candidate for another commit could never be attached to it."
        echo "tag $tag already at $sha"
    elif [ "$STATUS" = 422 ] && [ "$RC" -ne 0 ] && [[ $LAST == *"\"message\":\"No commit found for SHA: refs/tags/$tag\""* ]]; then
        ROUT=$(gh api -i "repos/$r/git/ref/tags/$tag" --jq .ref) || RRC=$?
        RSTATUS=$(http_status "$ROUT")
        if [ "$RSTATUS" = 404 ] && [ "$RRC" -ne 0 ]; then
            echo "no tag $tag yet"
        else
            fail "could not tell whether $tag exists (commits: no commit, HTTP 422; ref: gh exit $RRC, HTTP status '${RSTATUS:-none}'); nothing was built"
        fi
    else
        fail "could not tell whether $tag exists (gh exit $RC, HTTP status '${STATUS:-none}'); nothing was built"
    fi
}

cmd_notes() {
    local tag=${1:?TAG} out=${2:?OUTDIR}
    one_line tag "$tag"
    [[ $tag =~ $RE_TAG ]] || fail "'$tag' is not a release tag name"
    local base; base=$(base_of "${tag#v}")
    local body
    body=$("$HERE/Scripts/changelog-section.sh" "$base" "$ROOT/CHANGELOG.md") || fail "no CHANGELOG notes for $base"
    mkdir -p "$out"
    {
        echo "Owlink ${tag}: a fast, native text editor for macOS 14 Sonoma and later (universal: Intel and Apple silicon). Signed with Developer ID and notarized."
        echo
        echo "**Download: \`Owlink-${base}.dmg\`.** Open it and drag Owlink onto the Applications folder beside it, then open Owlink from Applications. (Or with Homebrew: \`brew install --cask d4rkwyng/tap/owlink\`.)"
        echo
        printf '%s\n' "$body"
        echo
        echo "\`Owlink-${base}.zip\` is the same app, for Owlink's built-in updater (Owlink › Check for Updates…); you don't need to download it. Opened from anywhere but Applications (a zip unpacked in Downloads, or the DMG itself), Owlink offers to move itself to Applications, where it can update."
    } > "$out/release-notes.md"
    printf '%s\n' "$body" | python3 "$HERE/Scripts/changelog-html.py" > "$out/release-notes.html" || fail "could not render the notes as HTML"
    echo "wrote $out/release-notes.md and $out/release-notes.html"
}

# OUT must be empty (or not exist yet): never wipe a directory that holds something.
# A directory we can't list is refused, not taken for empty: `ls -A` on one with no read
# permission printed nothing, and cp could still overwrite a file in it by name (astra-666).
# A symlink is refused before anything else (astra-681): find does not follow a symlinked start path,
# so a link to an occupied directory looked empty and cp wrote through it; a dangling link is refused too,
# never created through. The trailing slash makes find list the directory itself, never a link.
require_empty_out() {
    local out=$1 first
    [ ! -L "$out" ] || fail "$out is a symlink; give a real directory"
    mkdir -p "$out" || fail "could not create $out"
    { [ -r "$out" ] && [ -x "$out" ]; } || fail "$out is not readable and searchable, so it can't be checked as empty"
    first=$(find "$out/" -mindepth 1 -print -quit) || fail "could not list $out, so it can't be checked as empty"
    [ -z "$first" ] || fail "$out is not empty"
}

cmd_stage() {
    local dist=${1:?DIST} out=${2:?OUT} version=${3:?VERSION} sha=${4:?SHA} stamp=${5:?STAMP} run=${6:?RUN_ID}
    stamp=$(trim "$stamp")
    one_line version "$version"; one_line sha "$sha"; one_line stamp "$stamp"; one_line run "$run"
    [[ $version =~ $RE_VERSION ]] || fail "'$version' is not a version"
    [[ $sha =~ $RE_HEX40 ]] || fail "'$sha' is not a 40-character SHA"
    [[ $run =~ $RE_NUM ]] || fail "run id '$run' is not a number"
    [[ $stamp =~ $RE_STAMP ]] || fail "bad stamp line"
    require_empty_out "$out"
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

pubkey_of_repo() {
    if [ -n "${OWLINK_TEST_PUBKEY-}" ]; then echo "$OWLINK_TEST_PUBKEY"; return; fi
    sed -n 's/^OWLINK_SPARKLE_PUBLIC_KEY=\(.*\)$/\1/p' "$ROOT/Scripts/sparkle-defaults.sh" | head -1
}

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
    have=$(find "$dir" -mindepth 1 -maxdepth 1 -exec basename {} \; | grep -vxF candidate-manifest.txt | sort)
    [ "$have" = "$want" ] || fail "the artifact holds [$(tr '\n' ' ' <<<"$have")], expected [$(tr '\n' ' ' <<<"$want")]"
    for f in $want; do
        [ -f "$dir/$f" ] && [ ! -L "$dir/$f" ] || fail "$f is not a plain file"
        [ "$(sha_of "$dir/$f")" = "$(sed -n "s/^sha256 \([0-9a-f]\{64\}\)  $f\$/\1/p" "$m")" ] || fail "sha256 of $f does not match the manifest"
    done
    # The appcast is the signed one-item feed for THIS tag, signed with OUR key.
    local pub; pub=$(pubkey_of_repo)
    [ -n "$pub" ] || fail "no committed Sparkle public key (Scripts/sparkle-defaults.sh) in the checkout"
    local chk
    chk=$(python3 "$HERE/Scripts/appcast-check.py" "$dir/appcast.xml" "$version" "$pub" "$dir/Owlink-$(base_of "$version").zip" 2>&1) \
        || fail "${chk#appcast-check: }"
    echo "candidate verified: $version at $sha from run $run; every sha256 matches the manifest; appcast signed with the committed key"
}

cmd_attach() {
    local tag=${1:?TAG} run=${2-} out=${3:?OUT}
    one_line tag "$tag"; one_line "run id" "$run"
    [[ $tag =~ $RE_TAG ]] || fail "'$tag' is not a release tag name"
    local version=${tag#v} r; r=$(repo)
    # The tag's commit (an annotated tag is one object deeper than a lightweight one).
    local otype osha tagsha msg
    otype=$(gh api "repos/$r/git/ref/tags/$tag" --jq .object.type 2>/dev/null) || fail "refs/tags/$tag does not exist"
    osha=$(gh api "repos/$r/git/ref/tags/$tag" --jq .object.sha)
    [[ $osha =~ $RE_HEX40 ]] || fail "could not read the tag object"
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
    [[ $tagsha =~ $RE_HEX40 ]] || fail "could not read the tag's commit"
    # On a push, GITHUB_SHA names this tag as the commit or as the tag object; nothing else.
    if [ "${GITHUB_EVENT_NAME-}" = push ] && [ -n "${GITHUB_SHA-}" ]; then
        if [ "$GITHUB_SHA" != "$tagsha" ] && ! { [ "$otype" = tag ] && [ "$GITHUB_SHA" = "$osha" ]; }; then
            fail "the push event's SHA $GITHUB_SHA is neither the tag's commit $tagsha nor its tag object"
        fi
    fi
    if [ -z "$run" ]; then
        local n
        n=$(printf '%s\n' "$msg" | grep -c '^candidate-run:' || true)
        [ "$n" -le 1 ] || fail "tag $tag has $n 'candidate-run:' lines in its message; exactly one is allowed"
        run=$(printf '%s\n' "$msg" | sed -n 's/^candidate-run: *\([0-9][0-9]*\) *$/\1/p' | head -1)
        [ -n "$run" ] || fail "no candidate: tag $tag has no 'candidate-run: <run id>' line in its message (make the tag annotated: git tag -a $tag -m \"...\" with that line), and no run id was given"
    fi
    [[ $run =~ $RE_NUM ]] || fail "run id '$run' is not a number"
    # That run: a finished, successful candidate run of this workflow on main.
    local info st concl ev branch path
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
    require_empty_out "$out"
    gh run download "$run" --repo "$r" -n "$name" -D "$out" || fail "candidate expired: re-run candidate (or the download of $name from run $run failed)"
    if [ "${VERIFY_ONLY-}" = true ] || [ "${VERIFY_ONLY-}" = 1 ]; then
        cmd_verify "$out" "$version" "$tagsha" "$run" >/dev/null
        echo "candidate verified: run $run commit $tagsha version $version"
        exit 0
    fi
    cmd_verify "$out" "$version" "$tagsha" "$run"
    echo "attach: tag $tag at $tagsha <- candidate run $run"
}

case "${1-}" in
    stamp-line) shift; cmd_stamp_line "$@" ;;
    source) shift; cmd_source "$@" ;;
    ancestry) shift; cmd_ancestry "$@" ;;
    tag-guard) shift; cmd_tag_guard "$@" ;;
    notes) shift; cmd_notes "$@" ;;
    stage) shift; cmd_stage "$@" ;;
    attach) shift; cmd_attach "$@" ;;
    verify) shift; cmd_verify "$@" ;;
    --self-test) exec "$HERE/Scripts/release-candidate-check.sh" ;;
    *) sed -n '2,48p' "$0" >&2; exit 2 ;;
esac
