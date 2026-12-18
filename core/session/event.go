package session

import (
	"strconv"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

// EventType names what an Event reports. The values are part of the JSON
// contract with the Swift app (swift/LightCore/Sources/LightCore/Event.swift).
type EventType string

const (
	EventAccount            EventType = "account"
	EventThreads            EventType = "threads"
	EventMessage            EventType = "message"
	EventUnpinned           EventType = "unpinned"
	EventHistory            EventType = "history"
	EventConnected          EventType = "connected"
	EventEncryptedConnected EventType = "encrypted_connected"
	EventDisconnected       EventType = "disconnected"
	EventError              EventType = "error"
	EventStopped            EventType = "stopped"
)

// Event is one thing that happened in a session.
type Event struct {
	Type    EventType `json:"type"`
	Account *Account  `json:"account,omitempty"`
	Threads []Thread  `json:"threads,omitempty"`
	Message *Message  `json:"message,omitempty"`
	// ThreadID names the chat an EventUnpinned is about.
	ThreadID string `json:"thread_id,omitempty"`
	// History is where restoring encrypted history stands, for EventHistory.
	History *History `json:"history,omitempty"`
	// Error is the reason of an EventError, or of an EventHistory that failed.
	Error string `json:"error,omitempty"`
}

// Account is the logged-in user.
type Account struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}

// ThreadKind separates chats the way the interface shows them.
type ThreadKind string

const (
	ThreadDirect ThreadKind = "direct"
	ThreadGroup  ThreadKind = "group"
	ThreadOther  ThreadKind = "other"
)

// Thread is a chat as the thread list shows it. IDs are strings and match
// Message.ThreadID: plain chats use Meta's numeric thread key; encrypted chats,
// and plain threads Meta maps to an encrypted one, use the JID user of the peer
// or group, which is what encrypted messages carry. Name is the thread's own
// name or, for a direct chat, the contact's name; empty when neither is known.
type Thread struct {
	ID           string     `json:"id"`
	Name         string     `json:"name"`
	Kind         ThreadKind `json:"kind"`
	Encrypted    bool       `json:"encrypted"`
	LastActivity int64      `json:"last_activity_ms"`
	// Preview is the chat's last message as the chat list shows it; nil until
	// Meta or a message says what it is.
	Preview *Preview `json:"preview,omitempty"`
	// Participants are the people in the chat, the own account included; the
	// app recognizes it by Account.ID. Empty while unknown.
	Participants []Participant `json:"participants,omitempty"`
}

// PreviewKind says what a chat's last message is. The app localizes every
// kind but PreviewText.
type PreviewKind string

const (
	PreviewText          PreviewKind = "text"
	PreviewAttachment    PreviewKind = "attachment"
	PreviewUndecryptable PreviewKind = "undecryptable"
	PreviewOther         PreviewKind = "other"
)

// Preview is a one-line summary of a chat's last message. Text is set for
// PreviewText and may carry Meta's own wording for other kinds, such as a
// group change; SenderID is empty when Meta did not say who sent it.
type Preview struct {
	Text     string      `json:"text,omitempty"`
	SenderID string      `json:"sender_id,omitempty"`
	Kind     PreviewKind `json:"kind"`
}

// Participant is one person in a chat. Name is empty when no contact record
// named them.
type Participant struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}

// Message is one received or synced message.
type Message struct {
	ID            string `json:"id"`
	ThreadID      string `json:"thread_id"`
	SenderID      string `json:"sender_id"`
	Text          string `json:"text"`
	Timestamp     int64  `json:"timestamp_ms"`
	Encrypted     bool   `json:"encrypted"`
	Undecryptable bool   `json:"undecryptable,omitempty"`
	// Pinned marks the message the chat has pinned. Meta delivers it in the
	// sync even when it is old, so it does not belong in the transcript.
	Pinned bool `json:"pinned,omitempty"`
	// History marks a message restored from the encrypted backup with the
	// history PIN: old, already read, and not a reason to notify.
	History bool `json:"history,omitempty"`

	// previewKind is what the message shows as in the chat list; empty for
	// messages that do not replace the preview, such as reactions and edits.
	previewKind PreviewKind
}

