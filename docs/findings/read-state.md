# Read state

## Marking a chat read takes a thread task, and an encrypted chat also takes receipts

At `v0.2612.0`, `HandleMatrixReadReceipt` in `pkg/connector/handlematrix.go` of mautrix-meta marks a chat read
in two ways, and `core/session/read.go` does the same.

A plain chat gets one `socket.ThreadMarkReadTask` with the thread key, sync group 1 and the time, in
milliseconds, up to which the chat was read.

An encrypted chat gets up to two things. The first is the same task with the chat's plain thread key and sync
group 95. That key is known only for a chat Meta moved from a plain thread
([hybrid threads](messagix.md#encrypted-chats-are-listed-as-hybrid-threads-on-the-messages-page)). The second
is `MarkRead` of the encryption client, whatsmeow, with the message IDs, once per sender and never for own
messages. The sender stays empty in a direct chat. Encrypted message times are whole seconds, so upstream adds
999 ms to the watermark to cover the last message.

So an encrypted chat without a plain key can be marked read only while Lightchat holds messages of it.

- Evidence: source of mautrix-meta `v0.2612.0` and of `receipt.go` in the whatsmeow version `core/go.mod`
  pins, read 2026-12-22. On the owner's account, selecting an unread encrypted one-to-one chat in Lightchat cleared
  its unread mark on the phone, 2026-12-22.
- Confidence: confirmed (2026-12-22) for an encrypted one-to-one chat. Likely for a plain chat and an encrypted
  group, which were not tried live.

## Upstream leaves two cases open

A comment in upstream says community groups may need sync group 104. Lightchat sends them as other plain chats,
which is not checked against a real community group.

whatsmeow sends the receipt as `read-self` when the account's privacy settings turn read receipts off. The
other participants then should not see it.

- Evidence: the same sources, 2026-12-22.
- Confidence: unknown (2026-12-22). Neither case was tried.
