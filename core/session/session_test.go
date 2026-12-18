package session

import (
	"encoding/json"
	"strings"
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

func TestStartRefusesMissingCookies(t *testing.T) {
	_, err := Start(Config{Cookies: map[string]string{"c_user": "1"}}, func(Event) {}, nil)
	if err == nil || !strings.Contains(err.Error(), "missing") {
		t.Fatalf("want a missing-cookies error, got %v", err)
	}
}

func TestStartRefusesE2EEWithoutDataDir(t *testing.T) {
	cookies := map[string]string{"c_user": "1", "xs": "x", "datr": "d"}
	_, err := Start(Config{Cookies: cookies, E2EE: true}, func(Event) {}, nil)
	if err == nil || !strings.Contains(err.Error(), "data_dir") {
		t.Fatalf("want a data_dir error, got %v", err)
	}
}

func TestThreadKinds(t *testing.T) {
	cases := []struct {
		in        table.ThreadType
		kind      ThreadKind
		encrypted bool
	}{
		{table.ONE_TO_ONE, ThreadDirect, false},
		{table.ENCRYPTED_OVER_WA_ONE_TO_ONE, ThreadDirect, true},
		{table.GROUP_THREAD, ThreadGroup, false},
		{table.ENCRYPTED_OVER_WA_GROUP, ThreadGroup, true},
		{table.MARKETPLACE, ThreadOther, false},
	}
	for _, c := range cases {
		kind, encrypted := threadKind(c.in)
		if kind != c.kind || encrypted != c.encrypted {
			t.Errorf("threadKind(%d) = %s, %v; want %s, %v", c.in, kind, encrypted, c.kind, c.encrypted)
		}
	}
}

func TestMessagesFromReadsEveryMessageTable(t *testing.T) {
	got := messagesFrom(&table.LSTable{
		LSDeleteThenInsertMessage: []*table.LSDeleteThenInsertMessage{{MessageId: "a", ThreadKey: 1, Text: "x"}},
		LSInsertMessage:           []*table.LSInsertMessage{{MessageId: "b", ThreadKey: 1}},
		LSUpsertMessage:           []*table.LSUpsertMessage{{MessageId: "c", ThreadKey: 1}},
	}, nil)
	if len(got) != 3 || got[0].ID != "a" || got[0].Text != "x" {
		t.Fatalf("messagesFrom = %+v", got)
	}
}

// The JSON shape is the contract with swift/LightCore; its tests decode the same text.
func TestEventJSONContract(t *testing.T) {
	tbl := &table.LSTable{
		LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{
			{ThreadKey: 1000000000000003, ThreadName: "Group", ThreadType: table.GROUP_THREAD, LastActivityTimestampMs: 1766052465000, Snippet: "hi", SnippetSenderContactId: 100},
		},
		LSAddParticipantIdToGroupThread: []*table.LSAddParticipantIdToGroupThread{{ThreadKey: 1000000000000003, ContactId: 100}},
		LSVerifyContactRowExists:        []*table.LSVerifyContactRowExists{{ContactId: 100, Name: "Ala"}},
		LSInsertMessage: []*table.LSInsertMessage{
			{MessageId: "mid.1", ThreadKey: 1000000000000003, SenderId: 100, Text: "hi", TimestampMs: 1766052466000},
		},
	}
	in := newInbox()
	in.apply(tbl)
	got, err := json.Marshal([]Event{
		{Type: EventThreads, Threads: in.snapshot()},
		{Type: EventMessage, Message: messagesFrom(tbl, nil)[0]},
		{Type: EventStopped},
	})
	if err != nil {
		t.Fatal(err)
	}
	want := `[{"type":"threads","threads":[{"id":"1000000000000003","name":"Group","kind":"group","encrypted":false,"last_activity_ms":1766052465000,` +
		`"preview":{"text":"hi","sender_id":"100","kind":"text"},"participants":[{"id":"100","name":"Ala"}]}]},` +
		`{"type":"message","message":{"id":"mid.1","thread_id":"1000000000000003","sender_id":"100","text":"hi","timestamp_ms":1766052466000,"encrypted":false}},` +
		`{"type":"stopped"}]`
	if string(got) != want {
		t.Fatalf("JSON contract changed:\n got %s\nwant %s", got, want)
	}
}

// The history event and restored messages; swift/LightCore decodes the same text.
func TestHistoryEventJSONContract(t *testing.T) {
	two := 2
	got, err := json.Marshal([]Event{
		{Type: EventHistory, History: &History{State: HistoryNeedsPIN}},
		{Type: EventHistory, History: &History{State: HistoryWrongPIN, AttemptsRemaining: &two}, Error: "Messenger recovery failed: invalid (2 attempts remaining)"},
		{Type: EventHistory, History: &History{State: HistoryRestored, Chats: 3, Messages: 120}},
		{Type: EventMessage, Message: &Message{ID: "7", ThreadID: "555", SenderID: "1", Text: "old", Timestamp: 1766052466000, Encrypted: true, History: true}},
	})
	if err != nil {
		t.Fatal(err)
	}
	want := `[{"type":"history","history":{"state":"needs_pin"}},` +
		`{"type":"history","history":{"state":"wrong_pin","attempts_remaining":2},"error":"Messenger recovery failed: invalid (2 attempts remaining)"},` +
		`{"type":"history","history":{"state":"restored","chats":3,"messages":120}},` +
		`{"type":"message","message":{"id":"7","thread_id":"555","sender_id":"1","text":"old","timestamp_ms":1766052466000,"encrypted":true,"history":true}}]`
	if string(got) != want {
		t.Fatalf("JSON contract changed:\n got %s\nwant %s", got, want)
	}
}

// LightCore sends the stored history device as base64, the way Swift encodes Data.
func TestConfigReadsTheHistoryDeviceFromTheAppsJSON(t *testing.T) {
	var cfg Config
	if err := json.Unmarshal([]byte(`{"history_device":"aXRlbQ==","history_device_error":"locked"}`), &cfg); err != nil {
		t.Fatal(err)
	}
	if string(cfg.HistoryDevice) != "item" || cfg.HistoryDeviceError != "locked" {
		t.Fatalf("cfg = %q, %q", cfg.HistoryDevice, cfg.HistoryDeviceError)
	}
}
