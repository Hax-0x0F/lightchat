# 0002: License the app under AGPL-3.0

- Status: proposed
- Date: 2026-12-18

## Context

The app links `messagix`, which is AGPL-3.0 ([findings](../findings/messagix.md)). For personal use the
license asks nothing. Giving the app to anyone else requires its source under the same license.

## Decision

The repo is private and the app is for the owner's own use. Its own code is licensed AGPL-3.0 so that
sharing it later needs no relicensing.

## Consequences

- No obligation while the app stays personal.
- Sharing it means publishing the source; a closed build for others is not possible.
- Revisit if the protocol layer is ever replaced by code under another license.
