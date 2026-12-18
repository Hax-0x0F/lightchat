# Baseline memory

What the current way of running Messenger costs, as the number this app has to beat.

## The Messenger web page takes about 1.1 GB in WebKit

Chatpane 3.4.1, running about 8 hours with its window hidden, used 1290 MB in total: the WebKit web
content process 1148 MB (787 MB of it WebKit Malloc, mostly the page's JavaScript heap), the app 78 MB,
WebKit GPU 46 MB, WebKit Networking 18 MB.

- Evidence: `footprint -p` on each process, 2026-12-18; helper processes matched to Chatpane by the files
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
- Confidence: confirmed (2026-12-18) for one minute; growth over hours is not yet measured.
