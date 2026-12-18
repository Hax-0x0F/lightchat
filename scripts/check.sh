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

# Project checks below: formatters and linters as fast, builds and full test suites as full.
# step "Format" fast <command>
# step "Tests" full <command>
# step "Skips" full python3 -I .baseline/check_repo.py --skips "$log"   # config.skips in .baseline.json

rm -f "$out"
mode=$([ "$fast" = 1 ] && echo "fast" || echo "full")
echo "check.sh ($mode): $steps steps, $failed failed. Log: $log"
[ "$failed" -eq 0 ]