// preview is the chat-list line for m, or nil when m does not replace it.
func (m *Message) preview() *Preview {
	if m.Pinned || m.previewKind == "" {
		return nil
	}
	p := &Preview{Kind: m.previewKind, SenderID: m.SenderID}
	if m.previewKind == PreviewText {
		p.Text = m.Text
	}
	return p
}

func threadKind(t table.ThreadType) (ThreadKind, bool) {
	switch t {
	case table.ONE_TO_ONE, table.CARRIER_MESSAGING_ONE_TO_ONE:
		return ThreadDirect, false
	case table.ENCRYPTED_OVER_WA_ONE_TO_ONE, table.TINCAN_ONE_TO_ONE, table.TINCAN_ONE_TO_ONE_DISAPPEARING:
		return ThreadDirect, true
	case table.GROUP_THREAD, table.CARRIER_MESSAGING_GROUP, table.COMMUNITY_GROUP:
		return ThreadGroup, false
	case table.ENCRYPTED_OVER_WA_GROUP, table.TINCAN_GROUP_DISAPPEARING:
		return ThreadGroup, true
	default:
		return ThreadOther, false
	}
}

// messagesFrom lists the messages in tbl, marking the ones p says are pinned.
func messagesFrom(tbl *table.LSTable, p *pins) []*Message {
	if tbl == nil {
		return nil
	}
	out := make([]*Message, 0, len(tbl.LSInsertMessage)+len(tbl.LSUpsertMessage)+len(tbl.LSDeleteThenInsertMessage))
	attached := attachedMessages(tbl)
	add := func(id string, thread, sender int64, text string, ts int64, admin bool) {
		m := plainMessage(id, thread, sender, text, ts)
		m.previewKind = plainPreviewKind(text, admin, attached[id])
		out = append(out, m)
	}
	for _, m := range tbl.LSDeleteThenInsertMessage {
		add(m.MessageId, m.ThreadKey, m.SenderId, m.Text, m.TimestampMs, m.IsAdminMessage)
	}
	for _, m := range tbl.LSInsertMessage {
		add(m.MessageId, m.ThreadKey, m.SenderId, m.Text, m.TimestampMs, m.IsAdminMessage)
	}
	for _, m := range tbl.LSUpsertMessage {
		add(m.MessageId, m.ThreadKey, m.SenderId, m.Text, m.TimestampMs, m.IsAdminMessage)
	}
	if p != nil {
		for _, m := range out {
			if key, err := strconv.ParseInt(m.ThreadID, 10, 64); err == nil && p.isPinned(key, m.ID) {
				m.Pinned = true
			}
		}
	}
	return out
}

// attachedMessages names the messages tbl carries an attachment for.
func attachedMessages(tbl *table.LSTable) map[string]bool {
	out := make(map[string]bool)
	for _, a := range tbl.LSInsertAttachment {
		out[a.MessageId] = true
	}
	for _, a := range tbl.LSInsertBlobAttachment {
		out[a.MessageId] = true
	}
	for _, a := range tbl.LSInsertStickerAttachment {
		out[a.MessageId] = true
	}
	for _, a := range tbl.LSInsertXmaAttachment {
		out[a.MessageId] = true
	}
	return out
}

func plainPreviewKind(text string, admin, attachment bool) PreviewKind {
	switch {
	case admin:
		return PreviewOther
	case text != "":
		return PreviewText
	case attachment:
		return PreviewAttachment
	default:
		return PreviewOther
	}
}

func plainMessage(id string, thread, sender int64, text string, ts int64) *Message {
	return &Message{
		ID:        id,
		ThreadID:  strconv.FormatInt(thread, 10),
		SenderID:  strconv.FormatInt(sender, 10),
		Text:      text,
		Timestamp: ts,
	}
}
