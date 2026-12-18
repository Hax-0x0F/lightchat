# 0005: Hand login checkpoints to the browser

- Status: accepted
- Date: 2026-12-18

## Context

Meta sometimes interrupts a login with a checkpoint: identity confirmation, a captcha or approval from
another device. Its screens come from the server in Meta's Bloks format, and about half of the upstream
`messagix` commits deal with login ([findings](../findings/messagix.md)).

## Decision

When `messagix` reports a checkpoint it cannot pass itself, the app opens Facebook in a login sheet with
its own non-persistent web view, the user passes the checkpoint there, and the app reads the session
cookies from that web view's cookie store. The system's web authentication session cannot be used: it
does not give the app the cookies. This is what mautrix-meta asks its clients to do for some of the same
cases.

## Consequences

- Any new checkpoint type works without app changes.
- A web view exists only during login, so it does not count against the background footprint.
- The login flow looks less native at that moment.
