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

## A bar in `safeAreaInset` lets the transcript scroll under it

The pinned bar was a `safeAreaInset(edge: .top)` with a `.bar` background. The scroll view extends under such an
inset, and `.bar` is a material, so the time row and bubbles that scrolled under it showed through the bar
(reported on the owner's session). `ChatView` now puts the bar in a `VStack` above the transcript with an opaque
`.windowBackground`. The scroll view starts below the bar and cuts a bubble at the bar's lower edge. The composer
stays a translucent `safeAreaBar`: the transcript does scroll under it, which is what a material is for.

- Evidence: demo build, "Weekend Hike" scrolled to scroll bar 0.5 through the accessibility API; the shot before
  the change shows a time row inside the bar's area, the shot after shows only the pinned text there,
  2026-12-18.
- Confidence: confirmed (2026-12-18) in the dark appearance. The light appearance was checked in the final matrix.

## `-signedOut` shows the sign-in sheet without touching the Keychain

`Lightchat -signedOut` starts without a session in Debug builds, so the sign-in sheet can be checked on a Mac that
holds a real session. The flag also makes `signIn` and `signOut` skip the Keychain, so a stray click through the
web view cannot replace the stored session. Release builds have no such argument.

- Evidence: launched with `mac.py launch APP -signedOut`; the accessibility tree listed a `Sheet` with the sign-in
  button, 2026-12-18.
- Confidence: confirmed (2026-12-18). A completed sign-in under the flag was not tried, on purpose.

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

## `-demoHistory` shows the encrypted chats PIN sheet in each state

`Lightchat -demo -demoHistory <state>` feeds one history event into the demo model, so the PIN sheet and the
Settings status show without a session or a PIN. States: `needs_pin`, `wrong_pin` (two attempts left),
`restoring`, `restored`, `pin_limit`, `unavailable`, `failed`. A state that follows a submitted PIN opens the sheet
at once. The demo forgets an earlier Not Now at launch. The code is Debug only, like `-demo`.

- Evidence: demo builds launched with `mac.py launch`; the accessibility tree listed the sheet, its field and
  buttons, 2026-12-19. Screenshots: `work/screens/pin-prompt/` in the main checkout.
- Confidence: confirmed (2026-12-19) for the sheet, Not Now and the way back from Settings. A real `needs_pin`
  from core was not run here.

## Settings needs a window ID for a screenshot

`mac.py shot` always captures the app's first window, whatever NAME says. A sheet is inside the main window's
shot. The Settings window needs a capture of one window by its ID, which `mac.py windows` lists.

- Evidence: `shot PID "Lightchat Settings"` returned the main window, 2026-12-19.
- Confidence: confirmed (2026-12-19).

## The app's unit tests run inside the app

`LightchatTests` has the app as its host, so the app starts first and builds its own `AppModel`. Without a guard that
model would read the Keychain and start the owner's session. `AppModel` skips both when `XCTestConfigurationFilePath`
or `XCTestBundlePath` is set, and a test checks that the guard sees the run. Tests build their own models with a
private `UserDefaults` suite and a fake session.

- Evidence: 10 tests passed through Xcode's test action, 2026-12-19; the guard assertion was added after that run.
- Confidence: likely (2026-12-19). Which of the two variables Xcode sets was not checked; either one is enough.
