# core

The Go side of lightchat: everything that talks to Meta goes through `messagix` from mautrix-meta
([ADR 0001](../docs/adr/0001-use-messagix-through-a-go-c-archive.md)).

## Spike

`cmd/spike` checks whether an account works through `messagix` before any app code exists.

```sh
scripts/spike.sh login          # log in in a window; saves cookies.json, mode 600
scripts/spike.sh run            # list threads, then print incoming messages
scripts/spike.sh run -e2ee      # also register an encryption device and print encrypted chats
```

Files live in `~/Library/Application Support/lightchat-spike/`: `cookies.json` (the session, as good as a
password) and, with `-e2ee`, `e2ee.db` (the device's keys). Deleting the folder ends the spike's session
on this Mac; the device registered with `-e2ee` stays on the account until it is logged out in
Facebook's settings.

The spike never sends a message and never prints cookies. It logs `messagix` at info level, or debug with
`-v`, never at trace, which would log request bodies.

## Encrypted history

`Session.RestoreHistory(pin)` restores encrypted messages sent before Lightchat's encryption device existed.
It checks the history PIN with Meta once, adds a history device to the account's backup, then fetches one
page of 50 messages per encrypted chat (`Config.HistoryPages` changes that) and emits them as `message`
events with `history` set. Progress and the outcome arrive as `history` events: `needs_pin` after the
encrypted chats connect, then `restoring` and `restored`, or `wrong_pin`, `pin_limit`, `unavailable` or
`failed`. A wrong PIN is reported and never tried again, since Meta locks recovery after a few attempts:
`wrong_pin` carries the number left when Meta gives it, and `pin_limit` means none are left.

The history device is kept in `history.json` in the data folder, mode 600, and later starts fetch the
history again with it, without the PIN ([ADR 0007](../docs/adr/0007-keep-the-history-device-next-to-the-encryption-device-store.md)).
Core never logs or stores the PIN or the recovery code. `Config.NoNewDevice` makes a session fail instead
of registering a new encryption device, so live checks use the device the spike registered. How the flow
works upstream: [finding](../docs/findings/messagix.md#restoring-encrypted-history-needs-a-history-device-on-the-account).

## Updating messagix

`go.mod` pins a mautrix-meta release and copies its `replace` directives
([finding](../docs/findings/messagix.md#a-module-that-imports-mautrix-meta-must-copy-its-replace-directives)).
`scripts/update-messagix.sh` moves to the latest release and runs the checks; the daily
`update-messagix` workflow does the same and opens a pull request
([ADR 0006](../docs/adr/0006-follow-mautrix-meta-releases-through-pull-requests.md)).
