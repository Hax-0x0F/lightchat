# LightCore

The Swift package the app uses to run a Messenger session. It wraps `core/` built as a static C library
([ADR 0001](../../docs/adr/0001-use-messagix-through-a-go-c-archive.md)).

```sh
scripts/build-core.sh                       # from the repo root: writes Frameworks/CLightCore.xcframework
swift test                                  # in this folder
swift run lightcore-probe 60                # live check with the spike's login; prints counts and memory only
swift run lightcore-probe --history-pin     # also restore encrypted history; asks for the history PIN
```

`Session(configuration:)` starts a session and returns at once; `events` delivers `Event`s until
`.stopped`, which is always last. `stop()` disconnects and returns after the last event. The JSON between
Go and Swift is defined in `core/session/event.go`; `TestEventJSONContract` there and
`decodesTheCoreEventContract` here decode the same text, so a change on one side fails a test.

`send(_:to:)` sends a text message to a chat and returns it once Meta confirms it. Plain chats go through
a messagix socket task, encrypted ones through the encryption client; core picks by the chat. The same
message comes back later on `events` with the same `id`, so key messages by `id` to show it once.
`spike` and `lightcore-probe` never send.

`restoreHistory(pin:)` starts restoring encrypted history and returns at once; it throws
`RestoreHistoryError` only when it cannot start, such as for a PIN that is not six digits. The outcome
arrives on `events` as an event whose `history` holds a `HistoryStatus`; its kind is `.unknown` until the
app handles it, because a new `Event.Kind` case would break the app's exhaustive switch. Restored messages
arrive as `.message` with `history` set, so they can be kept out of unread counts and notifications. Show the PIN prompt when the
state is `.needsPIN`; after `.wrongPIN`, ask the person again rather than resending. Details:
[core/README.md](../../core/README.md#encrypted-history).

`lightcore-probe --history-pin` waits for `.needsPIN`, reads the PIN from the terminal without echo, sends
it once and prints how many messages came back in how many chats, and the memory footprint. It refuses to
run without the spike's `e2ee.db` and never registers a new encryption device. Run it in your own
terminal: the PIN must not pass through a shared pane or a log.

The library is Apple silicon only and needs macOS 27. It is about 56 MB as a static archive; the linked
app takes only what it uses.
