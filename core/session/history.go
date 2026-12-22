package session

import (
	"bytes"
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"time"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waConsumerApplication"
	"go.mau.fi/whatsmeow/proto/waMsgApplication"
	waTypes "go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	"go.mau.fi/whatsmeow/util/keys"
	"google.golang.org/protobuf/proto"

	"go.mau.fi/mautrix-meta/pkg/messagix/securehistory"
)

// Errors RestoreHistory returns before it starts. Everything after that,
// a wrong history PIN included, arrives as an EventHistory.
var (
	ErrInvalidPIN         = errors.New("the history PIN is six digits")
	ErrNoEncryptionDevice = errors.New("encrypted chats are not connected with an encryption device")
	ErrHistoryBusy        = errors.New("encrypted history is already being restored")
	ErrHistoryRestored    = errors.New("encrypted history is already restored on this Mac")
	// ErrHistoryDeviceUnreadable: the app could not read the stored history
	// device (Config.HistoryDeviceError). Restoring is refused, since a new
	// history device would replace one that may still be stored.
	ErrHistoryDeviceUnreadable = errors.New("the stored history device could not be read")
)

// HistoryState is where restoring encrypted history stands. The values are
// part of the JSON contract with the Swift app.
type HistoryState string

const (
	// HistoryNeedsPIN: the account has a backup and this Mac has no history
	// device yet; RestoreHistory with the history PIN adds one.
	HistoryNeedsPIN HistoryState = "needs_pin"
	// HistoryUnavailable: the account has no PIN backup, or Meta refuses
	// recovery for this session.
	HistoryUnavailable HistoryState = "unavailable"
	HistoryRestoring   HistoryState = "restoring"
	// HistoryRestored ends a restore; Chats and Messages count what came back.
	HistoryRestored HistoryState = "restored"
	// HistoryWrongPIN: Meta rejected the PIN. Core never tries it again.
	HistoryWrongPIN HistoryState = "wrong_pin"
	// HistoryPINLimit: no attempts are left; Meta locks recovery.
	HistoryPINLimit HistoryState = "pin_limit"
	// HistoryFailed: something else went wrong; Event.Error says what.
	HistoryFailed HistoryState = "failed"
)

// History is the payload of an EventHistory. It never carries the PIN,
// keys or message text.
type History struct {
	State HistoryState `json:"state"`
	// AttemptsRemaining is set with HistoryWrongPIN when Meta says how many
	// tries are left.
	AttemptsRemaining *int `json:"attempts_remaining,omitempty"`
	Chats             int  `json:"chats,omitempty"`
	Messages          int  `json:"messages,omitempty"`
}

// DefaultHistoryPages is how many pages of HistoryPageSize messages a restore
// fetches per encrypted chat. Scrolling back further is later work.
const (
	DefaultHistoryPages = 1
	HistoryPageSize     = 50
)

// historyFetchDelay spaces out archive requests so a long chat list does not
// hit rate limits.
var historyFetchDelay = time.Second

var historyPINPattern = regexp.MustCompile(`^[0-9]{6}$`)

// legacyHistoryFile is where an earlier build kept the history device, beside
// e2ee.db. startHistory moves one into the HistoryStore once and deletes it.
const legacyHistoryFile = "history.json"

// HistoryStore saves the history device where the app keeps keys: LightCore
// writes data to the Keychain as one item, and nil data deletes the item
// (ADR 0007). The app passes the item back in Config.HistoryDevice at the
// next start. Core saves a new device before it tells Meta about it, so an
// error stops the restore. data is valid only during the call; core clears
// it afterwards.
type HistoryStore func(data []byte) error

// storedHistoryDevice is the item a HistoryStore keeps: the history device
// and the public identity key of the encryption device it was added for.
type storedHistoryDevice struct {
	Identity []byte                `json:"identity"`
	Device   *securehistory.Device `json:"device"`
}

