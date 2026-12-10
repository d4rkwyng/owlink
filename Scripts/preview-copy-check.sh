#!/bin/bash
# Scripts/preview-copy-check.sh: checks Scripts/copy-preview.sh, which
# Scripts/bundle-app.sh uses to put Resources/Preview into the app (astra-453).
# In a throwaway repo: only git-tracked files are copied (a git-ignored .env and an
# untracked stray are not); a release (--require-clean) copy FAILS when a stray
# ignored file, an untracked file or an uncommitted edit is present, and passes when
# clean; and bundle-app.sh really goes through copy-preview.sh.
#
# OWLINK_SCRIPTS_ROOT=<dir> points the check at another checkout.
# PREVIEW_COPY_SCRIPT=<file> uses another copy script (to show the old ditto failing).
set -u
# astra-638: this test runs git on scratch repos; an exported GIT_DIR / GIT_WORK_TREE (a git hook, or a caller) would
# make those git commands act on the caller's repo instead. Scripts/verify-git-env-check.sh holds this to account.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR
here="$(cd "$(dirname "$0")" && pwd)"
ROOT="${OWLINK_SCRIPTS_ROOT:-$(cd "$here/.." && pwd)}"
tmp="$(mktemp -d)" && [ -n "$tmp" ] && [ -d "$tmp" ] || { echo "FAIL mktemp -d failed"; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fails=0
want() { if [ "$3" = "$2" ]; then echo "ok   $1 (exit $3)"; else echo "FAIL $1 (exit $3, want $2)"; fails=$((fails+1)); fi; }
t="$tmp/repo"; mkdir -p "$t/Scripts" "$t/Resources/Preview/katex" "$t/Resources/Preview/mermaid" || exit 1
cp "${PREVIEW_COPY_SCRIPT:-$ROOT/Scripts/copy-preview.sh}" "$t/Scripts/copy-preview.sh" || { echo "FAIL no copy-preview.sh"; exit 1; }
cd "$t" && git init -q && git config user.email t@t && git config user.name t || exit 1
echo css > Resources/Preview/katex/katex.css; echo js > Resources/Preview/mermaid/mermaid.js; echo rich > Resources/Preview/owlink-rich.js
printf '.env\n' > .gitignore
git add -A && git commit -q -m base
echo SECRET=1 > Resources/Preview/.env; echo scratch > Resources/Preview/katex/notes.txt
run() { rm -rf "$tmp/out"; bash Scripts/copy-preview.sh "$tmp/out" "$@" >/dev/null 2>&1; }
run; want "dev copy succeeds" 0 $?
[ -f "$tmp/out/katex/katex.css" ] && [ -f "$tmp/out/mermaid/mermaid.js" ] && [ -f "$tmp/out/owlink-rich.js" ]; want "tracked files are copied" 0 $?
[ ! -e "$tmp/out/.env" ]; want "astra-453: the git-ignored .env is not copied" 0 $?
[ ! -e "$tmp/out/katex/notes.txt" ]; want "astra-453: an untracked file is not copied" 0 $?
run --require-clean; want "astra-453: release copy FAILS with a stray ignored or untracked file present" 1 $?
rm -f Resources/Preview/.env Resources/Preview/katex/notes.txt
run --require-clean; want "release copy of a clean folder succeeds" 0 $?
echo edited >> Resources/Preview/owlink-rich.js
run --require-clean; want "astra-453: release copy FAILS with an uncommitted edit to a tracked asset" 1 $?
git checkout -q -- Resources/Preview/owlink-rich.js
rm Resources/Preview/mermaid/mermaid.js
run; want "a tracked file missing from the work tree FAILS (no half copy)" 1 $?
git checkout -q -- Resources/Preview/mermaid/mermaid.js
printf 'garbage\n' > .git/index
run; want "git ls-files failing (corrupt index) FAILS" 1 $?
# bundle-app.sh must really use it (no bare ditto of the whole folder).
grep -q 'Scripts/copy-preview.sh' "$ROOT/Scripts/bundle-app.sh" && ! grep -qE '^[[:space:]]*ditto[[:space:]]+Resources/Preview' "$ROOT/Scripts/bundle-app.sh"; want "bundle-app.sh copies the preview through copy-preview.sh" 0 $?
grep -q 'copy-preview.sh .*--require-clean' "$ROOT/Scripts/bundle-app.sh"; want "bundle-app.sh --release passes --require-clean" 0 $?
[ "$fails" = 0 ] && echo "preview-copy-check: all ok" || echo "preview-copy-check: $fails FAILED"
exit "$fails"
