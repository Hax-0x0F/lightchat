# LightStore

The encrypted message store: the messages and the chat list of one account in one SQLCipher file
([ADR 0004](../../docs/adr/0004-keep-history-in-a-local-encrypted-database.md),
[ADR 0008](../../docs/adr/0008-build-sqlcipher-into-the-message-store.md)). The app reaches it through one type,
`app/Lightchat/Lightchat/StoreQueue.swift`.

```sh
./build-sqlcipher.sh      # once per checkout: writes Vendor/ from a pinned download
swift test
```

```swift
let key = try StoreKeychain.standard.key(account: "1000")
let store = try await MessageStore.open(directory: folder, account: "1000", key: key)
let isNew = try await store.save(messages, countingUnreadFor: "1000")     // one transaction
let unread = try await store.unreadCounts()                               // by chat ID
let page = try await store.messages(in: chatID, limit: 50)                // newest first
let older = try await store.messages(in: chatID, before: page.last, limit: 50)
let newest = try await store.newestMessage(in: chatID)                    // fetch what is after it
let source = try await store.source(ofAttachment: 0, message: id, in: chatID)  // for LightCore's download
try await store.saveThumbnail(jpeg, width: 640, height: 480, ofAttachment: 0, message: id, in: chatID)
```

`MessageStore` is an actor with a queue of its own, so its work never runs on the main thread. It keeps nothing in
memory except SQLite's page cache of at most 1 MB. It has its own records (`StoredMessage`, `StoredChat`) and does not
know LightCore.

## Behaviour to know

- The same message ID in a chat stays one row, and a later copy updates it. An undecryptable copy never replaces a
  readable one. The first copy decides whether a message counts as restored history.
- A message carries its attachments (`StoredAttachment`). When it is saved again, attachments are added or updated,
  never removed. An update that has nothing to download does not replace one that has.
- `StoredAttachment.source` is LightCore's JSON, with media keys and signed addresses. The store does not read it, and
  messages come back without it: `source(ofAttachment:message:in:)` returns it for one attachment.
- Thumbnails are bytes in the same file. Nothing deletes old ones, so the file grows with them
  ([finding](../../docs/findings/storage.md)).
- `save` says for each message whether it is new, which means that the chat did not hold it before. With an account,
  each new message that someone else sent and that is not restored history raises the unread count of its chat, in the
  same transaction. `setUnread(0, in:)` clears a count. A new chat list never changes one.
- `MessageStore.inMemory()` is a store without a file. The app runs on one when it cannot use the real one.
- A pinned message is kept apart (`savePinned`), as in the app: Meta sends it even when it is old, so it would leave
  a gap in the chat. It counts neither in pages nor as the newest message, and it is kept without its attachments.
- `saveChats` replaces the whole chat list, as each `.threads` event does. Messages of a chat that left the list stay.
- `StoreError.keyRejected` means a wrong key, a file damaged at its start, or a file that is no store. SQLCipher
  cannot tell these apart. The file is not touched.
- `StoreKeychain.key` makes a new key only when the Keychain has none. If the item is lost while the file is still
  there, opening ends in `keyRejected`. The way out is `MessageStore.deleteEverything(directory:account:)`, which
  loses what Meta does not send again.
- To sign out, call `deleteEverything()` and then `StoreKeychain.deleteKey(account:)`.
- The store logs nothing, and its errors carry no message text, names or keys.

## Changing the schema

A file holds its schema version in `PRAGMA user_version`. Opening runs all missing steps in one transaction. If one
fails, the file keeps its old version and content, and opening throws `migrationFailed`. A file from a newer version
is refused untouched.

1. Before you change anything, run `LIGHTSTORE_WRITE_FIXTURE=1 swift test`. Copy the file it names to
   `Tests/LightStoreTests/Fixtures/`, unless the fixture of the current version is already there.
2. Add a `Migration` at the end of `Schema.migrations`. Never change one that has shipped.
3. Add a test that opens the old fixture and finds everything in it.

## The two other programs

```sh
swift run -c release lightstore-probe fill /tmp/store 100000    # invented messages
swift run -c release lightstore-probe open /tmp/store           # times and memory footprint
cd LinkCheck && swift run store-link-check                      # needs scripts/build-core.sh first
```

`store-link-check` links this package together with LightCore's Go archive, which contains a SQLite without
encryption. It fails when the two are not separate copies or when the store's file is readable. The results are in
[the findings](../../docs/findings/storage.md).

The package needs macOS 27. SQLCipher's licence is in `LICENSE-SQLCipher.txt`.
