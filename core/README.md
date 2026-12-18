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

## Updating messagix

`go.mod` pins a mautrix-meta release and copies its `replace` directives
([finding](../docs/findings/messagix.md#a-module-that-imports-mautrix-meta-must-copy-its-replace-directives)).
`scripts/update-messagix.sh` moves to the latest release and runs the checks; the daily
`update-messagix` workflow does the same and opens a pull request
([ADR 0006](../docs/adr/0006-follow-mautrix-meta-releases-through-pull-requests.md)).
