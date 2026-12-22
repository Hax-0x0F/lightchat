# LightCore

The Swift package the app uses to run a Messenger session. It wraps `core/` built as a static C library
([ADR 0001](../../docs/adr/0001-use-messagix-through-a-go-c-archive.md)).

```sh
scripts/build-core.sh                       # from the repo root: writes Frameworks/CLightCore.xcframework
swift test                                  # in this folder
swift run lightcore-probe 60                # live check with the spike's login; prints counts and memory only
swift run lightcore-probe 60 --download     # also download a photo of each kind of chat, without saving it
swift run lightcore-probe --history-pin     # also restore encrypted history; asks for the history PIN
```

`Session(configuration:)` starts a session and returns at once. `events` delivers `Event`s until
`.stopped`, which is always last. `stop()` disconnects and returns after the last event. The JSON between
Go and Swift is defined in `core/session/event.go`. `TestEventJSONContract` there and
`decodesTheCoreEventContract` here decode the same text, so a change on one side fails a test.

`send(_:to:)` sends a text message to a chat and returns it once Meta confirms it. Plain chats go through
a messagix socket task, encrypted ones through the encryption client. Core picks by the chat. The same
message comes back later on `events` with the same `id`, so key messages by `id` to show it once.
`spike` and `lightcore-probe` never send.

`message.attachments` lists the photos and everything else a message carries. `Attachment` is `Codable`: a store
keeps the JSON of a plain `JSONEncoder` and gives it back as it was, also for a kind this version does not know.
That JSON holds media keys and signed addresses, so it belongs only in the encrypted message store.
`download(_:_:)` fetches a photo or its thumbnail:

```swift
let part: LightCore.Attachment.Part = attachment.has(.thumbnail) ? .thumbnail : .full
let data = try await session.download(attachment, part)   // throws DownloadError
```

The returned `Data` is the only copy, so save it if it is needed again: the address expires. Four downloads run at
once and the others wait. A file that imports `Testing` too must write `LightCore.Attachment`, since both modules
have the name. Limits and errors: [core/README.md](../../core/README.md#attachments).

`restoreHistory(pin:)` starts restoring encrypted history and returns at once. It throws
`RestoreHistoryError` only when it cannot start, such as for a PIN that is not six digits. The outcome
arrives on `events` as a `.history` event whose `history` holds a `HistoryStatus`. Restored messages
arrive as `.message` with `history` set, so they can be kept out of unread counts and notifications. Show the
PIN prompt when the state is `.needsPIN`. After `.wrongPIN`, ask the person again rather than resending. The interface calls the
history PIN "Encrypted chats PIN" ([glossary](../../docs/glossary.md#history-pin)). Details:
[core/README.md](../../core/README.md#encrypted-history).

`Session` keeps the history device's keys in the login Keychain, one item per account, under
`SessionConfiguration.historyDeviceKeychain`: by default the service `<bundle ID>.history-device`. It reads
the item at start and saves or deletes it when core asks
([ADR 0007](../../docs/adr/0007-keep-the-history-device-in-the-keychain.md)). Tests use a service of their
own per test and delete their items.

`lightcore-probe --history-pin` waits for `.needsPIN`, reads the PIN from the terminal without echo, sends
it once and prints how many messages came back in how many chats, and the memory footprint. It refuses to
run without the spike's `e2ee.db` and never registers a new encryption device. Run it in your own
terminal: the PIN must not pass through a shared pane or a log. It keeps the history device under the
service `lightcore-probe.history-device`, apart from the app, so a second run restores without asking.
Expect macOS to ask whether `lightcore-probe` may use that item on the first run after each rebuild: the
binary is signed ad hoc and the item trusts the binary that created it (not yet observed). To start over, delete the item: `security delete-generic-password -s lightcore-probe.history-device`.

The library is Apple silicon only and needs macOS 27. It is about 58 MB as a static archive. The linked
app takes only what it uses.
