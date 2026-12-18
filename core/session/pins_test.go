package session

import (
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

func TestPinnedMessageIsMarkedAndTheLatestPinWins(t *testing.T) {
	p := newPins()
	tbl := &table.LSTable{
		LSSetPinnedMessage: []*table.LSSetPinnedMessage{
			{ThreadKey: 7, MessageId: "old", PinnedTimestampMs: 10},
			{ThreadKey: 7, MessageId: "new", PinnedTimestampMs: 20},
		},
		LSUpsertMessage: []*table.LSUpsertMessage{
			{ThreadKey: 7, MessageId: "old", Text: "a", TimestampMs: 1},
			{ThreadKey: 7, MessageId: "new", Text: "b", TimestampMs: 2},
		},
	}
	if got := p.apply(tbl); len(got) != 0 {
		t.Fatalf("unpinned = %v", got)
	}
	var pinned []string
	for _, m := range messagesFrom(tbl, p) {
		if m.Pinned {
			pinned = append(pinned, m.ID)
		}
	}
	if len(pinned) != 1 || pinned[0] != "new" {
		t.Fatalf("pinned = %v", pinned)
	}
}

func TestClearingPinsReportsTheChatUnlessAPinFollows(t *testing.T) {
	p := newPins()
	p.apply(&table.LSTable{LSSetPinnedMessage: []*table.LSSetPinnedMessage{{ThreadKey: 7, MessageId: "a", PinnedTimestampMs: 1}}})
	if got := p.apply(&table.LSTable{LSClearPinnedMessages: []*table.LSClearPinnedMessages{{ThreadKey: 7}}}); len(got) != 1 || got[0] != 7 {
		t.Fatalf("unpinned = %v", got)
	}
	p.apply(&table.LSTable{LSSetPinnedMessage: []*table.LSSetPinnedMessage{{ThreadKey: 8, MessageId: "a", PinnedTimestampMs: 1}}})
	got := p.apply(&table.LSTable{
		LSClearPinnedMessages: []*table.LSClearPinnedMessages{{ThreadKey: 8}},
		LSSetPinnedMessage:    []*table.LSSetPinnedMessage{{ThreadKey: 8, MessageId: "b", PinnedTimestampMs: 2}},
	})
	if len(got) != 0 || !p.isPinned(8, "b") {
		t.Fatalf("unpinned = %v", got)
	}
}
