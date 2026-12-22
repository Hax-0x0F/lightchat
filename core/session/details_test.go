package session

import (
	"testing"

	"github.com/rs/zerolog"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	"go.mau.fi/whatsmeow/proto/waCommon"
	"go.mau.fi/whatsmeow/proto/waConsumerApplication"
	waTypes "go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	"google.golang.org/protobuf/proto"
)

func waJID(user string) waTypes.JID { return waTypes.NewJID(user, waTypes.MessengerServer) }

const ownID = 1

// recordingRunner is a runner that keeps what it emits.
func recordingRunner() (*runner, *[]Event) {
	var got []Event
	r := &runner{inbox: newInbox(), pins: newPins(), log: zerolog.Nop()}
	r.emit = func(e Event) { got = append(got, e) }
	r.inbox.setAccount(ownID, "Me")
	return r, &got
}

func lastThreads(t *testing.T, events []Event) map[string]Thread {
	t.Helper()
	for i := len(events) - 1; i >= 0; i-- {
		if events[i].Type == EventThreads {
			out := make(map[string]Thread)
			for _, th := range events[i].Threads {
				out[th.ID] = th
			}
			return out
		}
	}
	t.Fatal("no threads event")
	return nil
}

func TestDirectChatHasSnippetAndBothParticipants(t *testing.T) {
	r, got := recordingRunner()
	r.applyTable(&table.LSTable{
		LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{
			{ThreadKey: 100, ThreadType: table.ONE_TO_ONE, LastActivityTimestampMs: 5, Snippet: "see you", SnippetSenderContactId: 100},
		},
		LSVerifyContactRowExists: []*table.LSVerifyContactRowExists{{ContactId: 100, Name: "Ala"}},
	})
	th := lastThreads(t, *got)["100"]
	if th.Preview == nil || *th.Preview != (Preview{Text: "see you", SenderID: "100", Kind: PreviewText}) {
		t.Errorf("preview = %+v", th.Preview)
	}
	want := []Participant{{ID: "1", Name: "Me"}, {ID: "100", Name: "Ala"}}
	if !equalParticipants(th.Participants, want) {
		t.Errorf("participants = %+v", th.Participants)
	}
}

func TestGroupParticipantsAndAPreviewThatFollowsNewMessages(t *testing.T) {
	r, got := recordingRunner()
	r.applyTable(&table.LSTable{
		LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{
			{ThreadKey: 200, ThreadName: "Group", ThreadType: table.GROUP_THREAD, LastActivityTimestampMs: 10, Snippet: "old"},
		},
		LSAddParticipantIdToGroupThread: []*table.LSAddParticipantIdToGroupThread{
			{ThreadKey: 200, ContactId: ownID},
			{ThreadKey: 200, ContactId: 101, Nickname: "Bea nick"},
			{ThreadKey: 200, ContactId: 102},
			{ThreadKey: 200, ContactId: 103},
		},
		LSVerifyContactRowExists:        []*table.LSVerifyContactRowExists{{ContactId: 101, Name: "Bea"}},
		LSVerifyContactParticipantExist: []*table.LSVerifyContactParticipantExist{{ContactID: 102, ThreadKey: 200, Name: "Cyd"}},
	})
	th := lastThreads(t, *got)["200"]
	want := []Participant{{ID: "1", Name: "Me"}, {ID: "101", Name: "Bea nick"}, {ID: "102", Name: "Cyd"}, {ID: "103"}}
	if !equalParticipants(th.Participants, want) {
		t.Errorf("participants = %+v", th.Participants)
	}
	if th.Preview == nil || th.Preview.Text != "old" || th.Preview.SenderID != "" {
		t.Errorf("preview = %+v", th.Preview)
	}

	// A new message replaces the snippet and moves the chat's time.
	r.applyTable(&table.LSTable{
		LSInsertMessage: []*table.LSInsertMessage{{MessageId: "m2", ThreadKey: 200, SenderId: 101, Text: "new", TimestampMs: 20}},
	})
	th = lastThreads(t, *got)["200"]
	if th.Preview == nil || *th.Preview != (Preview{Text: "new", SenderID: "101", Kind: PreviewText}) || th.LastActivity != 20 {
		t.Errorf("after a message: %+v, %d", th.Preview, th.LastActivity)
	}

	// A photo without text shows as an attachment; leaving is a group change.
	r.applyTable(&table.LSTable{
		LSInsertMessage:        []*table.LSInsertMessage{{MessageId: "m3", ThreadKey: 200, SenderId: 102, TimestampMs: 30}},
		LSInsertBlobAttachment: []*table.LSInsertBlobAttachment{{MessageId: "m3", ThreadKey: 200}},
	})
	if p := lastThreads(t, *got)["200"].Preview; p == nil || *p != (Preview{SenderID: "102", Kind: PreviewAttachment}) {
		t.Errorf("after a photo: %+v", p)
	}
	r.applyTable(&table.LSTable{
		LSInsertMessage:               []*table.LSInsertMessage{{MessageId: "m4", ThreadKey: 200, SenderId: 103, Text: "left", TimestampMs: 40, IsAdminMessage: true}},
		LSRemoveParticipantFromThread: []*table.LSRemoveParticipantFromThread{{ThreadKey: 200, ParticipantId: 103}},
	})
	th = lastThreads(t, *got)["200"]
	if th.Preview == nil || th.Preview.Kind != PreviewOther || th.Preview.Text != "" {
		t.Errorf("after an admin message: %+v", th.Preview)
	}
	if len(th.Participants) != 3 {
		t.Errorf("after removal: %+v", th.Participants)
	}
}

