package session

import (
	"testing"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

func TestInboxNamesDirectChatsFromContacts(t *testing.T) {
	in := newInbox()
	in.apply(&table.LSTable{
		LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{
			{ThreadKey: 100, ThreadType: table.ONE_TO_ONE, LastActivityTimestampMs: 2},
			{ThreadKey: 200, ThreadName: "Group", ThreadType: table.GROUP_THREAD, LastActivityTimestampMs: 1},
		},
		LSVerifyContactRowExists: []*table.LSVerifyContactRowExists{{ContactId: 100, Name: "Ala"}},
	})
	got := in.snapshot()
	if len(got) != 2 || got[0].Name != "Ala" || got[0].Kind != ThreadDirect || got[1].Name != "Group" {
		t.Fatalf("snapshot = %+v", got)
	}
}

func TestInboxUsesTheEncryptedChatIDForMappedThreads(t *testing.T) {
	in := newInbox()
	in.apply(&table.LSTable{
		LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{
			{ThreadKey: 1000000000000004, ThreadType: table.ONE_TO_ONE, LastActivityTimestampMs: 5},
		},
		LSVerifyHybridThreadExists: []*table.LSVerifyHybridThreadExists{
			{ThreadKey: 1000000000000004, ThreadJID: 100000000000001},
		},
		LSVerifyContactRowExists: []*table.LSVerifyContactRowExists{{ContactId: 100000000000001, Name: "Ana"}},
	})
	got := in.snapshot()
	if len(got) != 1 || got[0].ID != "100000000000001" || !got[0].Encrypted || got[0].Name != "Ana" {
		t.Fatalf("snapshot = %+v", got)
	}
	// A message in that encrypted chat must not add a second entry, but it
	// moves the chat's time, so the list changed and must be sent again.
	if !in.seen("100000000000001", false, 9) {
		t.Fatal("seen did not report the newer time of a mapped thread")
	}
	if got := in.snapshot(); len(got) != 1 || got[0].LastActivity != 9 {
		t.Fatalf("after seen: %+v", got)
	}
}

func TestInboxListsEncryptedChatsKnownOnlyFromMessages(t *testing.T) {
	in := newInbox()
	if !in.seen("100000000000002", false, 7) {
		t.Fatal("seen did not add the chat")
	}
	got := in.snapshot()
	if len(got) != 1 || got[0].ID != "100000000000002" || !got[0].Encrypted || got[0].Kind != ThreadDirect {
		t.Fatalf("snapshot = %+v", got)
	}
	if in.seen("not-a-number", false, 8) {
		t.Fatal("seen accepted a non-numeric JID user")
	}
}

func TestInboxLeavesOutFolders(t *testing.T) {
	in := newInbox()
	in.apply(&table.LSTable{LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{
		{ThreadKey: 1, ThreadType: table.FOLDER},
		{ThreadKey: 2, ThreadType: table.GROUP_THREAD},
	}})
	if got := in.snapshot(); len(got) != 1 || got[0].ID != "2" {
		t.Fatalf("snapshot = %+v", got)
	}
}

func TestInboxListsHybridThreadsFromTheMessagesPage(t *testing.T) {
	in := newInbox()
	in.apply(&table.LSTable{
		LSUpdateOrInsertThread: []*table.LSUpdateOrInsertThread{
			{ThreadKey: 300, ThreadType: table.ONE_TO_ONE, LastActivityTimestampMs: 4},
		},
		LSVerifyHybridThreadExists: []*table.LSVerifyHybridThreadExists{
			{ThreadKey: 300, ThreadJID: 400, ThreadType: table.ONE_TO_ONE, LastActivityTimestampMS: 6},
			{ThreadKey: 500, ThreadJID: 600, ThreadType: table.ONE_TO_ONE, LastActivityTimestampMS: 3},
		},
		LSVerifyContactRowExists: []*table.LSVerifyContactRowExists{{ContactId: 400, Name: "Cyd"}},
	})
	got := in.snapshot()
	if len(got) != 2 {
		t.Fatalf("snapshot = %+v", got)
	}
	if got[0].ID != "400" || got[0].Name != "Cyd" || !got[0].Encrypted || got[0].LastActivity != 6 {
		t.Errorf("first = %+v", got[0])
	}
	if got[1].ID != "600" || !got[1].Encrypted || got[1].Name != "" {
		t.Errorf("second = %+v", got[1])
	}
}

func TestInboxUpsertKeepsKnownFields(t *testing.T) {
	in := newInbox()
	in.apply(&table.LSTable{LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{
		{ThreadKey: 1, ThreadName: "Name", ThreadType: table.GROUP_THREAD, LastActivityTimestampMs: 5},
	}})
	if in.apply(&table.LSTable{LSUpdateOrInsertThread: []*table.LSUpdateOrInsertThread{{ThreadKey: 1}}}) {
		t.Error("an empty update reported a change")
	}
	if got := in.snapshot(); got[0].Name != "Name" || got[0].Kind != ThreadGroup || got[0].LastActivity != 5 {
		t.Fatalf("snapshot = %+v", got)
	}
}

func TestInboxKnowsThePlainKeyOfAMappedChatOnly(t *testing.T) {
	in := newInbox()
	in.apply(&table.LSTable{LSVerifyHybridThreadExists: []*table.LSVerifyHybridThreadExists{
		{ThreadKey: 1000, ThreadJID: 555, ThreadType: table.ONE_TO_ONE, LastActivityTimestampMS: 1},
	}})
	in.seen("777", false, 2)
	if key, ok := in.plainKey("555"); !ok || key != 1000 {
		t.Errorf("mapped chat: %d, %v", key, ok)
	}
	for _, id := range []string{"777", "1000", "junk"} {
		if key, ok := in.plainKey(id); ok {
			t.Errorf("%s: plain key %d, want none", id, key)
		}
	}
}
