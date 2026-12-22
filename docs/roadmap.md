# Roadmap

Direction only. Work items and their state live in the tracker (GitHub issues).

Last reviewed: 2026-12-22

## Goal

A native macOS 27 client for one Messenger account that stays under about 150 MB while it runs in the
background, instead of the 1.1 GB the Messenger web page takes in a WebKit wrapper
([findings](findings/baseline-memory.md)). The protocol comes from `messagix` in mautrix-meta. This repo
owns the SwiftUI app and the bridge to it. The spike showed that the account works through `messagix`,
encrypted chats included ([findings](findings/messagix.md#the-owners-account-works-through-messagix-encrypted-chats-included)),
and the Swift bridge holds about 20 MB ([findings](findings/baseline-memory.md)). Scope of the first version: [ADR 0003](adr/0003-scope-of-the-first-version.md).

## Releases

Each release is a GitHub milestone.
1. v0.1, daily driver for text: sending, the pinned message, Polish strings, stable signing, real CI,
   and a visual pass that makes the window look like a Mac app.
2. v0.2, daily minimum: encrypted history from the PIN, kept on disk ([ADR 0004](adr/0004-keep-history-in-a-local-encrypted-database.md)),
   photos, GIFs, videos, stickers and voice playback, a finished look with profile pictures, reactions and emoji,
   then notifications, read state sent to Meta, and a session that survives sleep and network changes.
3. v0.3, lives in the background: quick reply from a notification, typing indicators, a switch for read
   receipts, a check of the memory budget.
4. v0.4, rich messages: sending photos, videos and GIFs, replies.
5. v0.5, the rest of the first version: search, editing and unsending. 1.0 follows when the scope of
   [ADR 0003](adr/0003-scope-of-the-first-version.md) is done.

## Non-goals

- Voice and video calls.
- Instagram, and other networks.
- Native rendering of Meta's login checkpoints ([ADR 0005](adr/0005-hand-login-checkpoints-to-the-browser.md)).
- Distribution to other people ([ADR 0002](adr/0002-license-the-app-under-agpl-3.0.md)).
- macOS before 27.

## Open decisions

- The name `lightchat` is a placeholder: the user.
