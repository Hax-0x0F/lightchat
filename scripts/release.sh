#!/bin/sh
# Cut a release through a pull request (main takes no direct pushes), in four steps:
#   scripts/release.sh prepare   # on main: branch release/vX.Y.Z, the new version and a CHANGELOG draft
#   (a person edits CHANGELOG.md)
#   scripts/release.sh finish    # checks and the commit chore(release): X.Y.Z
#   scripts/release.sh publish   # push the branch and open the pull request
#   (the pull request is merged by squash or rebase)
#   scripts/release.sh tag       # tag vX.Y.Z on the merged commit, push the tag, create the release
# Only the user runs publish and tag, or asks for it.
set -eu
cd "$(dirname "$0")/.."

cliff() {
    if command -v git-cliff >/dev/null 2>&1; then git-cliff "$@"; else uvx --quiet git-cliff@2.14.2 "$@"; fi
}
die() { echo "release: $*" >&2; exit 1; }
tagged() { git rev-parse -q --verify "refs/tags/v$1" >/dev/null; }
drafted() { grep -q "^## \[$1\]" CHANGELOG.md; }
clean() { [ -z "$(git status --porcelain)" ]; }
fetch() { git fetch --quiet --tags origin || die "git fetch failed"; }
on_release_branch() {
    version=$(cat VERSION)
    branch=release/v$version
    [ "$(git branch --show-current)" = "$branch" ] || die "run on $branch (VERSION holds $version)"
}
# The CHANGELOG.md section of $version, from stdin.
notes() {
    awk -v head="## [$version]" '
        index($0, head) == 1 { on = 1; next }
        on && /^## \[/ { exit }
        on { print }
    '
}
# The commit that the merge of $branch put on main; empty while the pull request is not merged.
merged_commit() {
    gh pr list --head "$branch" --base main --state merged --json mergeCommit --jq '.[0].mergeCommit.oid // empty'
}

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT

case "${1:-}" in
prepare)
    current=$(git branch --show-current)
    if [ "$current" != main ]; then
        version=$(cat VERSION)
        if [ "$current" = "release/v$version" ] && drafted "$version"; then
            echo "Version $version is already drafted. Edit CHANGELOG.md, then run: scripts/release.sh finish"
            exit 0
        fi
        die "run on main"
    fi
    clean || die "the working tree is not clean"
    fetch
    [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || die "main differs from origin/main: update it first"
    last=$(cat VERSION)
    if drafted "$last" && ! tagged "$last"; then die "$last is on main without a tag: run scripts/release.sh tag"; fi
    next=$(cliff --bumped-version 2>/dev/null) || die "git-cliff failed"
    version=${next#v}
    ! tagged "$version" || die "nothing to release since v$version"
    branch=release/v$version
    ! git rev-parse -q --verify "refs/heads/$branch" >/dev/null ||
        die "branch $branch exists: switch to it to continue, or delete it to start again"
    ! git ls-remote --exit-code --heads origin "$branch" >/dev/null 2>&1 ||
        die "$branch exists on origin: switch to it to continue, or delete it there to start again"
    cliff --unreleased --tag "v$version" --strip all > "$tmp"
    git switch --quiet -c "$branch"
    scripts/release-bump.sh "$version"
    printf '%s\n' "$version" > VERSION
    # Insert the draft above the newest release section, below the header.
    awk -v draft="$tmp" '
        !done && /^## \[/ { while ((getline l < draft) > 0) print l; print ""; done = 1 }
        { print }
        END { if (!done) { print ""; while ((getline l < draft) > 0) print l } }
    ' CHANGELOG.md > CHANGELOG.md.new
    mv CHANGELOG.md.new CHANGELOG.md
    echo "Version $version drafted on $branch. Edit CHANGELOG.md, then run: scripts/release.sh finish"
    ;;
finish)
    on_release_branch
    drafted "$version" || die "CHANGELOG.md has no section for $version"
    ! tagged "$version" || die "tag v$version exists"
    if clean && [ "$(git log -1 --format=%s)" = "chore(release): $version" ]; then
        echo "Already committed. Publish with: scripts/release.sh publish"
        exit 0
    fi
    scripts/check.sh
    git add -A
    git commit -m "chore(release): $version"
    echo "Committed $version. Publish with: scripts/release.sh publish"
    ;;
publish)
    on_release_branch
    clean || die "the working tree is not clean: run scripts/release.sh finish"
    fetch
    # Before the push: a merged branch that the host deleted must not come back.
    merged=$(merged_commit)
    if [ -n "$merged" ]; then
        echo "The pull request is merged. Tag with: scripts/release.sh tag"
        exit 0
    fi
    git log --format=%s origin/main..HEAD | grep -qxF "chore(release): $version" ||
        die "no commit chore(release): $version on $branch: run scripts/release.sh finish"
    git push --quiet -u origin "$branch"
    open=$(gh pr list --head "$branch" --base main --state open --json url --jq '.[0].url // empty')
    if [ -n "$open" ]; then
        echo "The pull request is open: $open"
    else
        {
            notes < CHANGELOG.md
            echo
            echo "After the merge, \`scripts/release.sh tag\` puts v$version on the merged commit."
        } > "$tmp"
        gh pr create --base main --head "$branch" --title "chore(release): $version" --body-file "$tmp"
    fi
    echo "After the merge (squash or rebase), run: scripts/release.sh tag"
    ;;
tag)
    version=$(cat VERSION)
    branch=release/v$version
    fetch
    on_main=$(git show origin/main:VERSION)
    [ "$on_main" = "$version" ] ||
        die "origin/main holds $on_main, not $version: merge the release pull request first, or update this checkout"
    # Not the tip of origin/main: later merges do not belong to this release.
    commit=$(merged_commit)
    [ -n "$commit" ] || die "no merged pull request from $branch into main"
    git merge-base --is-ancestor "$commit" origin/main || die "the merged commit $commit is not on origin/main"
    [ "$(git show "$commit:VERSION")" = "$version" ] || die "VERSION at the merged commit $commit is not $version"
    if tagged "$version"; then
        [ "$(git rev-parse "v$version^{commit}")" = "$commit" ] || die "tag v$version is not on the merged commit $commit"
    else
        git tag -a "v$version" -m "v$version" "$commit"
    fi
    git push --quiet origin "refs/tags/v$version"
    if gh release view "v$version" >/dev/null 2>&1; then
        echo "v$version is already released"
        exit 0
    fi
    git show "$commit:CHANGELOG.md" | notes > "$tmp"
    gh release create "v$version" --verify-tag --title "v$version" --notes-file "$tmp"
    echo "Released v$version on $commit"
    ;;
*)
    sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
    ;;
esac
