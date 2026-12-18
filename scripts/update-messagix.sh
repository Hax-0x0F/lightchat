#!/bin/sh
# Move core/ to the latest mautrix-meta release (ADR 0006).
#
#   scripts/update-messagix.sh            update the working tree and run the core checks
#   scripts/update-messagix.sh --pr       the same, then commit to a branch, push it and open a
#                                         Gitea pull request (CI; needs GITEA_TOKEN,
#                                         GITHUB_SERVER_URL and GITHUB_REPOSITORY)
#
# Exits 0 without changes when core/ already uses the latest release, or when the branch for
# that release already exists on origin. A failing check still opens the pull request, marked
# as failing, so a broken update is seen instead of retried silently every day.
set -eu

module=go.mau.fi/mautrix-meta
upstream=https://github.com/mautrix/meta
root=$(cd "$(dirname "$0")/.." && pwd)
mode=${1:-}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

cd "$root/core"
current=$(go list -m -f '{{.Version}}' "$module")
latest=$(go list -m -versions "$module" | tr ' ' '\n' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | tail -n 1)
if [ "$current" = "$latest" ]; then
	echo "core/ already uses $module $latest"
	exit 0
fi
branch="deps/mautrix-meta-$latest"
if [ "$mode" = "--pr" ] && git ls-remote --exit-code --heads origin "$branch" >/dev/null 2>&1; then
	echo "$branch already exists on origin; its pull request is pending"
	exit 0
fi
echo "Updating $module $current -> $latest"

go get "$module@$latest"

# Go applies replace directives only in the main module: copy upstream's
# (docs/findings/messagix.md#a-module-that-imports-mautrix-meta-must-copy-its-replace-directives).
upstream_gomod=$(go mod download -json "$module@$latest" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["GoMod"])')
for old in $(go mod edit -json | python3 -I -c 'import json,sys; [print(r["Old"]["Path"]) for r in json.load(sys.stdin).get("Replace") or []]'); do
	go mod edit -dropreplace="$old"
done
for rep in $(go mod edit -json "$upstream_gomod" | python3 -I -c '
import json, sys
for r in json.load(sys.stdin).get("Replace") or []:
    old = r["Old"]["Path"] + ("@" + r["Old"]["Version"] if r["Old"].get("Version") else "")
    new = r["New"]["Path"] + ("@" + r["New"]["Version"] if r["New"].get("Version") else "")
    print(old + "=" + new)'); do
	go mod edit -replace="$rep"
done
go mod tidy

# Upstream commits between the two versions that touch messagix. A pseudo-version
# ends in the commit hash; a release is its own tag.
rev() { case "$1" in *-*) echo "${1##*-}" ;; *) echo "$1" ;; esac; }
git clone --quiet --bare --filter=blob:none "$upstream" "$work/upstream.git"
changes=$(git -C "$work/upstream.git" log --no-merges --format='- %h %s' "$(rev "$current")..$(rev "$latest")" -- pkg/messagix)
count=$(printf '%s\n' "$changes" | grep -c '^- ' || true)

status=passed
if ! { go vet ./... && go test ./... && go build -o /dev/null ./...; } >"$work/checks.log" 2>&1; then
	status=failed
fi
cat "$work/checks.log"
echo "Checks: $status"

if [ "$mode" != "--pr" ]; then
	[ "$status" = passed ]
	exit
fi

title="build(deps): update mautrix-meta to $latest"
[ "$status" = passed ] || title="$title (checks fail)"
{
	echo "Updates \`$module\` from \`$current\` to \`$latest\` and copies its replace directives."
	echo
	echo "Core checks (\`go vet\`, \`go test\`, \`go build\`): **$status**. Passing checks do not show that the"
	echo "protocol still works: run \`scripts/spike.sh run\` before merging."
	echo
	echo "## $count upstream commits touching pkg/messagix"
	echo
	printf '%s\n' "$changes"
	if [ "$status" = failed ]; then
		echo
		echo "## Check output"
		echo
		echo '```text'
		tail -n 60 "$work/checks.log"
		echo '```'
	fi
} >"$work/body.md"

cd "$root"
git switch --quiet -c "$branch"
git add core/go.mod core/go.sum
git -c user.name="lightchat updates" -c user.email="updates@invalid" commit --quiet -m "build(deps): update mautrix-meta to $latest"
git push --quiet origin "$branch"
python3 -I -c '
import json, sys
print(json.dumps({"title": sys.argv[1], "head": sys.argv[2], "base": "main", "body": open(sys.argv[3]).read()}))' \
	"$title" "$branch" "$work/body.md" >"$work/pr.json"
curl --fail-with-body --silent --show-error \
	-H "Authorization: token $GITEA_TOKEN" -H "Content-Type: application/json" \
	--data @"$work/pr.json" \
	"$GITHUB_SERVER_URL/api/v1/repos/$GITHUB_REPOSITORY/pulls" >/dev/null
echo "Opened pull request for $branch"
