# Changelog

Notable changes per release, in the format of [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
`scripts/release.sh` drafts each section from the commits and a person edits it.

## [0.1.0] - 2026-12-18

First usable version: read and write text in every chat of one Messenger account in a native Mac window.

### Added

- Sign in through Facebook's web page; the session stays in the Keychain.
- Every chat in the sidebar, encrypted ones included, with names, the last-message preview, time and
  unread count. The Dock icon shows the total unread count.
- Send and receive text in plain and end-to-end encrypted chats.
- The pinned message in a bar above the transcript.
- Group chats show the sender of each run of messages and the participant count under the title.
- Times between messages and own messages set apart.
- English and Polish interface.
- Closing the window keeps the app running; the Dock icon brings it back.

### Fixed

- The transcript stays at the newest message when messages arrive.
- A chat moves to the top of the list when you send into it.
- Initials come from letters only.

### Known limits

- Encrypted chats show only messages that arrive while the app runs; older history comes in v0.2.
- Messages live in memory only and are gone after a restart.
- Attachments show as a placeholder.
