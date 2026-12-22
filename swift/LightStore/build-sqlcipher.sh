#!/bin/sh
# Write Vendor/sqlcipher/sqlite3.c, the single source file that Sources/CSQLCipher
# compiles into LightStore (ADR 0008). SQLCipher publishes no such file, so this
# downloads its release, checks it against the SHA-256 below, lets SQLCipher's own
# makefile generate the file and checks that too. Does nothing when the file is
# already there and right. Needs a C compiler and make, both in the Xcode tools.
#
# To update: change version, run this, compare LICENSE-SQLCipher.txt with the new
# LICENSE.md, and replace the three sums with the ones the failed checks print.
set -eu
version=4.22.0
archive_sha256=da37fa00352b7f95fbea49edbe564bceb6279ba780fe011caf6c3bf4d9807089
source_sha256=0f8237c71c862d8d57fbc93cfda5e275d19b5f40730b01290737cd86a133d319
header_sha256=7112a45d5602ab2c4e2905b4ca64999fbc27a878a86b46d19251d078ad36eee6

here=$(cd "$(dirname "$0")" && pwd)
out="$here/Vendor/sqlcipher"

verify() { # FILE SHA256
	actual=$(shasum -a 256 "$1" | cut -d' ' -f1)
	[ "$actual" = "$2" ] || { echo "$1: SHA-256 is $actual, expected $2" >&2; return 1; }
}

if [ -f "$out/sqlite3.c" ] && [ -f "$out/sqlite3.h" ] &&
	verify "$out/sqlite3.c" "$source_sha256" 2>/dev/null && verify "$out/sqlite3.h" "$header_sha256" 2>/dev/null; then
	echo "SQLCipher $version is up to date"
	exit 0
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
curl -fsSL -o "$work/sqlcipher.tar.gz" "https://github.com/sqlcipher/sqlcipher/archive/refs/tags/v$version.tar.gz"
verify "$work/sqlcipher.tar.gz" "$archive_sha256"
mkdir "$work/source" "$work/build"
tar xzf "$work/sqlcipher.tar.gz" -C "$work/source" --strip-components 1
cmp "$work/source/LICENSE.md" "$here/LICENSE-SQLCipher.txt"
(cd "$work/build" && ../source/configure --with-tempstore=yes && make sqlite3.c) >"$work/log" 2>&1 ||
	{ cat "$work/log" >&2; exit 1; }
verify "$work/build/sqlite3.c" "$source_sha256"
verify "$work/build/sqlite3.h" "$header_sha256"
mkdir -p "$out"
cp "$work/build/sqlite3.c" "$work/build/sqlite3.h" "$out/"
echo "Wrote SQLCipher $version to $out"
