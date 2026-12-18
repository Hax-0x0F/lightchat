#!/bin/sh
# Build and run the messagix spike: `scripts/spike.sh login`, then `scripts/spike.sh run [-e2ee] [-v]`.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
out="$root/.build/spike"
mkdir -p "$out"
case "${1:-}" in
login)
	shift
	swiftc -O -o "$out/spike-login" "$root/spike-login/main.swift"
	exec "$out/spike-login" "$@"
	;;
run)
	shift
	(cd "$root/core" && go build -o "$out/spike" ./cmd/spike)
	exec "$out/spike" "$@"
	;;
*)
	echo "usage: scripts/spike.sh login [dir] | run [-e2ee] [-v] [-dir dir]" >&2
	exit 64
	;;
esac
