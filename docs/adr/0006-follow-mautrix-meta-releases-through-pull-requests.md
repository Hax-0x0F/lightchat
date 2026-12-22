# 0006: Follow mautrix-meta releases through pull requests

- Status: accepted
- Date: 2026-12-18

## Context

`messagix` changes about 13 times a week ([findings](../findings/messagix.md)), and Meta's changes break
older versions. mautrix-meta tags a release about once a month (`v0.2609.0` to `v0.2612.0` in the last
four months). Its main branch moves several times a day. Every update must also copy upstream's `replace`
directives. The user chose releases and review on 2026-12-18.

## Decision

`core/go.mod` pins a mautrix-meta release. A daily GitHub Actions job runs `scripts/update-messagix.sh
--pr`: when a newer release exists it updates `go.mod`, copies the `replace` directives, runs `go vet`,
`go test` and `go build`, and opens a pull request that lists the upstream commits touching
`pkg/messagix`. A failing check still opens the pull request, marked as failing. The user merges.

## Consequences

- Updates arrive within a day of a release, and nothing reaches `main` unreviewed.
- A fix that Meta forces between releases waits for the next release. `scripts/update-messagix.sh` cannot
  take a main-branch commit, so such a fix needs a manual `go get` and a note in the pull request.
- Passing checks do not show that the protocol works. The pull request asks for a spike run.
- Revisit if releases become rarer than monthly, or if a release breaks login while main has the fix.
