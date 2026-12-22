# messagix

What `pkg/messagix` in mautrix-meta offers and how fast it changes, as checked before writing any code.

## Protocol code is separate from the Matrix bridge

`pkg/messagix` holds login, the realtime socket, thread sync, end-to-end encryption and stickers, and does
not import the Matrix side. Sibling packages `bloks` (Meta's server-driven login screens) and `msgconv`
(message conversion) are partly Matrix-specific.

- Evidence: package listing of `mautrix/meta` on GitHub, `pkg/` and `pkg/messagix/`, 2026-12-18.
- Confidence: likely (2026-12-18). Imports not yet read file by file.

## The license is AGPL-3.0

mautrix-meta is under the GNU Affero General Public License v3.0, written in Go, and depends on
`go.mau.fi/whatsmeow` and `go.mau.fi/libsignal` for encryption.

- Evidence: `gh repo view mautrix/meta` and its `go.mod`, 2026-12-18.
- Confidence: confirmed (2026-12-18)

## Upstream changes about 13 times a week

333 commits touched `pkg/messagix` from 2026-06-18 to 2026-12-18, by six people and a bot. About half of
the commit subjects concern login, Bloks or checkpoints. About 50 copy request details of the official apps
("like the app", "match messenger.com's flow"). A copied snapshot would fall behind within weeks, so the
app depends on the module and updates it often.

- Evidence: `gh api repos/mautrix/meta/commits?path=pkg/messagix&since=2026-06-18`, subjects counted by
  keyword, 2026-12-18.
- Confidence: confirmed (2026-12-18) for the counts. The topic split is a keyword estimate.

## A module that imports mautrix-meta must copy its replace directives

mautrix-meta's `go.mod` replaces `github.com/imroc/req/v3` with `github.com/beeper/req/v3`. Go applies
`replace` only in the main module, so without a copy the build picks the original `req` and fails to
compile against the newer `quic-go` (`undefined: quic.ConnectionTracingID`). Every upstream update has to
compare the directives again.

- Evidence: `go build ./cmd/spike` in `core/` at mautrix-meta `3fd0a309bb89`, before and after copying the
  directive, 2026-12-18.
- Confidence: confirmed (2026-12-18)

## The owner's account works through messagix, encrypted chats included

With cookies from `spike-login`, `cmd/spike` at mautrix-meta `v0.2612.0` loaded the messages page without
a checkpoint, connected to the realtime socket and printed new messages in a group chat. With `-e2ee` it
registered an encryption device (device 28 on the account), authenticated on the encrypted socket and
decrypted a message the owner sent from another device in a one-to-one chat. Meta delivers a user's own
sent messages to all of the user's devices. The first page of the plain sync listed only the 2 group
chats: the one-to-one chats are end-to-end encrypted and appear there only as thread IDs.

- Evidence: `scripts/spike.sh run` and `run -e2ee`, output read by the owner, 2026-12-18.
- Confidence: confirmed (2026-12-18) for login, group messages and a decrypted own message. A message
  from another person in an encrypted chat is not yet observed.

## messagix logs unknown table types as JSON on stderr

Each sync logs warnings such as `Skipping dependency with unrecognized type` for
`LSTruncateMiActMappingTableForSyncGroup` through zerolog's global logger, not the logger passed to
`NewClient`. They are noise for a client. The app must route or silence the global logger.

- Evidence: stderr of `cmd/spike`, 2026-12-18.
- Confidence: likely (2026-12-18). Which package uses the global logger is not yet traced.

## Encrypted chats are listed as hybrid threads on the messages page

The first sync of the owner's account carried 2 plain group threads in `LSDeleteThenInsertThread`. The 5
one-to-one chats came as `LSUpdateOrInsertThread` plus `LSVerifyHybridThreadExists`, which maps each
plain thread key to the encrypted chat's JID user (the peer's ID, the chat ID encrypted messages carry).
Names of direct chats come from `LSVerifyContactRowExists`. Paging sync group 1 returned nothing more, and
no range update for sync group 95 arrived within 30 seconds, so for this account the messages page is
the whole list. `core/session/inbox.go` merges all four tables. The result matched the 7 chats the web
client lists.

