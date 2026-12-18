package session

import (
	"context"
	"encoding/base64"
	"encoding/binary"
	"errors"
	"strconv"
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix/methods"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	waTypes "go.mau.fi/whatsmeow/types"
)

// metaMessageID builds a message ID in the format ParseMessageID reads.
func metaMessageID(chat, unixMs, txn int64) string {
	payload := make([]byte, 21)
	binary.BigEndian.PutUint64(payload[0:8], uint64(chat))
	var ts [8]byte
	binary.BigEndian.PutUint64(ts[:], uint64(unixMs-methods.MetaEpochMS))
	copy(payload[8:13], ts[3:])
	binary.BigEndian.PutUint64(payload[13:21], uint64(txn))
	return "mid.$c" + base64.RawURLEncoding.EncodeToString(payload)
}

func TestConfirmedMessageTakesTheIDFromTheReplacedOptimisticMessage(t *testing.T) {
	id := metaMessageID(7, 1_800_000_000_000, 9)
	tbl := &table.LSTable{LSReplaceOptimsiticMessage: []*table.LSReplaceOptimsiticMessage{
		{OfflineThreadingId: "1", MessageId: "mid.other"},
		{OfflineThreadingId: "42", MessageId: id},
	}}
	got, err := confirmedMessage(tbl, 42)
	if err != nil || got.ID != id || got.Timestamp != 1_800_000_000_000 {
		t.Fatalf("got %+v, %v", got, err)
	}
}

func TestConfirmedMessageReportsFailures(t *testing.T) {
	for name, tbl := range map[string]*table.LSTable{
		"nil table":          nil,
		"empty":              {},
		"optimistic failure": {LSMarkOptimisticMessageFailed: []*table.LSMarkOptimisticMessageFailed{{OTID: "42", Message: "blocked"}}},
		"task failure":       {LSHandleFailedTask: []*table.LSHandleFailedTask{{OTID: "42", Message: "nope"}}},
		"unparsable ID":      {LSReplaceOptimsiticMessage: []*table.LSReplaceOptimsiticMessage{{OfflineThreadingId: "42", MessageId: "junk"}}},
	} {
		if _, err := confirmedMessage(tbl, 42); !errors.Is(err, ErrNotConfirmed) {
			t.Errorf("%s: err = %v, want ErrNotConfirmed", name, err)
		}
	}
}

func TestWhatsAppMessageIDClearsThePlatformBits(t *testing.T) {
	otid := int64(0x1f<<17 | 0x155)
	if got := whatsAppMessageID(otid); got != strconv.FormatInt(0x155, 10) {
		t.Fatalf("got %s", got)
	}
}

func TestChatJIDUsesTheServerOfTheChatKind(t *testing.T) {
	direct, err := chatJID(Thread{ID: "100000000000001", Kind: ThreadDirect, Encrypted: true})
	if err != nil || direct != waTypes.NewJID("100000000000001", waTypes.MessengerServer) {
		t.Fatalf("direct = %v, %v", direct, err)
	}
	group, err := chatJID(Thread{ID: "1234", Kind: ThreadGroup, Encrypted: true})
	if err != nil || group.Server != waTypes.GroupServer {
		t.Fatalf("group = %v, %v", group, err)
	}
	if _, err := chatJID(Thread{ID: "abc"}); !errors.Is(err, ErrUnknownThread) {
		t.Fatalf("err = %v", err)
	}
}

func TestSendRejectsEmptyTextAndUnknownChats(t *testing.T) {
	r := &runner{inbox: newInbox()}
	r.inbox.apply(&table.LSTable{LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{
		{ThreadKey: 200, ThreadName: "Group", ThreadType: table.GROUP_THREAD},
	}})
	if _, err := r.send(context.Background(), "200", " \n"); !errors.Is(err, ErrEmptyText) {
		t.Errorf("empty: %v", err)
	}
	if _, err := r.send(context.Background(), "999", "hi"); !errors.Is(err, ErrUnknownThread) {
		t.Errorf("unknown: %v", err)
	}
	// Known chat, but the session has not connected yet.
	if _, err := r.send(context.Background(), "200", "hi"); !errors.Is(err, ErrNotConnected) {
		t.Errorf("not connected: %v", err)
	}
}

func TestSendToEncryptedChatNeedsTheEncryptionClient(t *testing.T) {
	r := &runner{inbox: newInbox()}
	r.inbox.seen("555", false, 1)
	if _, err := r.send(context.Background(), "555", "hi"); !errors.Is(err, ErrNotConnected) {
		t.Errorf("err = %v", err)
	}
}

func TestASentMessageMovesAChatUpTheListThroughAMappedThread(t *testing.T) {
	in := newInbox()
	in.apply(&table.LSTable{
		LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{
			{ThreadKey: 1000, ThreadType: table.ONE_TO_ONE, LastActivityTimestampMs: 10},
			{ThreadKey: 200, ThreadName: "Group", ThreadType: table.GROUP_THREAD, LastActivityTimestampMs: 20},
		},
		LSVerifyHybridThreadExists: []*table.LSVerifyHybridThreadExists{{ThreadKey: 1000, ThreadJID: 555}},
	})
	if got := in.snapshot(); got[0].ID != "200" {
		t.Fatalf("before: %+v", got)
	}
	sent := func(thread string, ts int64) bool {
		return in.noteMessage(&Message{ID: "m", ThreadID: thread, SenderID: "1", Text: "hi", Timestamp: ts, previewKind: PreviewText})
	}
	if !sent("555", 30) {
		t.Fatal("a message in the encrypted chat reported no change")
	}
	got := in.snapshot()
	if got[0].ID != "555" || got[0].LastActivity != 30 || got[0].Preview == nil || got[0].Preview.Text != "hi" {
		t.Fatalf("after: %+v", got)
	}
	if sent("555", 30) || sent("555", 5) {
		t.Error("a message that is not newer reported a change")
	}
	if !sent("200", 40) {
		t.Fatal("a message in a plain chat reported no change")
	}
	if sent("999", 50) || sent("junk", 50) {
		t.Error("a message in an unknown chat reported a change")
	}
}

func TestSeenReportsANewerMessageInAMappedThread(t *testing.T) {
	in := newInbox()
	in.apply(&table.LSTable{
		LSDeleteThenInsertThread:   []*table.LSDeleteThenInsertThread{{ThreadKey: 1000, ThreadType: table.ONE_TO_ONE, LastActivityTimestampMs: 10}},
		LSVerifyHybridThreadExists: []*table.LSVerifyHybridThreadExists{{ThreadKey: 1000, ThreadJID: 555}},
	})
	if !in.seen("555", false, 20) {
		t.Error("a newer message in a mapped chat did not report a change")
	}
	if in.seen("555", false, 20) {
		t.Error("the same time reported a change twice")
	}
}
