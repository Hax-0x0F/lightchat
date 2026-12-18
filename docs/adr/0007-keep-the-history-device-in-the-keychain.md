# 0007: Keep the history device in the Keychain

- Status: proposed
- Date: 2026-12-18

## Context

To read encrypted messages sent before its encryption device existed, core asks Meta to check the history
PIN, derives the backup's keys from the answer and adds a history device to the account's backup
(`AddDevice` in `messagix/securehistory`, as mautrix-meta's `restoreHistory` does at `v0.2612.0`). Reading
the archive later needs that device's keys. Meta may limit wrong PIN attempts, so asking for the PIN at
every start is not an option, and adding a new history device at every start would leave a growing list of
devices on the account. The keys have to be stored.

ADR 0004 puts end-to-end encryption keys in the macOS Keychain. The owner accepted the history device on
the account on PR #33 (2026-12-18) on that condition: its keys do not go in a file in the data folder. The
app already keeps the session cookies in the Keychain from Swift (`SessionStore`). Core is a Go library with
no Keychain code, and the encryption device's own keys are still in `e2ee.db`.

## Decision

LightCore owns the Keychain item; core never touches the Keychain or a file for the history device. The
item is one generic password per Facebook account (`c_user`) in the login Keychain, service
`<bundle ID>.history-device` in the app, with the same attributes as the app's `SessionStore`.

- **Loading.** At start, LightCore reads the item and passes it to core in the configuration
  (`history_device`, base64). Core reads it once and clears its copy.
- **Saving.** Core hands the item to LightCore through a store callback that `lc_start` takes, and LightCore
  writes it to the Keychain. Core saves a new device before it calls `AddDevice` and again after Meta
  confirms it, so a crash in between is finished at the next start with the same request ID instead of a
  second device. When the save fails, the restore stops before Meta hears of the device.
- **Deleting.** Core asks LightCore to delete the item when Meta rejects the device, when Meta reports that
  the backup is gone, and when the item is damaged or belongs to another encryption device.

The item holds the history device and the public identity key of the encryption device it was added for.
When `e2ee.db` is replaced, the stored identity no longer matches, core deletes the item, and the person is
asked for the PIN again, as before when both lived in the data folder. When LightCore cannot read the item
for another reason than its absence, such as a denied Keychain prompt, core reports a failed restore and
refuses a new one, since a new history device would replace one that may still be stored.

A callback instead of an event, because core has to know the item was saved before it calls `AddDevice`,
and an event has no answer. It also keeps key material out of the event stream the app reads.

An earlier build of this branch kept the device in `history.json` beside `e2ee.db`. Core moves such a file
into the Keychain once at start and deletes it; when the save fails, the file stays for the next start. No
real copy of the file is known to exist.

While no history database exists (#4), core fetches one page of 50 messages per encrypted chat again at each
start with the stored device, without the PIN, and passes the messages on without keeping them.

## Consequences

- The PIN is asked once per account and encryption device. Deleting the data folder leaves the Keychain
  item in place but registers a new encryption device, so core deletes the item at the next start, the PIN
  is asked again and another history device is added.
- Reading the data folder no longer gives access to the encrypted archive. The encryption device's keys in
  `e2ee.db` are still a file: moving them is the rest of ADR 0004.
- Builds signed ad hoc, such as `swift run lightcore-probe`, are expected to get a Keychain prompt when a
  rebuilt binary first reads the item, because the item trusts the binary that created it. This is not yet
  observed; the test binary that creates and reads its own items gets no prompt.
- The item travels through memory as base64 in the start configuration and as bytes in the callback.
  Neither is written to a file or logged.
- Each start costs one archive request per encrypted chat, spaced one second apart. The history database
  of #4 should replace this refetch with a fetch of what is new.