// historyArchive is what restoring history needs from messagix's
// securehistory package. Tests replace it with a fake.
type historyArchive interface {
	backup(ctx context.Context) (*securehistory.Backup, error)
	recoverPIN(ctx context.Context, b *securehistory.Backup, pin string) ([]byte, error)
	prepare(ctx context.Context, b *securehistory.Backup, userID int64, code []byte, identity *keys.KeyPair) (*securehistory.Enrollment, error)
	addDevice(ctx context.Context, e *securehistory.Enrollment) (*securehistory.Device, error)
	fetch(ctx context.Context, d *securehistory.Device, threadID string, before int64, count int) (*securehistory.MessageRange, error)
	// resign gets a new path for a file of an archived message.
	resign(ctx context.Context, d *securehistory.Device, o MediaOrigin, objectID, mediaType string) (string, error)
	decrypt(ctx context.Context, page *securehistory.MessageRange, d *securehistory.Device, threadID string, self int64, group bool) []*securehistory.DecryptedMessage
}

// messagixArchive is the real historyArchive: the steps of mautrix-meta's
// restoreHistory and fetchEncryptedHistory (pkg/connector, v0.2612.0).
type messagixArchive struct{ c *securehistory.Client }

func (a messagixArchive) backup(ctx context.Context) (*securehistory.Backup, error) {
	return a.c.GetBackup(ctx)
}

func (a messagixArchive) recoverPIN(ctx context.Context, b *securehistory.Backup, pin string) ([]byte, error) {
	rec, err := a.c.RecoverPIN(ctx, b, pin)
	if err != nil {
		return nil, err
	}
	return rec.Code, nil
}

func (a messagixArchive) prepare(ctx context.Context, b *securehistory.Backup, userID int64, code []byte, identity *keys.KeyPair) (*securehistory.Enrollment, error) {
	virtual, err := a.c.GetVirtualDevice(ctx, b, userID, code)
	if err != nil {
		return nil, err
	}
	epochs, err := virtual.DeriveEpochs()
	if err != nil {
		return nil, err
	}
	return virtual.PrepareDevice(b.ID, a.c.RegistrationID, identity, epochs)
}

func (a messagixArchive) addDevice(ctx context.Context, e *securehistory.Enrollment) (*securehistory.Device, error) {
	return a.c.AddDevice(ctx, e)
}

func (a messagixArchive) fetch(ctx context.Context, d *securehistory.Device, threadID string, before int64, count int) (*securehistory.MessageRange, error) {
	return a.c.FetchMessages(ctx, d, threadID, true, before, count)
}

func (a messagixArchive) decrypt(ctx context.Context, page *securehistory.MessageRange, d *securehistory.Device, threadID string, self int64, group bool) []*securehistory.DecryptedMessage {
	return page.Decrypt(ctx, d, threadID, self, group)
}

// historyRestore is the runner's restore state.
type historyRestore struct {
	busy   bool
	backup *securehistory.Backup
	device *securehistory.Device // enrolled, or pending while Enrollment is set
	stored []byte                // Config.HistoryDevice until startHistory reads it
}

// RestoreHistory checks the history PIN with Meta, adds a history device for
// this Mac, and fetches older messages of every encrypted chat. It returns at
// once; progress and the outcome arrive as EventHistory, and restored
// messages as EventMessage with History set. A wrong PIN is reported once and
// never retried.
func (s *Session) RestoreHistory(pin string) error {
	return s.r.restoreHistory(s.ctx, pin)
}

func (r *runner) restoreHistory(ctx context.Context, pin string) error {
	if !historyPINPattern.MatchString(pin) {
		return ErrInvalidPIN
	}
	r.mu.Lock()
	archive, identity := r.archive, r.identity
	r.mu.Unlock()
	if archive == nil || identity == nil {
		return ErrNoEncryptionDevice
	}
	if r.cfg.HistoryDeviceError != "" {
		return ErrHistoryDeviceUnreadable
	}
	if !r.claimHistory() {
		return ErrHistoryBusy
	}
	if d := r.historyDevice(); d != nil && d.ID != "" {
		r.releaseHistory()
		return ErrHistoryRestored
	}
	go func() {
		defer r.releaseHistory()
		r.restore(ctx, archive, identity, pin)
	}()
	return nil
}

