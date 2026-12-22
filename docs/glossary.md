# Glossary

One word for each idea, in docs, code and interface text. Add a term here before you use a new one. When the
list grows, split it into pages under `docs/glossary/` linked from this file, one per area, with the same entries.
`.baseline/check_repo.py` fails when an interface string or a product doc (`docs/`, READMEs) uses a word
that an entry lists under Avoid. A Markdown line that must quote one carries the comment `<!-- glossary: allow -->`.

Each entry is a third-level heading with these lines:

- **Status:** decided (the user chose it), in use (the docs use it consistently), undecided (the user
  chooses, so use the English term and report it) or not shown (the interface never names it).
- **Is:** what the term means.
- **Is not:** what it is easily confused with.
- **Avoid:** English words that must not stand for it, comma-separated. They are checked in the docs and
  in the English interface strings.
- **Avoid (pl):** the same for one interface language, named by its code (`pl`, `de`, `pt-BR`). They are
  checked only in that language's interface strings. A rule for `pl` also covers `pl-PL`.
- Optional: the term in each interface language, such as **PL:**.

For example (examples in code blocks are not rules):

```markdown
### Thread

- **Status:** decided
- **PL:** Wątek
- **Is:** a conversation about one matter, with its goal and scope.
- **Is not:** a task in a task tracker.
- **Avoid:** task, ticket
- **Avoid (pl):** zadanie, zgłoszenie
```

## Terms

### Chat

- **Status:** in use
- **Is:** one conversation in the chat list, direct or group, plain or end-to-end encrypted.
- **Is not:** a thread in the code of `core/`, which follows Meta's name for the same thing.
- **Avoid:** conversation
- **PL:** czat

### Sign in

- **Status:** in use
- **Is:** logging in to Facebook through the sign-in sheet, which gives Lightchat a session.
- **Is not:** Meta's login flow in `messagix`, which the docs call login.
- **PL:** zaloguj się

### Participant

- **Status:** decided
- **Is:** a person in a chat, the own account included.
- **Is not:** a contact, which is anyone Meta has a name for.
- **PL:** uczestnik

### Preview

- **Status:** in use
- **Is:** the one- or two-line summary of a chat's last message in the chat list: its text, or a kind such as
  attachment, and its sender.
- **Is not:** Meta's snippet, which is one source of a preview.

### History PIN

- **Status:** decided (2026-12-18): docs and code say history PIN. The interface says Encrypted chats PIN.
- **Interface:** Encrypted chats PIN
- **PL:** PIN czatów szyfrowanych
- **Is:** the six-digit PIN the account owner set in Messenger to protect the end-to-end encrypted backup.
  Entering it once lets Lightchat read encrypted messages sent before its encryption device existed.
- **Is not:** the Facebook password, or a recovery code, which unlocks the same backup without the PIN.
- **Avoid:** passcode

### Encryption device

- **Status:** in use
- **Is:** the end-to-end encryption device Lightchat registers on the account. Its keys are in `e2ee.db`.
- **Is not:** a history device, or the Mac itself.

### History device

- **Status:** not shown
- **Is:** the entry Lightchat adds to the account's encrypted backup after the history PIN is accepted. Its keys
  are in the Keychain and let core read the encrypted message archive.
- **Is not:** an encryption device: it sends and receives nothing.

### Restore

- **Status:** in use
- **Is:** bringing back messages sent before Lightchat's encryption device existed, after the history PIN was
  accepted. The sheet's default button and the status in Settings say it.
- **Is not:** a restore of Lightchat's own data, or a recovery code.
- **Avoid:** import
- **PL:** przywróć

### Message store

- **Status:** not shown
- **Is:** the encrypted database on this Mac that keeps an account's messages and chat list, one file per account
  (`swift/LightStore`).
- **Is not:** the encrypted backup on Meta's servers, or `e2ee.db`, which holds the encryption device's keys.

### Database key

- **Status:** not shown
- **Is:** the 32 random bytes that encrypt the message store. They are in the Keychain, one item per account.
- **Is not:** the history PIN, or the keys of the encryption device or the history device.

### Unread count

- **Status:** in use
- **Is:** how many messages from other people have arrived in a chat since the person last read it here. It is
  in the message store. The Dock badge shows the sum over the listed chats.
- **Is not:** Meta's own count: a chat read on the phone stays unread here until it is opened.
- **PL:** liczba nieprzeczytanych

### Read receipt

- **Status:** in use
- **Is:** what Lightchat sends Meta when the person reads a chat. The chat stops counting as unread on their
  other devices, and the other participants see that it was read.
- **Is not:** the unread count, which Lightchat keeps only on this Mac.
- **PL:** potwierdzenie odczytu

### Attachment

- **Status:** in use
- **Is:** anything a message carries besides its text: a photo, a video, a sticker, a link preview and so on. A
  message can have several.
- **Is not:** only a file. A caption is not an attachment, it is the message's text.
- **PL:** załącznik

### Caption

- **Status:** in use
- **Is:** the text sent with a photo or video. Lightchat treats it as the text of the message.
- **PL:** podpis

### Thumbnail

- **Status:** not shown
- **Is:** the small version of a photo that the transcript shows. The app keeps one per photo in the message store. It is
  the small version Meta sends, or the photo scaled down by the app.
- **Is not:** a preview, which is the summary of a chat's last message, or the full photo, which the app never keeps.

### Media key

- **Status:** not shown
- **Is:** the key that decrypts one file of an encrypted chat. It comes inside the message, so whoever holds the
  message can read the file.
- **Is not:** a key of the encryption device or the history device.

### Signed address

- **Status:** not shown
- **Is:** the address of a file with Meta's signature in it. It works without a login until it expires, so it is
  as secret as the file.

### View-once photo

- **Status:** undecided: the interface uses the English term and a literal translation until the user chooses.
- **PL:** zdjęcie do jednokrotnego wyświetlenia (proposed)
- **Is:** a photo or video whose sender lets the others open it once, or once more as a replay. Lightchat names it and
  cannot open it.
