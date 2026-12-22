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

## After an outage the plain connection retries every 20 seconds at most

messagix sends a ping every 10 seconds and drops the socket after 30 seconds without a pong. The first new
attempt follows at once if the connection had lasted 2 minutes. Later waits double, by default up to 5 minutes:
in a simulated outage of 10 minutes the last wait was 4m16s, and in one of an hour it was 5 minutes. The app
could stay offline that long with the network back. `ForceReconnect` does not help, because it closes an open
socket and leaves a running wait alone. `core/session/reconnect.go` lowers `messagix.MaxConnectBackoff` to 20
seconds. An attempt that hangs is cut off after 20 seconds, so the connection should be back within about 45
seconds of the network.

The limit covers the socket only. A session that starts without a network ends, because the messages page
cannot load and `run` returns. messagix also stops for good when Meta closes the socket as unauthorized, and
keeps failing when it cannot sync database 1. mautrix-meta reloads the messages page in both cases, and core
does not.

- Evidence: `pkg/messagix/client.go` and `dgw/socket.go` at `v0.2612.0`. The waits come from messagix's own
  loop on a fake clock with a network that fails every request
  (`TestPlainConnectionKeepsTryingWithinTheLimit`), run with and without the lower limit, 2026-12-22.
- Confidence: likely (2026-12-22). A real outage is unchecked until the owner's live check.

## whatsmeow takes 3 minutes to drop a dead socket, and core shortens that to one failed ping

whatsmeow pings every 20 to 30 seconds and waits 10 seconds for the answer. By default it drops the socket only
after 3 minutes of failed pings, so after a sleep or a change of network the encrypted connection could look
alive that long. It then waits 2 seconds more after each failed attempt, without a limit: 48 seconds at the end
of a simulated outage of 10 minutes, 1m58s after an hour. `core/session/reconnect.go` drops the socket at the
first ping without an answer and limits the wait to 20 seconds. Noticing a dead socket should then take at most
45 seconds, 5 of them for whatsmeow's attempt to close it properly, and the first new attempt follows at once.

A first connect that fails on the network is retried, because `PrepareE2EEClient` sets `InitialAutoReconnect`.
Two cases ended encrypted chats until the next start. One was a first connect answered with an HTTP error such as
403. The other was a failed refresh of the crypto auth token (CAT), which whatsmeow treats as final. Core now
tries again after 2 seconds, doubling up to 5 minutes: the limit is higher because Meta may be refusing. A
logged-out device, a session replaced by another process and a ban stay final and are logged with their reason.

- Evidence: `client.go`, `keepalive.go` and `connectionevents.go` in whatsmeow at `64f1e9c15737`, and
  `pkg/messagix/e2ee-client.go` at `v0.2612.0`. The waits come from whatsmeow's own loop on a fake clock, as above
  (`core/session/reconnect_test.go`), 2026-12-22.
- Confidence: likely (2026-12-22). Read in code and simulated. The time to notice a dead socket is added up
  from the timeouts and was not measured.

## Go's timers stand still while the Mac sleeps

A wait that was running when the Mac fell asleep goes on after wake with the time it had left. On macOS Go reads
`mach_absolute_time`, which stops during sleep, and its timers fire by that clock. On the development Mac it was
4.85 hours behind `mach_continuous_time`, which counts sleep, 25 hours after boot. A connection that died during
sleep is therefore noticed only after wake, by the next ping. The time offline in core's log uses the wall
clock, but it starts when the loss is noticed, so it leaves out the sleep itself.

- Evidence: `nanotime1` and `semasleep` in the runtime of Go 1.27.5, and both clocks read through `ctypes`,
  2026-12-22.
- Confidence: confirmed (2026-12-22) for the clock. That the connections resume this way after a real sleep is
  unchecked.

## Core does not report live tables back, so a reconnect syncs from an old cursor

messagix leaves it to its caller to pass each table from the socket to `PostHandlePublishResponse`, which moves
the sync cursor and the thread ranges on. mautrix-meta does so and core does not. After a reconnect messagix
asks for everything since the last sync it ran itself. Messages sent during the outage should be included, along
with older ones the app already has and skips by ID. The missing call may also be why no range of encrypted
threads arrived within 30 seconds (see the finding on hybrid threads).

- Evidence: `handleFrame`, `recursivelySyncSocketData` and `WaitForThreadRange` in `pkg/messagix`, and
  `handleParsedTable` in `pkg/connector`, at `v0.2612.0`, 2026-12-22.
- Confidence: likely (2026-12-22). Read in code only.
