# 0005: Hand login checkpoints to the browser

- Status: accepted
- Date: 2026-12-18

## Context

Meta sometimes interrupts a login with a checkpoint: identity confirmation, a captcha or approval from
another device. Its screens come from the server in Meta's Bloks format, and about half of the upstream
`messagix` commits deal with login ([findings](../findings/messagix.md)).

## Decision

When `messagix` reports a checkpoint it cannot pass itself, the app opens Facebook in the system's web
authentication sheet, the user passes the checkpoint there, and the app takes over the session cookies.
This is what mautrix-meta does for some of the same cases.

## Consequences

- Any new checkpoint type works without app changes.
- A web view exists only during login, so it does not count against the background footprint.
- The login flow looks less native at that moment.