func TestOlderAndPinnedMessagesKeepThePreview(t *testing.T) {
	r, got := recordingRunner()
	r.applyTable(&table.LSTable{
		LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{
			{ThreadKey: 200, ThreadType: table.GROUP_THREAD, LastActivityTimestampMs: 50, Snippet: "latest"},
		},
		LSSetPinnedMessage: []*table.LSSetPinnedMessage{{ThreadKey: 200, MessageId: "pin", PinnedTimestampMs: 60}},
		LSUpsertMessage: []*table.LSUpsertMessage{
			{MessageId: "pin", ThreadKey: 200, Text: "pinned", TimestampMs: 55},
			{MessageId: "old", ThreadKey: 200, Text: "older", TimestampMs: 40},
		},
	})
	if p := lastThreads(t, *got)["200"].Preview; p == nil || p.Text != "latest" {
		t.Fatalf("preview = %+v", p)
	}
}

func TestEncryptedChatsGetPreviewsAndParticipants(t *testing.T) {
	r, got := recordingRunner()
	// A direct chat Meta moved to encryption, listed under the peer's JID user.
	r.applyTable(&table.LSTable{
		LSUpdateOrInsertThread:     []*table.LSUpdateOrInsertThread{{ThreadKey: 300, ThreadType: table.ONE_TO_ONE, LastActivityTimestampMs: 4}},
		LSVerifyHybridThreadExists: []*table.LSVerifyHybridThreadExists{{ThreadKey: 300, ThreadJID: 400, ThreadType: table.ONE_TO_ONE}},
		LSVerifyContactRowExists:   []*table.LSVerifyContactRowExists{{ContactId: 400, Name: "Dan"}},
	})
	r.encryptedMessage(t.Context(), nil, waJID("400"), false, &Message{
		ID: "e1", ThreadID: "400", SenderID: "400", Text: "hello", Timestamp: 9, Encrypted: true, previewKind: PreviewText,
	})
	th := lastThreads(t, *got)["400"]
	if !th.Encrypted || th.Preview == nil || *th.Preview != (Preview{Text: "hello", SenderID: "400", Kind: PreviewText}) {
		t.Errorf("direct = %+v", th)
	}
	if !equalParticipants(th.Participants, []Participant{{ID: "1", Name: "Me"}, {ID: "400", Name: "Dan"}}) {
		t.Errorf("direct participants = %+v", th.Participants)
	}

	// An encrypted group known only from a message that could not be decrypted.
	r.inbox.seen("500", true, 1)
	r.encryptedMessage(t.Context(), nil, waJID("500"), false, &Message{
		ID: "e2", ThreadID: "500", SenderID: "400", Timestamp: 11, Encrypted: true, Undecryptable: true, previewKind: PreviewUndecryptable,
	})
	if p := lastThreads(t, *got)["500"].Preview; p == nil || *p != (Preview{SenderID: "400", Kind: PreviewUndecryptable}) {
		t.Errorf("group preview = %+v", p)
	}
	if !r.inbox.needsParticipants("500") {
		t.Fatal("an encrypted group without participants does not ask for them")
	}
	if !r.inbox.setParticipants("500", []int64{ownID, 400}) || r.inbox.setParticipants("500", []int64{400, ownID}) {
		t.Error("setParticipants reported the wrong change")
	}
	r.emitThreads()
	if p := lastThreads(t, *got)["500"].Participants; !equalParticipants(p, []Participant{{ID: "1", Name: "Me"}, {ID: "400", Name: "Dan"}}) {
		t.Errorf("group participants = %+v", p)
	}
	if r.inbox.needsParticipants("500") {
		t.Error("a group with participants still asks for them")
	}
}

func TestEncryptedContentKinds(t *testing.T) {
	text := &waConsumerApplication.ConsumerApplication_Content{Content: &waConsumerApplication.ConsumerApplication_Content_MessageText{
		MessageText: &waCommon.MessageText{Text: proto.String("hi")},
	}}
	image := &waConsumerApplication.ConsumerApplication_Content{Content: &waConsumerApplication.ConsumerApplication_Content_ImageMessage{}}
	reaction := &waConsumerApplication.ConsumerApplication_Content{Content: &waConsumerApplication.ConsumerApplication_Content_ReactionMessage{}}
	for _, c := range []struct {
		content *waConsumerApplication.ConsumerApplication_Content
		text    string
		kind    PreviewKind
	}{
		{text, "hi", PreviewText},
		{image, "", PreviewAttachment},
		{reaction, "", ""},
	} {
		evt := &events.FBMessage{Message: &waConsumerApplication.ConsumerApplication{
			Payload: &waConsumerApplication.ConsumerApplication_Payload{
				Payload: &waConsumerApplication.ConsumerApplication_Payload_Content{Content: c.content},
			},
		}}
		if gotText, kind, _ := e2eeContent(evt); gotText != c.text || kind != c.kind {
			t.Errorf("e2eeContent = %q, %q; want %q, %q", gotText, kind, c.text, c.kind)
		}
	}
}

func equalParticipants(a, b []Participant) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}
