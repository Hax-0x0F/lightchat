---
name: verify
description: Use before committing a change to the app's behaviour, to run the app and exercise the change end to end. Covers starting the app, reaching the changed flow, the evidence to collect and the report.
---

# Verify a change in the running app

Tests show that the code does what its tests say. This run shows that the feature works for a user.

Drive the app only through `.baseline/mac.py`: it never takes the user's screen, mouse or keyboard. Each step
below was run once on macOS 27 on 2026-12-18. When a step fails at random, fix the step here: a check that
fails at random stops being run.

1. Build a Debug app into a fresh derived-data folder in your scratchpad:

   ```sh
   scripts/build-core.sh
   swift/LightStore/build-sqlcipher.sh
   dd=$(mktemp -d)
   xcodebuild -project app/Lightchat/Lightchat.xcodeproj -scheme Lightchat -configuration Debug \
       -destination 'platform=macOS' -derivedDataPath "$dd" build
   app="$dd/Build/Products/Debug/Lightchat.app"
   ```

   Leave out `CODE_SIGNING_ALLOWED=NO`. With `app/Lightchat/Config/Signing.local.xcconfig` present the build is
   signed, so a session run does not show a Keychain prompt on the user's screen. Without that file the build
   is ad-hoc. Then use `-demo` only, because a session run would ask for Keychain access. The Xcode MCP
   `BuildProject` may fail on this project with "Workspace may be closing". `xcodebuild` works.

2. Start the app and wait for its window:

   ```sh
   pid=$(python3 -I .baseline/mac.py launch "$app" -demo)
   python3 -I .baseline/mac.py windows "$pid"   # ready when a window is listed
   ```

   `-demo` shows invented chats from `Demo.swift` (groups, 1:1, encrypted, pinned, every preview kind) and never
   starts a session. Use it unless the change needs real data. Without `-demo` the app opens the owner's real
   session: the user agrees first, nothing is ever sent, and screenshots go to the scratchpad or `work/`,
   never the repo. For the light appearance add `-NSRequiresAquaSystemAppearance YES`.
   `-AppleInterfaceStyle Light` has no effect.

3. Reach the change. `python3 -I .baseline/mac.py tree "$pid"` lists the sidebar. `mac.py press` cannot select
   a sidebar row, because the chat ID sits on the row's static text. Select the chat by setting `AXSelected` on
   its `AXRow` through System Events. Take the element path from the tree, for example:

   ```sh
   osascript -e 'tell application "System Events" to tell (first process whose unix id is '"$pid"') to ¬
       set value of attribute "AXSelected" of row 2 of outline 1 of scroll area 1 of group 1 of ¬
       splitter group 1 of group 1 of window 1 to true'
   ```

   The path in this example is a placeholder: copy the real one from `tree`.

4. Exercise the changed flow as a user would, and one way it can fail. When the change touches a journey in
   `docs/journeys.md`, run that journey from zero (no saved state), not only the changed screen. Keep the
   evidence of each step:
   - `python3 -I .baseline/mac.py shot "$pid" Lightchat` saves a screenshot of the window, even when other
     windows cover it. A covered window can show a stale layout after a resize, so check layout from the
     element frames in `tree` (`docs/findings/app-ui.md`).
   - A background window draws its title and toolbar dimmed. A grey title in a shot is not a bug.
   - The app log is `~/Library/Containers/<app ID>/Data/Library/Logs/lightcore.log`. Reading it from Terminal
     can show macOS's app-data prompt, so read it only when needed.

5. Stop what you started: `python3 -I .baseline/mac.py quit "$pid"`, then delete `$dd`.

Report the steps you ran and what each one showed. Do not report success without them. If the app cannot
start, report that and why: it is a result too.
