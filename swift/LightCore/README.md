# LightCore

The Swift package the app uses to run a Messenger session. It wraps `core/` built as a static C library
([ADR 0001](../../docs/adr/0001-use-messagix-through-a-go-c-archive.md)).

```sh
scripts/build-core.sh                       # from the repo root: writes Frameworks/CLightCore.xcframework
swift test                                  # in this folder
swift run lightcore-probe 60                # live check with the spike's login; prints counts and memory only
```

`Session(configuration:)` starts a session and returns at once; `events` delivers `Event`s until
`.stopped`, which is always last. `stop()` disconnects and returns after the last event. The JSON between
Go and Swift is defined in `core/session/event.go`; `TestEventJSONContract` there and
`decodesTheCoreEventContract` here decode the same text, so a change on one side fails a test.

The library is Apple silicon only and needs macOS 27. It is about 56 MB as a static archive; the linked
app takes only what it uses.
