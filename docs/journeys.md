# Journeys

The three paths of the app shell, step by step, with what each step must show. Use it when you change the
sign-in sheet, the chat list or the chat view, or when you run the `apple-ui-check` skill. A journey is done
when every step shows what is listed and a person who has never seen the app can tell what to do next.

Run each journey from zero with `mac.py` (see the `verify` skill), without touching the app's container or
Keychain:

- Sign-in: `mac.py launch APP -signedOut`. The argument exists in Debug builds only. It starts without a session,
  never reads or writes the Keychain, and ignores a completed sign-in.
- Chat list and chat view: `mac.py launch APP -demo`. It shows invented chats and never starts a session.
- Light appearance: add `-NSRequiresAquaSystemAppearance YES`. Dark is the system default on the test Mac.
- Shots are named `<journey>-<step>-<light|dark>`, for example `list-2-dark`.

## 1. Sign-in

Goal: a person who opens Lightchat for the first time knows what the app does and how to connect their account.
The check stops at the sheet. It never signs in.

1. Launch with `-signedOut`. The window shows a sheet with the app's icon, the title, one paragraph and one
   button, "Sign In with Facebook". The sheet says that the password goes only to Facebook. The window behind it
   shows no text that peeks out beside the sheet.
2. The sheet cannot be dismissed with Escape or a click outside. The only controls are the button and the menu
   bar (quit, settings).

Not run: the web view after the button, and a completed sign-in. Both need the real account.

## 2. Chat list

Goal: a person finds the chat they want, sees which ones have news, and opens it.

1. Launch with `-demo`. The sidebar lists ten chats, newest first. No chat is selected and the detail pane says
   "No Chat Selected" with a hint.
2. Read the rows. Each shows the avatar with initials, the name, the time or day of the last activity and a
   one- or two-line preview. The previews cover every kind: your own message ("You: "), a sender's first name in a
   group, an attachment and an encrypted message in italics, a reaction, a long text cut at two lines, and a
   chat with no preview. A chat without a name reads "Unnamed Chat".
3. Unread chats show a semibold name and a count badge (Anna Kowalska 2, Family 1).
4. Select a chat. The row highlights, its unread count disappears and the chat opens at the right.

## 3. Chat view

Goal: a person reads a chat, sees who wrote what, and finds the field to answer in.

1. Select "Weekend Hike" (a group). The title shows the participant count under it. The pinned message sits in a
   bar under the title, with a pin icon. The transcript starts at the newest message. Time rows separate
   messages far apart, with the day when it changes. Other senders' bubbles lead and carry the sender's name above
   the first bubble of a run. Your bubbles trail in the accent colour.
2. Scroll up in the transcript. Messages move under the bottom field only. No bubble shows through the pinned
   bar; the transcript is cut at the bar's lower edge.
3. Select "Anna Kowalska" (1:1). The title has no subtitle and no sender names appear.
4. Type a draft of several lines into the field. The field grows to six lines at most, the last message stays
   in view and the transcript does not jump. The check never sends it.
5. Select "Family" (no messages since launch). The pane shows "No New Messages" with a hint, and the field is
   still there.

The field has no send button: Return sends. A person learns this by trying; nothing on screen says it.
