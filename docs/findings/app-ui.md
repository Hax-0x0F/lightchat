# App interface

What the SwiftUI window does on macOS 27 that the code does not show, and how to check it. For someone who
changes the chat view or checks it with `.baseline/mac.py`.

## `.defaultScrollAnchor(.bottom)` moves a scrolled-up transcript

With the anchor set, a message that arrived while the transcript was scrolled up (scroll bar at 0.5) moved the
view to the bottom (scroll bar 1.0). Using the `.initialOffset` role did the same. A plain `ScrollView` with no
anchor stayed in place under the same test (0.50 to 0.496). `Transcript` therefore sets no anchor: it scrolls to the
bottom when it appears and follows the bottom itself.

- Evidence: demo build with 150 synthetic messages, a message injected while the scroll bar stood at 0.5,
  2026-12-18. The scroll bar was set through the accessibility API, not with a trackpad.
- Confidence: likely (2026-12-18). A real trackpad scroll was not tried, so a user may see different behaviour.

## Lazy rows change the content height after the first layout

A `LazyVStack` reports an estimated content height and corrects it as rows are built. On opening a chat the
distance from the bottom edge went 4886 pt, 0, 6 pt, 0 within 60 ms: the estimate grew by 6 pt after the view had
reached the bottom. Without a handler the last row would stay 6 pt short. `Transcript` scrolls to the bottom
again when the content or viewport height changes while the view was at the bottom.

- Evidence: `onScrollGeometryChange` log of the same demo build, 2026-12-18.
- Confidence: confirmed (2026-12-18) for the 6 pt step. The owner's report of a cut-off last bubble (#18) did not
  reproduce on his own chats or on the demo chats before the change, so the cause of that report is unknown.

## A screenshot of a covered window can be stale after a resize

After the window was resized through the accessibility API while other windows covered it, `mac.py shot`
showed the old transcript position (last bubbles cut off), while the accessibility frames showed the last
message inside the transcript. Check layout from the frames of the elements, and use screenshots for looks only
after the window has had time to redraw.

- Evidence: `shot` and the frames of the static texts for the same window state, 2026-12-18.
- Confidence: likely (2026-12-18). The cause, a window that is not redrawn while covered, was not checked.

## `-demo` shows synthetic chats in Debug builds

`Lightchat -demo` fills the app with invented chats (groups, 1:1, encrypted, pinned, every preview kind) from
`Demo.swift` and never starts a session or reads the Keychain. The file is compiled under `#if DEBUG`, so a Release
build has neither the data nor the argument. Use it for screenshots and journeys; the owner agreed to keep it.

- Evidence: demo build launched with `mac.py launch APP -demo`, the accessibility tree listed the ten demo chats,
  2026-12-18.
- Confidence: confirmed (2026-12-18).

## Driving the demo window with `mac.py`

- `mac.py press` cannot select a sidebar row: the identifier (the chat ID) sits on the row's `StaticText`, and
  `AXRow` and `AXStaticText` are not in its pressable roles. Setting `AXSelected` on the parent `AXRow` through the
  accessibility API selects the chat without touching the mouse.
- `-AppleInterfaceStyle Light` as a launch argument left the window dark on a dark system. `-NSRequiresAquaSystemAppearance YES`
  gave the light appearance.
- A window of a background app draws its title and toolbar dimmed, so grey titles in `shot` output are not a bug.

- Evidence: `mac.py tree` of the demo window; one shot per argument, 2026-12-18.
- Confidence: likely (2026-12-18). Each was tried once on macOS 27.
