# Roadmap

Direction only. Work items and their state live in the tracker (Gitea issues).

Last reviewed: 2026-12-18

## Goal

A native macOS 27 client for one Messenger account that stays under about 150 MB while it runs in the
background, instead of the 1.1 GB the Messenger web page takes in a WebKit wrapper
([findings](findings/baseline-memory.md)). The protocol comes from `messagix` in mautrix-meta; this repo
owns the SwiftUI app and the bridge to it. Scope of the first version: [ADR 0003](adr/0003-scope-of-the-first-version.md).

## Current themes

1. Spike: a Go command that logs in with `messagix`, lists threads, including end-to-end encrypted ones, and
   prints incoming messages, to learn whether the account works through it at all
   ([ADR 0001](adr/0001-use-messagix-through-a-go-c-archive.md)).
2. The Go to Swift bridge: a small C API over `messagix`, built as an XCFramework.
3. The app: window and Dock, thread list, one chat, the local history store
   ([ADR 0004](adr/0004-keep-history-in-a-local-encrypted-database.md)), notifications.
4. The rest of the first version's features, in the order of ADR 0003.

## Non-goals

- Voice and video calls.
- Instagram, and other networks.
- Native rendering of Meta's login checkpoints ([ADR 0005](adr/0005-hand-login-checkpoints-to-the-browser.md)).
- Distribution to other people ([ADR 0002](adr/0002-license-the-app-under-agpl-3.0.md)).
- macOS before 27.

## Open decisions

- ADR 0001 (Go C archive) and ADR 0002 (AGPL-3.0) await the user's acceptance.
- The name `lightchat` is a placeholder: the user.
