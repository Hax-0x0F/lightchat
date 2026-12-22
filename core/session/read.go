package session

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"strconv"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	waTypes "go.mau.fi/whatsmeow/types"
)

// ReadMessage is a message the person has read. Core keeps no messages, so the
// app says what was read, with the IDs and time the message arrived with.
type ReadMessage struct {
	ID        string `json:"id"`
	SenderID  string `json:"sender_id"`
	Timestamp int64  `json:"timestamp_ms"`
}

// readPlan is what marking one chat read sends to Meta, in the order it is sent.
type readPlan struct {
	// task moves the chat's read watermark; nil when there is no thread key or
	// time to send it with.
	task *socket.ThreadMarkReadTask
	// chat and receipts are the read receipts of an encrypted chat's messages,
	// one per sender.
	chat     waTypes.JID
	receipts []readReceipt
}

type readReceipt struct {
	// sender is empty in a direct chat.
	sender waTypes.JID
	ids    []waTypes.MessageID
}

// MarkRead tells Meta that the chat with the given Thread ID has been read, so
// it stops counting as unread on the person's other devices and the other
// participants see the read receipt. read are the messages the app holds that
// were read; with none, the chat's last activity marks how far it was read.
//
// It does what mautrix-meta's HandleMatrixReadReceipt does: a plain chat gets
// a mark-read task, an encrypted chat gets the task for its plain thread key
// when that is known and then the encryption client's receipts.
func (s *Session) MarkRead(ctx context.Context, threadID string, read []ReadMessage) error {
	// A stopping session ends the call too.
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	defer context.AfterFunc(s.ctx, cancel)()
	err := s.r.markRead(ctx, threadID, read)
	if err != nil {
		s.r.log.Warn().Err(err).Msg("Marking a chat read failed")
	}
	return err
}

func (r *runner) markRead(ctx context.Context, threadID string, read []ReadMessage) error {
	thread, ok := r.inbox.lookup(threadID)
	if !ok {
		return fmt.Errorf("%w %q", ErrUnknownThread, threadID)
	}
	r.mu.Lock()
	cli, e2ee, account := r.cli, r.e2ee, r.accountID
	r.mu.Unlock()
	plainKey, known := r.inbox.plainKey(threadID)
	plan, err := planRead(thread, plainKey, known, read, account)
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, sendTimeout)
	defer cancel()

	// A failed task does not stop the receipts: each part clears the chat for
	// someone, and the app tries both again at the next read.
	var errs []error
	if plan.task != nil {
		if cli == nil {
			errs = append(errs, ErrNotConnected)
		} else if err := cli.WaitUntilCanSendMessages(ctx, 15*time.Second); err != nil {
			errs = append(errs, fmt.Errorf("%w: %v", ErrNotConnected, err))
		} else if tbl, err := cli.ExecuteTasks(ctx, plan.task); err != nil {
			errs = append(errs, fmt.Errorf("mark thread read: %w", err))
		} else if tbl != nil && len(tbl.LSHandleFailedTask) > 0 {
			errs = append(errs, fmt.Errorf("mark thread read: %s", tbl.LSHandleFailedTask[0].Message))
		}
	}
	if len(plan.receipts) > 0 {
		if e2ee == nil {
			errs = append(errs, fmt.Errorf("%w: encrypted chats are not connected", ErrNotConnected))
		} else {
			at := time.Now()
			for _, receipt := range plan.receipts {
				if err := e2ee.MarkRead(ctx, receipt.ids, at, plan.chat, receipt.sender); err != nil {
					errs = append(errs, fmt.Errorf("send read receipt: %w", err))
				}
			}
		}
	}
	if err := errors.Join(errs...); err != nil {
		return err
	}
	// Counts only: no thread, sender or message IDs.
	r.log.Info().Bool("encrypted", thread.Encrypted).Bool("thread_task", plan.task != nil).
		Int("receipts", len(plan.receipts)).Msg("Marked a chat read")
	return nil
}

// planRead works out what to send for a chat. plainKey is the plain thread key
// of an encrypted chat, valid when known is true. account is the person's own
// ID: their messages get no receipt.
func planRead(t Thread, plainKey int64, known bool, read []ReadMessage, account string) (readPlan, error) {
	// The watermark is the newest of what was read and the chat's last
	// activity, which covers a chat the app holds no messages of.
	watermark := t.LastActivity
	if t.Encrypted {
		watermark = wholeSecondEnd(watermark)
	}
	for _, m := range read {
		at := m.Timestamp
		if t.Encrypted {
			at = wholeSecondEnd(at)
		}
		watermark = max(watermark, at)
	}

	var plan readPlan
	if !t.Encrypted {
		key, err := strconv.ParseInt(t.ID, 10, 64)
		if err != nil {
			return readPlan{}, fmt.Errorf("%w %q", ErrUnknownThread, t.ID)
		}
		plan.task = markReadTask(key, watermark, syncGroupPlain)
		return plan, nil
	}
	if known {
		plan.task = markReadTask(plainKey, watermark, syncGroupEncrypted)
	}
	jid, err := chatJID(t)
	if err != nil {
		return readPlan{}, err
	}
	plan.chat = jid
	for _, m := range read {
		if m.ID == "" || m.SenderID == "" || m.SenderID == account {
			continue
		}
		var sender waTypes.JID
		if t.Kind == ThreadGroup {
			sender = waTypes.NewJID(m.SenderID, waTypes.MessengerServer)
		}
		i := slices.IndexFunc(plan.receipts, func(r readReceipt) bool { return r.sender == sender })
		if i < 0 {
			i = len(plan.receipts)
			plan.receipts = append(plan.receipts, readReceipt{sender: sender})
		}
		plan.receipts[i].ids = append(plan.receipts[i].ids, m.ID)
	}
	return plan, nil
}

func markReadTask(key, watermark, syncGroup int64) *socket.ThreadMarkReadTask {
	if watermark <= 0 {
		return nil
	}
	return &socket.ThreadMarkReadTask{ThreadId: key, LastReadWatermarkTs: watermark, SyncGroup: syncGroup}
}

// wholeSecondEnd moves a time without a sub-second part to the end of its
// second, as mautrix-meta does for encrypted messages: their times are whole
// seconds, and a watermark at the start of one could leave a message unread.
func wholeSecondEnd(ms int64) int64 {
	if ms > 0 && ms%1000 == 0 {
		return ms + 999
	}
	return ms
}
