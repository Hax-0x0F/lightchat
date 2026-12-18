#!/bin/sh
# Called by scripts/release.sh with the new version (X.Y.Z). Write it into every
# file that holds the version besides VERSION, such as Cargo.toml or project.yml.
set -eu
version="$1"
: "$version"