func (r *runner) restore(ctx context.Context, archive historyArchive, identity *keys.KeyPair, pin string) {
	r.emitHistory(History{State: HistoryRestoring}, nil)
	r.mu.Lock()
	backup := r.history.backup
	r.mu.Unlock()
	if backup == nil {
		var err error
		if backup, err = archive.backup(ctx); err != nil {
			r.historyFailed(ctx, err)
			return
		}
	}
	code, err := archive.recoverPIN(ctx, backup, pin)
	if err != nil {
		r.historyFailed(ctx, err)
		return
	}
	enrollment, err := archive.prepare(ctx, backup, r.fbid, code, identity)
	clear(code)
	if err != nil {
		r.historyFailed(ctx, err)
		return
	}
	// Stored before Meta hears of it, so a crash in between can be confirmed
	// later with the same request ID instead of enrolling twice.
	enrollment.Device.Enrollment = enrollment.Info
	if err := r.saveHistoryDevice(enrollment.Device); err != nil {
		r.historyFailed(ctx, err)
		return
	}
	device, err := r.enroll(ctx, archive, enrollment)
	if err != nil {
		r.historyFailed(ctx, err)
		return
	}
	r.backfillHistory(ctx, archive, device)
}

// startHistory runs once the encryption client is connected: with a stored
// history device it fetches the history again, since core keeps none (#4);
// it finishes an enrollment a crash interrupted; otherwise it asks Meta
// whether the account has a backup and reports needs_pin or unavailable.
func (r *runner) startHistory(ctx context.Context) {
	r.mu.Lock()
	archive := r.archive
	r.mu.Unlock()
	if archive == nil || !r.claimHistory() {
		return
	}
	device, err := r.storedDevice()
	if err != nil {
		r.releaseHistory()
		r.historyFailed(ctx, err)
		return
	}
	switch {
	case device != nil && device.ID != "":
		defer r.releaseHistory()
		r.emitHistory(History{State: HistoryRestoring}, nil)
		r.backfillHistory(ctx, archive, device)
	case device != nil && device.Enrollment != nil:
		defer r.releaseHistory()
		r.emitHistory(History{State: HistoryRestoring}, nil)
		confirmed, err := r.enroll(ctx, archive, &securehistory.Enrollment{Device: device, Info: device.Enrollment})
		if err != nil {
			r.historyFailed(ctx, err)
			return
		}
		r.backfillHistory(ctx, archive, confirmed)
	default:
		backup, err := archive.backup(ctx)
		r.mu.Lock()
		r.history.backup = backup
		r.mu.Unlock()
		r.releaseHistory()
		switch {
		case errors.Is(err, securehistory.ErrNoPINBackup):
			r.emitHistory(History{State: HistoryUnavailable}, nil)
		case err != nil:
			r.historyFailed(ctx, err)
		default:
			r.emitHistory(History{State: HistoryNeedsPIN}, nil)
		}
	}
}

// enroll tells Meta about the history device, as mautrix-meta's
// addHistoryDevice does. A rejected enrollment is dropped, so the next
// attempt starts from the PIN again.
func (r *runner) enroll(ctx context.Context, archive historyArchive, e *securehistory.Enrollment) (*securehistory.Device, error) {
	if e.Info == nil {
		r.dropHistoryDevice()
		return nil, errors.New("history enrollment is unconfirmed")
	}
	device, err := archive.addDevice(ctx, e)
	if err != nil {
		var rejected *securehistory.EnrollmentError
		if errors.As(err, &rejected) {
			r.dropHistoryDevice()
		}
		return nil, err
	}
	if err := r.saveHistoryDevice(device); err != nil {
		return nil, err
	}
	r.log.Info().Msg("Added the history device")
	return device, nil
}

