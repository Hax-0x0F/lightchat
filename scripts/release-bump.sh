#!/bin/sh
# Called by scripts/release.sh with the new version (X.Y.Z). Writes it into the
# Xcode project and raises the build number. Each of the two settings stands once,
# at project level, and every target inherits it. A target that sets its own value
# stops this script. Running it again with the same version changes nothing.
set -eu
cd "$(dirname "$0")/.."

project=app/Lightchat/Lightchat.xcodeproj/project.xcproj
die() { echo "release-bump: $*" >&2; exit 1; }

version=${1:-}
printf '%s\n' "$version" | grep -Eqx '[0-9]+\.[0-9]+\.[0-9]+' || die "expected a version X.Y.Z, got '$version'"

# The value of a build setting that must appear exactly once in the project.
setting() {
    [ "$(grep -c "\"$1[\"[]" "$project")" -eq 1 ] || die "$1 must be set exactly once in $project"
    value=$(sed -n "s/^ *\"$1\": \"\(.*\)\",\$/\1/p" "$project")
    [ -n "$value" ] || die "cannot read $1 in $project"
    printf '%s\n' "$value"
}

current=$(setting MARKETING_VERSION)
build=$(setting CURRENT_PROJECT_VERSION)
[ "$current" != "$version" ] || exit 0
case $build in *[!0-9]*) die "CURRENT_PROJECT_VERSION is not a whole number: $build" ;; esac

new=$(mktemp)
trap 'rm -f "$new"' EXIT
sed -e "s/^\( *\"MARKETING_VERSION\": \)\"[^\"]*\"/\1\"$version\"/" \
    -e "s/^\( *\"CURRENT_PROJECT_VERSION\": \)\"[^\"]*\"/\1\"$((build + 1))\"/" \
    "$project" > "$new"
# cat keeps the mode of the project file; mv would give it the mode of the temporary file.
cat "$new" > "$project"
