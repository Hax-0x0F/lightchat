package session

import (
	"context"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/mautrix-meta/pkg/messagix/methods"
	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waCommon"
	"go.mau.fi/whatsmeow/proto/waConsumerApplication"
	"go.mau.fi/whatsmeow/proto/waMsgApplication"
	waTypes "go.mau.fi/whatsmeow/types"
	"google.golang.org/protobuf/proto"
)

// Errors Send returns. The app shows them next to the unsent text.
var (
	ErrNotConnected  = errors.New("not connected")
	ErrUnknownThread = errors.New("unknown chat")
	ErrEmptyText     = errors.New("message is empty")
	ErrNotConfirmed  = errors.New("Meta did not confirm the message")
)

// sendTimeout bounds one send, including the wait to be allowed to send.
const sendTimeout = 45 * time.Second

// Send sends text to the chat with the given Thread ID and returns the sent
// message. The caller shows it from the return value; the same message is not
// emitted as an Event, and the echo Meta delivers carries the same ID, so a
// consumer that keys messages by ID shows it once.
//
// Plain chats go through a messagix socket task, encrypted ones through the
// encryption client, as mautrix-meta's HandleMatrixMessage does.
func (s *Session) Send(ctx context.Context, threadID, text string) (*Message, error) {
	// A stopping session ends the send too.
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	defer context.AfterFunc(s.ctx, cancel)()
	return s.r.send(ctx, threadID, text)
}

func (r *runner) send(ctx context.Context, threadID, text string) (*Message, error) {
	if strings.TrimSpace(text) == "" {
		return nil, ErrEmptyText
	}
	thread, ok := r.inbox.lookup(threadID)
	if !ok {
		return nil, fmt.Errorf("%w %q", ErrUnknownThread, threadID)
	}
	ctx, cancel := context.WithTimeout(ctx, sendTimeout)
	defer cancel()
	r.mu.Lock()
	cli, e2ee, account := r.cli, r.e2ee, r.accountID
	r.mu.Unlock()
	otid := methods.GenerateEpochID()
	if thread.Encrypted {
		if e2ee == nil {
			return nil, fmt.Errorf("%w: encrypted chats are not connected", ErrNotConnected)
		}
		return r.sendEncrypted(ctx, e2ee, thread, text, otid, account)
	}
	if cli == nil {
		return nil, ErrNotConnected
	}
	return r.sendPlain(ctx, cli, thread, text, otid, account)
}

// whatsAppMessageID derives the encrypted message ID from the offline
// threading ID, the way mautrix-meta's makeWAMessageID does.
func whatsAppMessageID(otid int64) waTypes.MessageID {
	const webStanzaIDPlatformBits = 0x1f << 17
	return strconv.FormatInt(otid&^webStanzaIDPlatformBits, 10)
}

func chatJID(t Thread) (waTypes.JID, error) {
	if _, err := strconv.ParseUint(t.ID, 10, 64); err != nil {
		return waTypes.JID{}, fmt.Errorf("%w %q", ErrUnknownThread, t.ID)
	}
	server := waTypes.MessengerServer
	if t.Kind == ThreadGroup {
		server = waTypes.GroupServer
	}
	return waTypes.NewJID(t.ID, server), nil
}

func textMessage(text string) *waConsumerApplication.ConsumerApplication {
	return &waConsumerApplication.ConsumerApplication{
		Payload: &waConsumerApplication.ConsumerApplication_Payload{
			Payload: &waConsumerApplication.ConsumerApplication_Payload_Content{
				Content: &waConsumerApplication.ConsumerApplication_Content{
					Content: &waConsumerApplication.ConsumerApplication_Content_MessageText{
						MessageText: &waCommon.MessageText{Text: proto.String(text)},
					},
				},
			},
		},
	}
}

func (r *runner) sendEncrypted(ctx context.Context, e2ee *whatsmeow.Client, t Thread, text string, otid int64, account string) (*Message, error) {
	jid, err := chatJID(t)
	if err != nil {
		return nil, err
	}
	id := whatsAppMessageID(otid)
	resp, err := e2ee.SendFBMessage(ctx, jid, textMessage(text), &waMsgApplication.MessageApplication_Metadata{},
		whatsmeow.SendRequestExtra{ID: id})
	if err != nil {
		return nil, fmt.Errorf("send encrypted message: %w", err)
	}
	msg := &Message{ID: id, ThreadID: t.ID, SenderID: account, Text: text, Timestamp: resp.Timestamp.UnixMilli(), Encrypted: true, previewKind: PreviewText}
	r.markActive(msg)
	return msg, nil
}

func (r *runner) sendPlain(ctx context.Context, cli *messagix.Client, t Thread, text string, otid int64, account string) (*Message, error) {
	key, err := strconv.ParseInt(t.ID, 10, 64)
	if err != nil {
		return nil, fmt.Errorf("%w %q", ErrUnknownThread, t.ID)
	}
	task := &socket.SendMessageTask{
		ThreadId:         key,
		Otid:             otid,
		Source:           table.MESSENGER_INBOX_IN_THREAD,
		InitiatingSource: table.FACEBOOK_INBOX,
		SendType:         table.TEXT,
		SyncGroup:        syncGroupPlain,
		Text:             text,
	}
	if err := cli.WaitUntilCanSendMessages(ctx, 15*time.Second); err != nil {
		return nil, fmt.Errorf("%w: %v", ErrNotConnected, err)
	}
	tbl, err := cli.ExecuteTasks(ctx, task)
	if err != nil {
		return nil, fmt.Errorf("send message: %w", err)
	}
	msg, err := confirmedMessage(tbl, otid)
	if err != nil {
		return nil, err
	}
	msg.ThreadID, msg.SenderID, msg.Text, msg.previewKind = t.ID, account, text, PreviewText
	r.markActive(msg)
	return msg, nil
}

// markActive moves the chat up the list after we sent m into it, makes m its
// preview, and tells the app. Meta's echo is not enough: for a plain chat it
// updates the thread only with a later sync table, and an encrypted chat gets
// no echo on this device.
func (r *runner) markActive(m *Message) {
	if r.inbox.noteMessage(m) {
		r.emitThreads()
	}
}

// confirmedMessage reads the server's answer to a send: the table replaces the
// optimistic message of the given offline threading ID with the real one.
func confirmedMessage(tbl *table.LSTable, otid int64) (*Message, error) {
	if tbl == nil {
		return nil, fmt.Errorf("%w: no response", ErrNotConfirmed)
	}
	want := strconv.FormatInt(otid, 10)
	for _, m := range tbl.LSReplaceOptimsiticMessage {
		if m.OfflineThreadingId != want {
			continue
		}
		ts, err := methods.ParseMessageID(m.MessageId)
		if err != nil {
			return nil, fmt.Errorf("%w: message ID %q: %v", ErrNotConfirmed, m.MessageId, err)
		}
		return &Message{ID: m.MessageId, Timestamp: ts}, nil
	}
	for _, f := range tbl.LSMarkOptimisticMessageFailed {
		return nil, fmt.Errorf("%w: %s", ErrNotConfirmed, f.Message)
	}
	for _, f := range tbl.LSHandleFailedTask {
		return nil, fmt.Errorf("%w: %s", ErrNotConfirmed, f.Message)
	}
	return nil, fmt.Errorf("%w: response has no message ID", ErrNotConfirmed)
}
