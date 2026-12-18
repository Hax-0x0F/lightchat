# 0007: Keep the history device next to the encryption device store

- Status: proposed
- Date: 2026-12-18

## Context

To read encrypted messages sent before its encryption device existed, core asks Meta to check the history
PIN, derives the backup's keys from the answer and adds a history device to the account's backup
(`AddDevice` in `messagix/securehistory`, as mautrix-meta's `restoreHistory` does at `v0.2612.0`). Reading
the archive later needs that device's keys, and Meta may limit wrong PIN attempts, so asking for the PIN at
every start is not an option. Adding a new history device at every start would also leave a growing list of
devices on the account.

ADR 0004 puts the end-to-end encryption keys in the macOS Keychain, but today the encryption device's keys
are in `e2ee.db`, a file with mode 600 in the data folder, and the history database of ADR 0004 does not
exist yet (#4).

## Decision

Core keeps the history device in `history.json` in the data folder, mode 600, beside `e2ee.db`. It writes
the file before it calls `AddDevice` and again after Meta confirms, so a crash in between is finished at
the next start with the same request ID instead of a second device. Core deletes the file when Meta
rejects the device or reports that the backup is gone. While no history database exists, core fetches the
history again at each start with the stored device, without the PIN, and passes the messages on without
keeping them.

## Consequences

- The PIN is asked once per data folder. Deleting the folder asks again and adds another history device.
- Anyone who can read the data folder can read the encrypted archive, as they can already read new
  encrypted messages with `e2ee.db`. Moving both into the Keychain, as ADR 0004 says, covers both files.
- Each start costs one archive request per encrypted chat, spaced one second apart. The history database
  of #4 should replace this refetch with a fetch of what is new.