// backfillHistory fetches older messages of every encrypted chat in the list
// and emits them as they come; nothing is kept.
func (r *runner) backfillHistory(ctx context.Context, archive historyArchive, device *securehistory.Device) {
	select {
	case <-r.threadsLoaded:
	case <-ctx.Done():
		return
	}
	pages := r.cfg.HistoryPages
	if pages == 0 {
		pages = DefaultHistoryPages
	}
	var chats, messages int
	first := true
	for _, t := range r.inbox.snapshot() {
		if !t.Encrypted || pages < 0 {
			continue
		}
		if !first && !sleepCtx(ctx, historyFetchDelay) {
			return
		}
		first = false
		n, next, err := r.backfillChat(ctx, archive, device, t, pages)
		device = next
		messages += n
		if n > 0 {
			chats++
		}
		switch {
		case ctx.Err() != nil:
			return
		case errors.Is(err, securehistory.ErrArchiveDeleted), errors.Is(err, securehistory.ErrArchiveBackupMismatch):
			r.dropHistoryDevice()
			r.historyFailed(ctx, err)
			return
		case err != nil:
			r.log.Warn().Err(err).Msg("Fetching the history of an encrypted chat failed")
		}
	}
	r.log.Info().Int("chats", chats).Int("messages", messages).Msg("Restored encrypted history")
	r.emitHistory(History{State: HistoryRestored, Chats: chats, Messages: messages}, nil)
}

// backfillChat fetches up to pages pages of t's history, newest first, and
// returns how many messages it emitted and the device with any new epochs.
func (r *runner) backfillChat(ctx context.Context, archive historyArchive, device *securehistory.Device, t Thread, pages int) (int, *securehistory.Device, error) {
	jid, err := chatJID(t)
	if err != nil {
		return 0, device, err
	}
	group := t.Kind == ThreadGroup
	r.mu.Lock()
	e2ee := r.e2ee
	r.mu.Unlock()
	before := time.Now().Add(time.Minute).UnixMilli()
	emitted := 0
	for page := 0; page < pages; page++ {
		if page > 0 && !sleepCtx(ctx, historyFetchDelay) {
			return emitted, device, ctx.Err()
		}
		rng, err := archive.fetch(ctx, device, t.ID, before, HistoryPageSize)
		if errors.Is(err, securehistory.ErrArchiveThreadNotFound) {
			return emitted, device, nil
		} else if err != nil {
			return emitted, device, err
		}
		if rng.Epochs != nil && len(rng.Epochs.Edges) > 0 {
			if device, err = device.WithEpochs(rng.Epochs); err != nil {
				return emitted, r.historyDevice(), fmt.Errorf("history epochs: %w", err)
			}
			if err := r.saveHistoryDevice(device); err != nil {
				return emitted, device, err
			}
		}
		msgs := make([]*Message, 0, len(rng.Messages))
		for _, dm := range archive.decrypt(ctx, rng, device, t.ID, r.fbid, group) {
			if m := archiveMessage(dm, t.ID); m != nil {
				msgs = append(msgs, m)
			}
		}
		slices.SortFunc(msgs, func(a, b *Message) int { return cmp.Compare(a.Timestamp, b.Timestamp) })
		r.historyMessages(ctx, e2ee, jid, group, msgs)
		emitted += len(msgs)
		info := rng.Range
		if info == nil || info.HasMoreBefore == nil || !*info.HasMoreBefore || info.Before >= before {
			break
		}
		before = info.Before
	}
	return emitted, device, nil
}

// historyMessages is encryptedMessage for a page of restored messages: the
// chat list goes out once for the page, not once per message.
func (r *runner) historyMessages(ctx context.Context, e2ee *whatsmeow.Client, chat waTypes.JID, group bool, msgs []*Message) {
	if len(msgs) == 0 {
		return
	}
	changed := false
	for _, m := range msgs {
		changed = r.inbox.seen(m.ThreadID, group, m.Timestamp) || changed
		changed = r.inbox.noteMessage(m) || changed
	}
	if changed {
		r.emitThreads()
	}
	for _, m := range msgs {
		r.emit(Event{Type: EventMessage, Message: m})
	}
	if group && e2ee != nil && r.inbox.needsParticipants(chat.User) {
		go r.fetchParticipants(ctx, e2ee, chat)
	}
}

