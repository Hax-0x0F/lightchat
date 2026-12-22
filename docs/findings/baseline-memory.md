# Baseline memory

What the current way of running Messenger costs, as the number this app has to beat.

## The Messenger web page takes about 1.1 GB in WebKit

Chatpane 3.4.1, running about 8 hours with its window hidden, used 1290 MB in total: the WebKit web
content process 1148 MB (787 MB of it WebKit Malloc, mostly the page's JavaScript heap), the app 78 MB,
WebKit GPU 46 MB, WebKit Networking 18 MB.

- Evidence: `footprint -p` on each process, 2026-12-18. Helper processes matched to Chatpane by the files
  they hold open.
- Confidence: confirmed (2026-12-18). The size right after a fresh start is unknown, so how much of this is
  growth over time and how much is the page's settled size is not yet known.

## Signal Desktop takes about 200 MB

Signal Desktop used 194 MB across 6 processes on the same day, for comparison.

- Evidence: `footprint -p` on each Signal process, 2026-12-18.
- Confidence: confirmed (2026-12-18)

## The LightCore bridge holds about 20 MB with encrypted chats connected

`lightcore-probe` (Swift, linking `CLightCore.xcframework`) logged in with the spike's session, connected
to the realtime and the encrypted socket, and received 3 messages. Its process footprint was 10 MB at
start and 20 MB after 60 seconds, against 1148 MB for the Messenger web page in Chatpane. This is the
protocol layer alone, without any interface.

- Evidence: `swift run lightcore-probe 60` in `swift/LightCore`, footprint from `proc_pid_rusage`
  (`ri_phys_footprint`, the number Activity Monitor shows), 2026-12-18.
- Confidence: confirmed (2026-12-18) for one minute. Growth over hours is not yet measured.

## With the message store the app holds 68 MB with a closed window, whatever the history

The demo app with 100,000 invented messages, half of them in one chat. Before the change the app kept every message in
memory, so there the same messages were generated into its memory at launch:

| Footprint | With the store | Before the change |
|---|---|---|
| 5 seconds after start | 42.0 MB | 62.4 MB |
| After opening ten chats | 52.8 MB | 91.4 MB |
| After scrolling back through more than 1,000 messages of the long chat | 92.0 MB | 125.4 MB |
| After leaving that chat | 77.4 MB | 109.5 MB |
| Window closed | 75.5 MB | 96.5 MB |
| Window closed for 5, 10 and 15 minutes | 68.0, 68.1, 68.1 MB | 90.7, 90.8, 103.3 MB |

A second run with the store gave 40.5 MB after start, 78.6 MB after scrolling back and 75.6 MB with the window
closed. With 3,000 messages in the store the app started at 41.3 MB, so the size of the history does not show.

The target of about 20 MB is the protocol layer without an interface. This demo is the opposite: the interface
without a session. The remaining 68 MB are therefore not messages. That they belong to SwiftUI and its drawing
memory is a hypothesis.

- Evidence: Release builds with the demo code (`SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG`), `-demo -demoMessages
  100000`, driven through the accessibility API, footprint from `proc_pid_rusage`, Apple M2 Pro, macOS 27.3,
  2026-12-22. The version before the change had a patch, not in the repo, that generates the messages.
- Confidence: confirmed (2026-12-22) for the demo over 15 minutes. One run each, and one shorter second run with the
  store. Reading the window through the accessibility API may itself add memory. A real session over an hour is not
  measured. Why the old version grew at the end is unknown.
