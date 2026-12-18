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
	Error   string    `json:"error,omitempty"`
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

// Thread is a chat as the thread list shows it. IDs are strings: plain chats
// use Meta's numeric thread key, encrypted chats the peer's or group's JID user.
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

func threadsFrom(tbl *table.LSTable) []Thread {
	if tbl == nil {
		return nil
	}
	out := make([]Thread, 0, len(tbl.LSDeleteThenInsertThread))
	for _, t := range tbl.LSDeleteThenInsertThread {
		kind, encrypted := threadKind(t.ThreadType)
		out = append(out, Thread{
			ID:           strconv.FormatInt(t.ThreadKey, 10),
			Name:         t.ThreadName,
			Kind:         kind,
			Encrypted:    encrypted,
			LastActivity: t.LastActivityTimestampMs,
		})
	}
	return out
}

func messagesFrom(tbl *table.LSTable) []*Message {
	if tbl == nil {
		return nil
	}
	out := make([]*Message, 0, len(tbl.LSInsertMessage)+len(tbl.LSUpsertMessage))
	for _, m := range tbl.LSInsertMessage {
		out = append(out, plainMessage(m.MessageId, m.ThreadKey, m.SenderId, m.Text, m.TimestampMs))
	}
	for _, m := range tbl.LSUpsertMessage {
		out = append(out, plainMessage(m.MessageId, m.ThreadKey, m.SenderId, m.Text, m.TimestampMs))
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
