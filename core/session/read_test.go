package session

import (
	"context"
	"errors"
	"reflect"
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	waTypes "go.mau.fi/whatsmeow/types"
)

func readBy(id, sender string, ts int64) ReadMessage {
	return ReadMessage{ID: id, SenderID: sender, Timestamp: ts}
}

func plan(t *testing.T, thread Thread, plainKey int64, known bool, read ...ReadMessage) readPlan {
	t.Helper()
	p, err := planRead(thread, plainKey, known, read, "1")
	if err != nil {
		t.Fatal(err)
	}
	return p
}

func TestAPlainChatIsMarkedReadUpToItsNewestMessage(t *testing.T) {
	chat := Thread{ID: "200", Kind: ThreadGroup, LastActivity: 4000}
	got := plan(t, chat, 0, false, readBy("mid.2", "7", 6000), readBy("mid.1", "8", 5000))
	// Plain times keep their milliseconds, whole seconds included.
	want := &socket.ThreadMarkReadTask{ThreadId: 200, LastReadWatermarkTs: 6000, SyncGroup: 1}
	if !reflect.DeepEqual(got.task, want) || len(got.receipts) != 0 {
		t.Fatalf("got %+v, receipts %+v", got.task, got.receipts)
	}
}

func TestAChatWithNoMessagesIsMarkedReadUpToItsLastActivity(t *testing.T) {
	got := plan(t, Thread{ID: "200", Kind: ThreadDirect, LastActivity: 4321}, 0, false)
	if got.task == nil || got.task.LastReadWatermarkTs != 4321 {
		t.Fatalf("plain: %+v", got.task)
	}
	got = plan(t, Thread{ID: "555", Kind: ThreadDirect, Encrypted: true, LastActivity: 7000}, 1000, true)
	want := &socket.ThreadMarkReadTask{ThreadId: 1000, LastReadWatermarkTs: 7999, SyncGroup: 95}
	if !reflect.DeepEqual(got.task, want) || len(got.receipts) != 0 {
		t.Fatalf("encrypted: %+v, receipts %+v", got.task, got.receipts)
	}
	// Without a plain key there is nothing to send it with.
	got = plan(t, Thread{ID: "555", Kind: ThreadDirect, Encrypted: true, LastActivity: 7000}, 0, false)
	if got.task != nil || len(got.receipts) != 0 {
		t.Fatalf("unknown key: %+v, receipts %+v", got.task, got.receipts)
	}
}

func TestAnEncryptedDirectChatSendsTheTaskAndOneReceiptWithoutSender(t *testing.T) {
	chat := Thread{ID: "555", Kind: ThreadDirect, Encrypted: true, LastActivity: 1000}
	read := []ReadMessage{readBy("a", "555", 5000), readBy("own", "1", 9000), readBy("b", "555", 6000)}

	got := plan(t, chat, 1000, true, read...)
	// The own message gets no receipt but still moves the watermark, and a time
	// without a sub-second part reaches the end of its second.
	want := &socket.ThreadMarkReadTask{ThreadId: 1000, LastReadWatermarkTs: 9999, SyncGroup: 95}
	if !reflect.DeepEqual(got.task, want) {
		t.Fatalf("task = %+v", got.task)
	}
	if got.chat != waTypes.NewJID("555", waTypes.MessengerServer) {
		t.Fatalf("chat = %v", got.chat)
	}
	wantReceipts := []readReceipt{{ids: []waTypes.MessageID{"a", "b"}}}
	if !reflect.DeepEqual(got.receipts, wantReceipts) {
		t.Fatalf("receipts = %+v", got.receipts)
	}

	unknown := plan(t, chat, 0, false, read...)
	if unknown.task != nil || !reflect.DeepEqual(unknown.receipts, wantReceipts) {
		t.Fatalf("unknown key: %+v, receipts %+v", unknown.task, unknown.receipts)
	}
}

func TestAnEncryptedGroupSendsOneReceiptPerSender(t *testing.T) {
	chat := Thread{ID: "1234", Kind: ThreadGroup, Encrypted: true}
	got := plan(t, chat, 0, false,
		readBy("a", "7", 1500), readBy("b", "8", 2500), readBy("mine", "1", 3500), readBy("c", "7", 4500))
	want := []readReceipt{
		{sender: waTypes.NewJID("7", waTypes.MessengerServer), ids: []waTypes.MessageID{"a", "c"}},
		{sender: waTypes.NewJID("8", waTypes.MessengerServer), ids: []waTypes.MessageID{"b"}},
	}
	if got.chat.Server != waTypes.GroupServer || !reflect.DeepEqual(got.receipts, want) {
		t.Fatalf("chat %v, receipts %+v", got.chat, got.receipts)
	}
}

func TestOwnMessagesAloneGetNoReceipt(t *testing.T) {
	got := plan(t, Thread{ID: "555", Kind: ThreadDirect, Encrypted: true}, 0, false, readBy("mine", "1", 1500))
	if len(got.receipts) != 0 {
		t.Fatalf("receipts = %+v", got.receipts)
	}
}

func TestMarkReadNeedsAKnownChatAndAConnection(t *testing.T) {
	r := &runner{inbox: newInbox(), accountID: "1"}
	r.inbox.apply(&table.LSTable{
		LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{
			{ThreadKey: 200, ThreadName: "Group", ThreadType: table.GROUP_THREAD, LastActivityTimestampMs: 5},
		},
		LSVerifyHybridThreadExists: []*table.LSVerifyHybridThreadExists{
			{ThreadKey: 1000, ThreadJID: 555, ThreadType: table.ONE_TO_ONE, LastActivityTimestampMS: 6},
		},
	})
	r.inbox.seen("777", false, 7)
	ctx := context.Background()

	if err := r.markRead(ctx, "999", nil); !errors.Is(err, ErrUnknownThread) {
		t.Errorf("unknown: %v", err)
	}
	for _, id := range []string{"200", "555"} {
		if err := r.markRead(ctx, id, nil); !errors.Is(err, ErrNotConnected) {
			t.Errorf("%s: %v", id, err)
		}
	}
	if err := r.markRead(ctx, "777", []ReadMessage{readBy("a", "777", 7)}); !errors.Is(err, ErrNotConnected) {
		t.Errorf("receipts without the encryption client: %v", err)
	}
	// An encrypted chat with no plain key and no messages has nothing to send.
	if err := r.markRead(ctx, "777", nil); err != nil {
		t.Errorf("nothing to send: %v", err)
	}
}