- Evidence: `lightcore-probe` with `LIGHTCORE_DEBUG=1`, table field names from the debug log and thread
  counts, 2026-12-18.
- Confidence: confirmed (2026-12-18) for this account. An account with many chats may need paging.

## Pinned messages arrive as one record per pin, and the message arrives as an ordinary one

The first sync of the "Besties" group carried 7 `LSSetPinnedMessage` records for one thread, with
different `PinnedTimestampMs`. Only the message of the latest pin arrived as an ordinary message, in
`LSUpsertMessage`, with a send time older than its pin time. Shown by send time it looked like a stray
newest message. `core/session/pins.go` keeps the latest pin per chat, marks that message `pinned` and
reports `LSClearPinnedMessages` as an `unpinned` event.

- Evidence: `lightcore-probe` with `LIGHTCORE_DEBUG=1`, pin records and message timestamps (ids and times
  only), 2026-12-18.
- Confidence: likely. Whether the older records are still pinned, and what Meta sends after an unpin,
  are unchecked.

## Only plain chats carry a preview in the first sync, and participants come for every chat

On the first sync of the owner's account, the 2 plain group threads carried a snippet, Meta's own wording
of the last message, with the sender's contact ID. The 5 encrypted direct chats had none, so they get a
preview only when a message reaches this device or the app sends one. Until history comes back with the
PIN, most encrypted chats in the list have no preview. Every one of the 7 chats came with participants
and a name for each of them: 7 and 4 in the groups, 2 in each direct chat, the own account included.
`LSAddParticipantIdToGroupThread` was on the messages page. For a direct chat without such records,
`core/session/inbox.go` lists the peer and the own account. Which of the two sources served the direct
chats is unchecked. The account has no encrypted group, so the lookup of their participants through
whatsmeow's `GetGroupInfo`, which mautrix-meta also uses, has not run against Meta.

- Evidence: `lightcore-probe` with `LIGHTCORE_DEBUG=1`, counts of previews by kind and of participants per
  chat, and the table field names in the debug log, 2026-12-18.
- Confidence: confirmed (2026-12-18) for the counts on this account. The encrypted group path is untested.

## Restoring encrypted history needs a history device on the account

At `v0.2612.0`, `pkg/messagix/securehistory` restores history in five calls: `GetBackup` finds the PIN backup,
`RecoverPIN` checks the history PIN with Meta's HSM over OPAQUE and returns a 40-character recovery code,
`GetVirtualDevice` and `DeriveEpochs` turn the code into the backup's keys, and `AddDevice` enrolls a history
device bound to the encryption device's identity key. `FetchMessages` refuses to run without the device ID
that `AddDevice` returns, so reading the archive always adds a device to the account's backup. `RecoverPIN`
reports a wrong PIN as `RecoveryError` with the attempts Meta says are left. At zero, recovery is locked.
This version has no recovery-code login: mautrix-meta's `recovery_code` option exists only on its main
branch after `v0.2612.0`, so core supports the PIN only. Archive pages hold up to the requested count of
messages, newest first, each with edits, reactions and unsends as supplementals. Core applies edits and
unsends and leaves out reactions. `securehistory.Device` marshals to JSON with its storage key pair, mailbox
root key, OCMF client state and epoch keys, all secret, and does not record the identity key it was enrolled
with. Core stores that key beside it (ADR 0007).

- Evidence: `pkg/connector/login_history.go`, `history.go`, `backfill_e2ee.go` and
  `pkg/messagix/securehistory` in the module cache at `v0.2612.0`, read 2026-12-18. The reference clone at
  `v0.2612.0-14` for the recovery-code option. `core/session/history.go` follows these files.
- Confidence: likely (2026-12-18). Read in code and tested against fakes only. The owner's live run with
  `lightcore-probe --history-pin` has not happened yet.
