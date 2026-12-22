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
on this Mac. The device registered with `-e2ee` stays on the account until it is logged out in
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

Core keeps no keys of the history device itself: `Start` takes a `HistoryStore` that saves the item, and
`Config.HistoryDevice` brings it back at the next start, so later starts fetch the history again without
the PIN. LightCore keeps the item in the Keychain ([ADR 0007](../docs/adr/0007-keep-the-history-device-in-the-keychain.md)).
Without a store, a restore fails before Meta hears of a device. Core moves a `history.json` left by an
earlier build into the store once and deletes it.
Core never logs or stores the PIN or the recovery code. `Config.NoNewDevice` makes a session fail instead
of registering a new encryption device, so live checks use the device the spike registered. How the flow
works upstream: [finding](../docs/findings/messagix.md#restoring-encrypted-history-needs-a-history-device-on-the-account).

## Read receipts

`Session.MarkRead` tells Meta that a chat was read, which the other participants see. Core keeps no messages,
so the caller passes the ones that were read, or none for a chat it holds nothing of. Core then takes the
chat's last activity. An encrypted chat that has no plain thread key and no messages passed gets nothing. A
failure is returned and logged, and core does not try again on its own. What goes to Meta:
[finding](../docs/findings/read-state.md#marking-a-chat-read-takes-a-thread-task-and-an-encrypted-chat-also-takes-receipts).

## Attachments

A `message` event lists what the message carries besides its text in `attachments`: photos, videos, stickers,
GIFs, voice messages, files and link previews, each with its kind and what Meta says about it. The caption of a
photo is the message's text. The format is `Attachment` in `session/media.go`.

`Session.Download` fetches the full photo of an attachment, or its thumbnail. Only photos can be downloaded so
far. It takes everything from the attachment, so one from a store works after a restart. The limits are 25 MB and
two minutes per photo, over HTTPS and only from Meta's hosts. When the address of a photo has expired, core asks
Meta for a new one once.

An attachment holds media keys and signed addresses. Core never logs them, and whoever stores an attachment must
encrypt it. A view-once photo comes without either, so it cannot be downloaded or stored by accident.

What Meta sends for each kind, and what is not confirmed yet: [finding](../docs/findings/media.md).

## Updating messagix

`go.mod` pins a mautrix-meta release and copies its `replace` directives
([finding](../docs/findings/messagix.md#a-module-that-imports-mautrix-meta-must-copy-its-replace-directives)).
`scripts/update-messagix.sh` moves to the latest release and runs the checks. The daily
`update-messagix` workflow does the same and opens a pull request
([ADR 0006](../docs/adr/0006-follow-mautrix-meta-releases-through-pull-requests.md)).