// archiveMessage turns a decrypted archive message into a Message, applying
// its latest edit; nil for an unsent message or one that is not shown in a
// transcript, such as a reaction.
func archiveMessage(dm *securehistory.DecryptedMessage, threadID string) *Message {
	if dm == nil || dm.Message == nil {
		return nil
	}
	parent, ok := decodeArchived(dm.Message)
	if !ok {
		return nil
	}
	meta := dm.Message.Message.GetMetadata()
	if meta.GetMessageID() == "" || meta.GetSenderID() == "" {
		return nil
	}
	text, kind, attachments := e2eeContent(parent)
	if kind == "" {
		return nil
	}
	var editAt int64
	for _, sup := range dm.Supplementals {
		if sup == nil || sup.Message == nil {
			continue
		}
		dec, ok := decodeArchived(sup)
		if !ok {
			continue
		}
		app, _ := dec.Message.(*waConsumerApplication.ConsumerApplication)
		if revoke := app.GetPayload().GetApplicationData().GetRevoke(); revoke != nil {
			if target := revoke.GetKey().GetID(); target == "" || target == meta.GetMessageID() {
				return nil
			}
			continue
		}
		edit := app.GetPayload().GetContent().GetEditMessage()
		if edit == nil || !takesEdits(parent) || sup.Message.GetMetadata().GetSenderID() != meta.GetSenderID() {
			continue
		}
		if target := edit.GetKey().GetID(); target != "" && target != meta.GetMessageID() {
			continue
		}
		if sup.TimestampMS >= editAt {
			editAt, text = sup.TimestampMS, edit.GetMessage().GetText()
		}
	}
	if editAt > 0 {
		// An edited message is its new text; a preview of a link in the old
		// one no longer belongs to it.
		attachments = slices.DeleteFunc(attachments, func(a Attachment) bool { return a.Kind == AttachmentLink })
		kind = PreviewText
		if text == "" && len(attachments) > 0 {
			kind = PreviewAttachment
		}
	}
	useArchivePaths(attachments, dm.Attachments)
	m := &Message{
		ID:          meta.GetMessageID(),
		ThreadID:    threadID,
		SenderID:    meta.GetSenderID(),
		Text:        text,
		Timestamp:   dm.Message.TimestampMS,
		Encrypted:   true,
		History:     true,
		previewKind: kind,
	}
	m.setAttachments(attachments)
	return m
}

// takesEdits says whether an edit changes the text of evt: that of a text
// message, or the caption of a photo or video.
func takesEdits(evt *events.FBMessage) bool {
	switch evt.GetConsumerApplication().GetPayload().GetContent().GetContent().(type) {
	case *waConsumerApplication.ConsumerApplication_Content_MessageText,
		*waConsumerApplication.ConsumerApplication_Content_ExtendedTextMessage,
		*waConsumerApplication.ConsumerApplication_Content_ImageMessage,
		*waConsumerApplication.ConsumerApplication_Content_VideoMessage:
		return true
	default:
		return false
	}
}

// decodeArchived reads the message application inside an archived message.
// Transport events and admin messages are not messages and report false.
func decodeArchived(p *securehistory.DecryptedProtobuf) (*events.FBMessage, bool) {
	raw := p.Message.GetEncryptedTransportMessage()
	if raw == nil {
		return nil, false
	}
	var app waMsgApplication.MessageApplication
	if err := proto.Unmarshal(raw, &app); err != nil {
		return nil, false
	}
	dec, err := whatsmeow.DecodeFBApplication(&app)
	if err != nil {
		return nil, false
	}
	return &dec, true
}

// historyFailed reports err as the outcome of a restore. The error text of
// messagix never holds the PIN or keys.
func (r *runner) historyFailed(ctx context.Context, err error) {
	if ctx.Err() != nil {
		return
	}
	var recovery *securehistory.RecoveryError
	switch {
	case errors.As(err, &recovery) && recovery.AttemptsRemaining != nil && *recovery.AttemptsRemaining == 0:
		r.emitHistory(History{State: HistoryPINLimit}, err)
	case errors.As(err, &recovery):
		r.emitHistory(History{State: HistoryWrongPIN, AttemptsRemaining: recovery.AttemptsRemaining}, err)
	case errors.Is(err, securehistory.ErrNoPINBackup), errors.Is(err, securehistory.ErrRecoveryUnavailable):
		r.emitHistory(History{State: HistoryUnavailable}, err)
	default:
		r.log.Warn().Err(err).Msg("Restoring encrypted history failed")
		r.emitHistory(History{State: HistoryFailed}, err)
	}
}

