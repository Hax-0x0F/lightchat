# Journeys

The three paths of the app shell, step by step, with what each step must show. Use it when you change the
sign-in sheet, the chat list or the chat view, or when you run the `apple-ui-check` skill. A journey is done
when every step shows what is listed and a person who has never seen the app can tell what to do next.

Run each journey from zero with `mac.py` (see the `verify` skill), without touching the app's container or
Keychain:

- Sign-in: `mac.py launch APP -signedOut`. The argument exists in Debug builds only. It starts without a session,
  never reads or writes the Keychain, and ignores a completed sign-in.
- Chat list and chat view: `mac.py launch APP -demo`. It shows invented chats and never starts a session. They
  come from a message store in a temporary folder that is new at each launch.
- Two more arguments go with `-demo`. `-demoMessages <count>` adds invented messages and keeps that store for the next
  launch with the same count. `-demoArrivals <seconds>` lets a message arrive in "Lunch Plans" that often.
- Write `-demo YES` when an argument with a value follows. After plain `-demo` macOS takes the value for a file to open,
  and the app may start without a window.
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

3. Launch with `-demo YES -demoHistory needs_pin`: the step after a completed sign-in, when the account has an
   encrypted backup. A sheet titled "Encrypted chats PIN" explains in one paragraph what the PIN is for and
   that it goes to Meta once and is not kept. It has a secure field, "Not Now" and "Restore". Restore stays
   disabled until six digits are in the field, and the field takes digits only.
4. Press "Not Now". The sheet closes and the chat list stays usable. Open Settings (Command-Comma): the
   "Encrypted Chats" section says "Not entered", and "Enter PIN…" brings the sheet back over the main window.
5. Launch with `-demoHistory wrong_pin`: the sheet shows "Wrong PIN. 2 attempts left." in red under the empty
   field. With `-demoHistory pin_limit`, `unavailable` or `failed` it shows what happened and one button, "OK",
   and Settings no longer offers "Enter PIN…". `restoring` shows a spinner and "Close".

Not run: the web view after the button, a completed sign-in, and a real PIN. They need the real account. The
owner runs that step.

## 2. Chat list

Goal: a person finds the chat they want, sees which ones have news, and opens it.

1. Launch with `-demo`. The sidebar lists ten chats, newest first. No chat is selected and the detail pane says
   "No Chat Selected" with a hint.
2. Read the rows. Each shows the avatar with initials, the name, the time or day of the last activity and a
   one- or two-line preview. The previews cover every kind: your own message ("You: "), a sender's first name in a
   group, an attachment and an encrypted message in italics, a reaction, a long text cut at two lines, and a
   chat with no preview. A chat without a name reads "Unnamed Chat".
3. Unread chats show a semibold name and a count badge (Anna Kowalska 2, Weekend Hike 1).
4. Select a chat. The row highlights, its unread count disappears and the chat opens at the right.

## 3. Chat view

Goal: a person reads a chat, sees who wrote what, and finds the field to answer in.

1. Select "Weekend Hike" (a group). The title shows the participant count under it. The pinned message sits in a
   bar under the title, with a pin icon. The transcript starts at the newest message. Time rows separate
   messages far apart, with the day when it changes. Other senders' bubbles lead and carry the sender's name above
   the first bubble of a run. Your bubbles trail in the accent colour.
2. Scroll up in the transcript. Messages move under the bottom field only. No bubble shows through the pinned
   bar. The transcript is cut at the bar's lower edge.
3. Select "Anna Kowalska" (1:1). The title has no subtitle and no sender names appear.
4. Type a draft of several lines into the field. The field grows to six lines at most, the last message stays
   in view and the transcript does not jump. The check never sends it.
5. Select "Family" (no messages in the store). The pane shows "No New Messages" with a hint, and the field is
   still there.
6. Select "Lunch Plans" (130 messages, more than two pages) and scroll to the top. Each older page appears before
   the top is reached, and the text on screen does not jump when it comes in. The first message starts with "1.".
   Record it and look at a motion strip.
7. Do the same with `-demo YES -demoArrivals 4`. A message that arrives while you are scrolled up does not move the text.

The field has no send button: Return sends. A person learns this by trying. Nothing on screen says it.
