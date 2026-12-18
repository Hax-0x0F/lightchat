# 0003: Scope of the first version

- Status: accepted
- Date: 2026-12-18

## Context

The app exists because the Messenger web page takes about 1.1 GB in the background
([findings](../findings/baseline-memory.md)). The user chose the scope below in two rounds of questions on
2026-12-18.

## Decision

- Guiding principle: a small, steady memory footprint wins when goals conflict. Anything that holds much
  memory, such as a web view for link previews or the whole history in RAM, is left out or loaded on demand.
- Native look and behaviour: SwiftUI and AppKit, following Apple's Human Interface Guidelines.
- Presence: a window and a Dock icon with the unread count, like Mail or Messages. Closing the window keeps
  the app running.
- Platform: macOS 27 and later only.
- In the first version: text, end-to-end encrypted chats from the start, notifications with quick reply,
  photos and videos (view and send), reactions and replies, playback of voice messages (recording later),
  stickers and GIFs, search, editing and unsending, typing indicators and read receipts.
- Read receipts and the typing indicator are sent by default; Settings can turn off each one separately.

## Consequences

- The first version is large; the roadmap orders it so that a usable chat comes before the rest.
- Search over encrypted chats needs a local copy of the history (ADR 0004).
- Features Messenger renders from Meta's server templates (polls, business templates) are shown simplified
  or not at all when native rendering would cost too much.
- Calls stay out; the user keeps another client for them.
