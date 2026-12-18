# 0001: Use messagix through a Go C archive

- Status: accepted
- Date: 2026-12-18

## Context

Messenger has no public API for personal accounts. `messagix` in mautrix-meta implements the protocol and
is kept up to date by a paid team, about 13 commits a week ([findings](../findings/messagix.md)). A Swift
rewrite would have to follow every one of those changes by hand.

## Decision

The app keeps the protocol in Go: a small Go package in this repo wraps `messagix` behind a C API
(`go build -buildmode=c-archive`), packaged as an XCFramework that the Swift app links. Swift owns the
interface, storage of what it shows, and notifications. The `messagix` version is pinned in `go.mod` and
updated on purpose.

## Consequences

- Protocol fixes from upstream arrive with a `go get -u` and a rebuild.
- The app carries the Go runtime, a few MB, and crosses a C boundary for every event.
- When upstream reshapes `messagix`, the wrapper breaks at compile time rather than at runtime.
- Accepted by the user on 2026-12-18 after the bridge held 20 MB with encrypted chats connected
  ([findings](../findings/baseline-memory.md)).
- Revisit if `messagix` starts to depend on the Matrix side, or if upstream stops maintaining it.
