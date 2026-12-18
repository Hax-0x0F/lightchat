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
	Error    string `json:"error,omitempty"`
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
	for _, m := range tbl.LSDeleteThenInsertMessage {
		out = append(out, plainMessage(m.MessageId, m.ThreadKey, m.SenderId, m.Text, m.TimestampMs))
	}
	for _, m := range tbl.LSInsertMessage {
		out = append(out, plainMessage(m.MessageId, m.ThreadKey, m.SenderId, m.Text, m.TimestampMs))
	}
	for _, m := range tbl.LSUpsertMessage {
		out = append(out, plainMessage(m.MessageId, m.ThreadKey, m.SenderId, m.Text, m.TimestampMs))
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

func plainMessage(id string, thread, sender int64, text string, ts int64) *Message {
	return &Message{
		ID:        id,
		ThreadID:  strconv.FormatInt(thread, 10),
		SenderID:  strconv.FormatInt(sender, 10),
		Text:      text,
		Timestamp: ts,
	}
}