func (r *runner) emitHistory(h History, err error) {
	r.emit(Event{Type: EventHistory, History: &h, Error: errString(err)})
}

func (r *runner) claimHistory() bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.history.busy {
		return false
	}
	r.history.busy = true
	return true
}

func (r *runner) releaseHistory() {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.history.busy = false
}

func (r *runner) historyDevice() *securehistory.Device {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.history.device
}

func (r *runner) setHistoryDevice(d *securehistory.Device) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.history.device = d
}

// storedDevice returns the history device the app passed in at start,
// moving a legacy history.json into the store first. An item core cannot
// use, damaged or added for another encryption device, is deleted and
// counts as none, so the person is asked for the PIN again.
func (r *runner) storedDevice() (*securehistory.Device, error) {
	if msg := r.cfg.HistoryDeviceError; msg != "" {
		return nil, fmt.Errorf("%w: %s", ErrHistoryDeviceUnreadable, msg)
	}
	r.mu.Lock()
	data, identity := r.history.stored, r.identity
	r.history.stored = nil
	r.mu.Unlock()
	defer clear(data)
	if len(data) == 0 {
		return r.migrateHistoryFile()
	}
	// The error is not logged: a decoding error may quote the item.
	var item storedHistoryDevice
	if err := json.Unmarshal(data, &item); err != nil || item.Device == nil {
		r.log.Warn().Msg("The stored history device is damaged; deleting it")
		r.dropHistoryDevice()
		return nil, nil
	}
	if identity == nil || !bytes.Equal(item.Identity, identity.Pub[:]) {
		r.log.Warn().Msg("The stored history device belongs to another encryption device; deleting it")
		r.dropHistoryDevice()
		return nil, nil
	}
	r.setHistoryDevice(item.Device)
	return item.Device, nil
}

// migrateHistoryFile moves the history device an earlier build kept in
// history.json into the store and deletes the file. The file sat beside
// e2ee.db, so the device belongs to this encryption device. When the store
// refuses it, the file stays for the next start.
func (r *runner) migrateHistoryFile() (*securehistory.Device, error) {
	path := filepath.Join(r.cfg.DataDir, legacyHistoryFile)
	data, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	} else if err != nil {
		return nil, fmt.Errorf("read %s: %w", legacyHistoryFile, err)
	}
	defer clear(data)
	var d securehistory.Device
	if err := json.Unmarshal(data, &d); err != nil {
		r.log.Warn().Msg("The legacy history device file is damaged; deleting it")
		r.removeHistoryFile(path)
		return nil, nil
	}
	if err := r.saveHistoryDevice(&d); err != nil {
		return nil, err
	}
	r.removeHistoryFile(path)
	r.log.Info().Msg("Moved the history device from the legacy file to the key store")
	return &d, nil
}

func (r *runner) removeHistoryFile(path string) {
	if err := os.Remove(path); err != nil {
		r.log.Warn().Err(err).Msg("Removing the legacy history device file failed")
	}
}

// saveHistoryDevice hands d to the app's HistoryStore with the identity key
// of the encryption device it belongs to.
func (r *runner) saveHistoryDevice(d *securehistory.Device) error {
	r.mu.Lock()
	identity := r.identity
	r.mu.Unlock()
	if r.store == nil {
		return errors.New("save history device: the app gave no key store")
	}
	if identity == nil {
		return fmt.Errorf("save history device: %w", ErrNoEncryptionDevice)
	}
	data, err := json.Marshal(storedHistoryDevice{Identity: identity.Pub[:], Device: d})
	if err != nil {
		return fmt.Errorf("save history device: %w", err)
	}
	defer clear(data)
	if err := r.store(data); err != nil {
		return fmt.Errorf("save history device: %w", err)
	}
	r.setHistoryDevice(d)
	return nil
}

func (r *runner) dropHistoryDevice() {
	r.setHistoryDevice(nil)
	if r.store == nil {
		return
	}
	if err := r.store(nil); err != nil {
		r.log.Warn().Err(err).Msg("Deleting the history device failed")
	}
}

func sleepCtx(ctx context.Context, d time.Duration) bool {
	select {
	case <-time.After(d):
		return true
	case <-ctx.Done():
		return false
	}
}
