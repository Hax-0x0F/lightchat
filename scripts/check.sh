#!/bin/sh
# Every check that must pass before a task is finished. CI runs this file.
#   scripts/check.sh          every step
#   scripts/check.sh --fast   only the steps marked fast: before each commit
# Prints one line per step and the output of failed steps only; the full log is in $log.
# Pin tool versions here and nowhere else.
set -eu
cd "$(dirname "$0")/.."

fast=0
[ "${1:-}" = --fast ] && fast=1
log="$(git rev-parse --absolute-git-dir 2>/dev/null || echo /tmp)/check.log"
out="$log.step"
: > "$log"
failed=0
steps=0

# step NAME fast|full COMMAND...: run the command, keep its output in the log, show it only on failure.
step() {
    name=$1 when=$2
    shift 2
    [ "$when" = full ] && [ "$fast" = 1 ] && return 0
    steps=$((steps + 1))
    if "$@" > "$out" 2>&1; then
        echo "ok    $name"
    else
        echo "FAIL  $name"
        sed 's/^/      /' "$out"
        failed=$((failed + 1))
    fi
    { printf '== %s\n' "$name"; cat "$out"; } >> "$log"
}

shell_scripts() {
    scripts=$(git ls-files --cached --others --exclude-standard -- '*.sh' .githooks)
    if [ -z "$scripts" ]; then
        echo "no shell scripts"
    elif command -v shellcheck >/dev/null 2>&1; then
        # shellcheck disable=SC2086
        shellcheck --severity=warning $scripts
    elif [ -n "${CI:-}" ]; then
        echo "shellcheck is required in CI"
        return 1
    else
        echo "shellcheck not installed; skipped locally"
    fi
}

step "Baseline: repo" fast python3 -I .baseline/check_repo.py
step "Baseline: docs" fast python3 -I .baseline/docs_lint.py
if [ -n "${CHECK_COMMITS:-}" ]; then
    step "Baseline: commits $CHECK_COMMITS" fast python3 -I .baseline/commit_lint.py --range "$CHECK_COMMITS"
fi
step "Shell" fast shell_scripts

# Project checks: formatters and linters as fast, builds and full test suites as full.

go_format() {
    unformatted=$(cd core && gofmt -l .)
    [ -z "$unformatted" ] || { echo "gofmt: these files need formatting:"; echo "$unformatted"; return 1; }
}

swift_tests() {
    scripts/build-core.sh && (cd swift/LightCore && swift test)
}

store_tests() {
    swift/LightStore/build-sqlcipher.sh && (cd swift/LightStore && swift test)
}

# LightCore's Go archive has a SQLite without encryption: prove that the store does not use it
# (docs/findings/storage.md). Needs the archive that swift_tests builds.
store_link() {
    swift/LightStore/build-sqlcipher.sh && (cd swift/LightStore/LinkCheck && swift run store-link-check)
}

# -scheme Lightchat: the shared scheme in xcshareddata/xcschemes, not an auto-generated one.
# CODE_SIGNING_ALLOWED=NO: an unsigned build needs no team ID (AGENTS.md, Application).
# The app links both packages, so SQLCipher's source has to be there as well as the core library.
app_build() {
    swift/LightStore/build-sqlcipher.sh &&
    xcodebuild -project app/Lightchat/Lightchat.xcodeproj -scheme Lightchat -configuration Debug \
        -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
}

step "Go format" fast go_format
step "Go vet" fast sh -c 'cd core && go vet ./...'
step "Go tests" full sh -c 'cd core && go test ./...'
# Swift and Xcode need macOS 27 and the Xcode toolchain: the library is built for darwin/arm64
# (scripts/build-core.sh) and the app is a macOS app. CI runs on Linux, so these steps run on macOS only.
if [ "$(uname -s)" = Darwin ]; then
    step "Swift tests" full swift_tests
    step "Store tests" full store_tests
    step "Store link" full store_link
    step "App build" full app_build
elif [ "$fast" = 0 ]; then
    echo "skip  Swift tests, Store tests, Store link, App build: they need macOS and Xcode (this host: $(uname -s))"
fi
# step "Skips" full python3 -I .baseline/check_repo.py --skips "$log"   # config.skips in .baseline.json

rm -f "$out"
mode=$([ "$fast" = 1 ] && echo "fast" || echo "full")
echo "check.sh ($mode): $steps steps, $failed failed. Log: $log"
[ "$failed" -eq 0 ]
