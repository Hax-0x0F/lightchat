# 0004: Keep history in a local encrypted database

- Status: accepted
- Date: 2026-12-18

## Context

Search is in the first version (ADR 0003), and end-to-end encrypted chats cannot be searched on Meta's
servers. Keeping history in memory would break the guiding principle.

## Decision

Messages and thread metadata live in an encrypted SQLite database in the app's container. The app keeps in
memory only what a window shows. The database key and the end-to-end encryption keys live in the macOS
Keychain.

## Consequences

- Threads open fast and search works offline, in encrypted chats too.
- The history takes disk space and needs a migration path as the schema changes.
- Which encrypted SQLite library to use is a later decision, made with the bridge.
