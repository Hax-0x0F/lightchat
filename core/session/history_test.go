package session

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"sync"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"go.mau.fi/whatsmeow/proto/waArmadilloBackupCommon"
	"go.mau.fi/whatsmeow/proto/waArmadilloBackupMessage"
	"go.mau.fi/whatsmeow/proto/waCommon"
	"go.mau.fi/whatsmeow/proto/waConsumerApplication"
	"go.mau.fi/whatsmeow/proto/waMsgApplication"
	"go.mau.fi/whatsmeow/util/keys"
	"google.golang.org/protobuf/proto"

	"go.mau.fi/mautrix-meta/pkg/messagix/securehistory"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

// fakePIN is not anyone's PIN; the fake archive accepts it.
const fakePIN = "246810"

type fakePage struct {
	msgs   []*securehistory.DecryptedMessage
	more   bool
	before int64
}

type fakeArchive struct {
	mu         sync.Mutex
	backupErr  error
	recoverErr error
	addErr     error
	fetchErr   error
	resignErr  error
	newPath    string // what resign returns
	pages      map[string][]fakePage
	recovered  chan struct{} // closed by the test to let recoverPIN return
	store      *memStore

	recoverCalls, prepareCalls, addCalls int
	fetches                              []string // thread IDs, in order
	befores                              []int64
	pendingOnAdd                         bool // whether the pending device was stored when addDevice ran
}

// memStore stands in for LightCore's Keychain item.
type memStore struct {
	mu             sync.Mutex
	item           []byte // a copy of the last save; nil after a delete
	err            error  // returned by every call when set
	saves, deletes int
}

func (m *memStore) save(data []byte) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.err != nil {
		return m.err
	}
	if data == nil {
		m.item = nil
		m.deletes++
		return nil
	}
	m.item = bytes.Clone(data)
	m.saves++
	return nil
}

// storedNoTest decodes the item for the fake archive; nil when there is none
// or it does not decode.
func (m *memStore) storedNoTest() *storedHistoryDevice {
	m.mu.Lock()
	defer m.mu.Unlock()
	var item storedHistoryDevice
	if m.item == nil || json.Unmarshal(m.item, &item) != nil || item.Device == nil {
		return nil
	}
	return &item
}

// stored decodes the item, or returns nil when there is none.
func (m *memStore) stored(t *testing.T) *storedHistoryDevice {
	t.Helper()
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.item == nil {
		return nil
	}
	var item storedHistoryDevice
	if err := json.Unmarshal(m.item, &item); err != nil {
		t.Fatalf("stored item: %v", err)
	}
	return &item
}

func (f *fakeArchive) backup(context.Context) (*securehistory.Backup, error) {
	if f.backupErr != nil {
		return nil, f.backupErr
	}
	return &securehistory.Backup{ID: "backup"}, nil
}

func (f *fakeArchive) recoverPIN(ctx context.Context, _ *securehistory.Backup, pin string) ([]byte, error) {
	f.mu.Lock()
	f.recoverCalls++
	wait := f.recovered
	f.mu.Unlock()
	if wait != nil {
		select {
		case <-wait:
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	if f.recoverErr != nil {
		return nil, f.recoverErr
	}
	if pin != fakePIN {
		return nil, errors.New("fake archive got another PIN")
	}
	return []byte("code"), nil
}

func (f *fakeArchive) prepare(_ context.Context, b *securehistory.Backup, _ int64, _ []byte, _ *keys.KeyPair) (*securehistory.Enrollment, error) {
	f.mu.Lock()
	f.prepareCalls++
	f.mu.Unlock()
	return &securehistory.Enrollment{
		Device: &securehistory.Device{BackupID: b.ID, MailboxRootKey: []byte{1}, OCMFClientState: []byte{2}},
		Info:   &securehistory.DeviceInfo{BackupID: b.ID, TraceID: "trace"},
	}, nil
}

func (f *fakeArchive) addDevice(_ context.Context, e *securehistory.Enrollment) (*securehistory.Device, error) {
	f.mu.Lock()
	f.addCalls++
	f.mu.Unlock()
	if item := f.store.storedNoTest(); item != nil && item.Device.ID == "" && item.Device.Enrollment != nil {
		f.pendingOnAdd = true
	}
	if f.addErr != nil {
		return nil, f.addErr
	}
	d := *e.Device
	d.ID, d.Enrollment = "history-device", nil
	return &d, nil
}

func (f *fakeArchive) fetch(_ context.Context, d *securehistory.Device, threadID string, before int64, _ int) (*securehistory.MessageRange, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if d == nil || d.ID == "" {
		return nil, errors.New("fetch without an enrolled device")
	}
	page := 0
	for _, id := range f.fetches {
		if id == threadID {
			page++
		}
	}
	f.fetches = append(f.fetches, threadID)
	f.befores = append(f.befores, before)
	if f.fetchErr != nil {
		return nil, f.fetchErr
	}
	pages := f.pages[threadID]
	if page >= len(pages) {
		return nil, securehistory.ErrArchiveThreadNotFound
	}
	p := pages[page]
	more := p.more
	return &securehistory.MessageRange{
		BackupID: strconv.Itoa(page),
		Range:    &securehistory.MessageRangeInfo{HasMoreBefore: &more, Before: p.before},
	}, nil
}

func (f *fakeArchive) resign(context.Context, *securehistory.Device, MediaOrigin, string, string) (string, error) {
	return f.newPath, f.resignErr
}

func (f *fakeArchive) decrypt(_ context.Context, page *securehistory.MessageRange, _ *securehistory.Device, threadID string, _ int64, _ bool) []*securehistory.DecryptedMessage {
	i, _ := strconv.Atoi(page.BackupID)
	return f.pages[threadID][i].msgs
}

// archived builds a decrypted archive message the way securehistory returns it.
func archived(id, sender string, ts int64, content *waConsumerApplication.ConsumerApplication) *securehistory.DecryptedProtobuf {
	sub := &waMsgApplication.MessageApplication_SubProtocolPayload_ConsumerMessage{}
	if err := sub.Set(content); err != nil {
		panic(err)
	}
	raw, err := proto.Marshal(&waMsgApplication.MessageApplication{
		Payload: &waMsgApplication.MessageApplication_Payload{
			Content: &waMsgApplication.MessageApplication_Payload_SubProtocol{
				SubProtocol: &waMsgApplication.MessageApplication_SubProtocolPayload{SubProtocol: sub},
			},
		},
	})
	if err != nil {
		panic(err)
	}
	return &securehistory.DecryptedProtobuf{
		Message: &waArmadilloBackupMessage.BackupMessage{
			Metadata: &waArmadilloBackupCommon.Metadata{SenderID: proto.String(sender), MessageID: proto.String(id), TimestampMS: proto.Int64(ts)},
			Payload:  &waArmadilloBackupMessage.BackupMessage_EncryptedTransportMessage{EncryptedTransportMessage: raw},
		},
		TimestampMS: ts,
	}
}

func contentOf(c *waConsumerApplication.ConsumerApplication_Content) *waConsumerApplication.ConsumerApplication {
	return &waConsumerApplication.ConsumerApplication{Payload: &waConsumerApplication.ConsumerApplication_Payload{
		Payload: &waConsumerApplication.ConsumerApplication_Payload_Content{Content: c},
	}}
}

func editOf(target, text string) *waConsumerApplication.ConsumerApplication {
	return contentOf(&waConsumerApplication.ConsumerApplication_Content{
		Content: &waConsumerApplication.ConsumerApplication_Content_EditMessage{EditMessage: &waConsumerApplication.ConsumerApplication_EditMessage{
			Key:     &waCommon.MessageKey{ID: proto.String(target)},
			Message: &waCommon.MessageText{Text: proto.String(text)},
		}},
	})
}

func revokeOf(target string) *waConsumerApplication.ConsumerApplication {
	return &waConsumerApplication.ConsumerApplication{Payload: &waConsumerApplication.ConsumerApplication_Payload{
		Payload: &waConsumerApplication.ConsumerApplication_Payload_ApplicationData{ApplicationData: &waConsumerApplication.ConsumerApplication_ApplicationData{
			ApplicationContent: &waConsumerApplication.ConsumerApplication_ApplicationData_Revoke{Revoke: &waConsumerApplication.ConsumerApplication_RevokeMessage{
				Key: &waCommon.MessageKey{ID: proto.String(target)},
			}},
		}},
	}}
}

func message(id, sender, text string, ts int64, sups ...*securehistory.DecryptedProtobuf) *securehistory.DecryptedMessage {
	dm := &securehistory.DecryptedMessage{ID: id, Message: archived(id, sender, ts, textMessage(text)), Supplementals: map[string]*securehistory.DecryptedProtobuf{}}
	for i, s := range sups {
		dm.Supplementals[strconv.Itoa(i)] = s
	}
	return dm
}

type historyHarness struct {
	r      *runner
	fake   *fakeArchive
	store  *memStore
	events chan Event
}

// newHistoryHarness builds a runner that knows one encrypted direct chat,
// 555, and one plain group, 200, with the fake archive in place of Meta.
func newHistoryHarness(t *testing.T) *historyHarness {
	t.Helper()
	old := historyFetchDelay
	historyFetchDelay = 0
	t.Cleanup(func() { historyFetchDelay = old })
	dir := t.TempDir()
	store := &memStore{}
	fake := &fakeArchive{store: store, pages: map[string][]fakePage{}}
	r := &runner{
		cfg: Config{DataDir: dir}, log: zerolog.Nop(), inbox: newInbox(), pins: newPins(), store: store.save,
		threadsLoaded: make(chan struct{}), archive: fake, identity: keys.NewKeyPair(), fbid: 1,
	}
	close(r.threadsLoaded)
	r.inbox.seen("555", false, 10)
	r.inbox.apply(&table.LSTable{LSDeleteThenInsertThread: []*table.LSDeleteThenInsertThread{
		{ThreadKey: 200, ThreadName: "Group", ThreadType: table.GROUP_THREAD, LastActivityTimestampMs: 5},
	}})
	events := make(chan Event, 256)
	r.emit = func(e Event) { events <- e }
	return &historyHarness{r: r, fake: fake, store: store, events: events}
}

// restart forgets what the runner learned, as a new session would, and hands
// it the stored item the way LightCore passes it in Config.HistoryDevice.
// It waits for a running restore to release the runner first.
func (h *historyHarness) restart() {
	h.store.mu.Lock()
	item := bytes.Clone(h.store.item)
	h.store.mu.Unlock()
	for {
		h.r.mu.Lock()
		if !h.r.history.busy {
			h.r.history = historyRestore{stored: item}
			h.r.mu.Unlock()
			return
		}
		h.r.mu.Unlock()
		runtime.Gosched()
	}
}

// noFiles fails when anything was written to the data folder.
func noFiles(t *testing.T, dir string) {
	t.Helper()
	entries, err := os.ReadDir(dir)
	if err != nil || len(entries) > 0 {
		t.Errorf("data folder holds %v, %v", entries, err)
	}
}

// until collects events up to and including the first history event in a
// state other than restoring.
func (h *historyHarness) until(t *testing.T) []Event {
	t.Helper()
	var got []Event
	timeout := time.After(5 * time.Second)
	for {
		select {
		case e := <-h.events:
			got = append(got, e)
			if e.Type == EventHistory && e.History.State != HistoryRestoring {
				return got
			}
		case <-timeout:
			t.Fatalf("no outcome; events so far: %+v", got)
		}
	}
}

func last(events []Event) *History { return events[len(events)-1].History }

func historyMessagesIn(events []Event) []*Message {
	var out []*Message
	for _, e := range events {
		if e.Type == EventMessage {
			out = append(out, e.Message)
		}
	}
	return out
}

func TestRestoreHistoryEnrollsAndEmitsRestoredMessages(t *testing.T) {
	h := newHistoryHarness(t)
	h.fake.pages["555"] = []fakePage{{msgs: []*securehistory.DecryptedMessage{
		message("b", "555", "later", 30),
		message("a", "1", "hi", 20, archived("e", "1", 25, editOf("a", "hello"))),
		message("gone", "555", "oops", 22, archived("r", "555", 23, revokeOf("gone"))),
	}}}
	if err := h.r.restoreHistory(context.Background(), fakePIN); err != nil {
		t.Fatal(err)
	}
	got := h.until(t)
	if got[0].Type != EventHistory || got[0].History.State != HistoryRestoring {
		t.Fatalf("first event = %+v", got[0])
	}
	if out := last(got); out.State != HistoryRestored || out.Chats != 1 || out.Messages != 2 {
		t.Fatalf("outcome = %+v", out)
	}
	msgs := historyMessagesIn(got)
	if len(msgs) != 2 || msgs[0].ID != "a" || msgs[0].Text != "hello" || msgs[1].ID != "b" {
		t.Fatalf("messages = %+v", msgs)
	}
	for _, m := range msgs {
		if !m.History || !m.Encrypted || m.ThreadID != "555" {
			t.Errorf("message %s = %+v", m.ID, m)
		}
	}
	if threads := h.r.inbox.snapshot(); threads[0].ID != "555" || threads[0].Preview == nil || threads[0].Preview.Text != "later" {
		t.Errorf("chat list = %+v", threads)
	}
	if !h.fake.pendingOnAdd {
		t.Error("the enrollment was not stored before Meta was told about it")
	}
	stored := h.store.stored(t)
	if stored == nil || stored.Device.ID != "history-device" || stored.Device.Enrollment != nil || len(stored.Device.MailboxRootKey) == 0 {
		t.Fatalf("stored device = %+v", stored)
	}
	if !bytes.Equal(stored.Identity, h.r.identity.Pub[:]) {
		t.Error("the stored device does not name the encryption device")
	}
	noFiles(t, h.r.cfg.DataDir)
	// Only the encrypted chat is asked for.
	if len(h.fake.fetches) != 1 || h.fake.fetches[0] != "555" {
		t.Errorf("fetches = %v", h.fake.fetches)
	}
}

func TestRestoreHistoryReportsAWrongPINWithoutRetrying(t *testing.T) {
	h := newHistoryHarness(t)
	four := 4
	h.fake.recoverErr = &securehistory.RecoveryError{Code: "invalid", AttemptsRemaining: &four}
	if err := h.r.restoreHistory(context.Background(), fakePIN); err != nil {
		t.Fatal(err)
	}
	got := h.until(t)
	out := last(got)
	if out.State != HistoryWrongPIN || out.AttemptsRemaining == nil || *out.AttemptsRemaining != 4 || got[len(got)-1].Error == "" {
		t.Fatalf("outcome = %+v, error %q", out, got[len(got)-1].Error)
	}
	if h.fake.recoverCalls != 1 || h.fake.prepareCalls != 0 || h.fake.addCalls != 0 {
		t.Errorf("calls: recover %d, prepare %d, add %d", h.fake.recoverCalls, h.fake.prepareCalls, h.fake.addCalls)
	}
	if h.store.saves != 0 {
		t.Errorf("a wrong PIN stored a history device")
	}

	// The person may try again; with no attempts left Meta locks recovery.
	zero := 0
	h.fake.recoverErr = &securehistory.RecoveryError{Code: "invalid", AttemptsRemaining: &zero}
	if err := h.r.restoreHistory(context.Background(), fakePIN); err != nil {
		t.Fatal(err)
	}
	if out := last(h.until(t)); out.State != HistoryPINLimit {
		t.Fatalf("outcome = %+v", out)
	}
	if h.fake.recoverCalls != 2 {
		t.Errorf("recover calls = %d", h.fake.recoverCalls)
	}
}

func TestRestoreHistoryReportsAnAccountWithoutBackup(t *testing.T) {
	h := newHistoryHarness(t)
	h.fake.backupErr = securehistory.ErrNoPINBackup
	if err := h.r.restoreHistory(context.Background(), fakePIN); err != nil {
		t.Fatal(err)
	}
	if out := last(h.until(t)); out.State != HistoryUnavailable {
		t.Fatalf("outcome = %+v", out)
	}
	if h.fake.recoverCalls != 0 {
		t.Error("the PIN was sent without a backup")
	}
}

func TestRestoreHistoryRefusesAMalformedPIN(t *testing.T) {
	h := newHistoryHarness(t)
	for _, pin := range []string{"", "12345", "1234567", "12345a", " 123456", "１２３４５６"} {
		if err := h.r.restoreHistory(context.Background(), pin); !errors.Is(err, ErrInvalidPIN) {
			t.Errorf("%q: err = %v", pin, err)
		}
	}
	if h.fake.recoverCalls != 0 {
		t.Error("a malformed PIN reached Meta")
	}
}

func TestRestoreHistoryNeedsAnEncryptionDevice(t *testing.T) {
	h := newHistoryHarness(t)
	h.r.archive = nil
	if err := h.r.restoreHistory(context.Background(), fakePIN); !errors.Is(err, ErrNoEncryptionDevice) {
		t.Errorf("without encrypted chats: %v", err)
	}
	h.r.archive, h.r.identity = h.fake, nil
	if err := h.r.restoreHistory(context.Background(), fakePIN); !errors.Is(err, ErrNoEncryptionDevice) {
		t.Errorf("without an identity key: %v", err)
	}
}

func TestConnectE2EEWithNoNewDeviceRefusesToRegister(t *testing.T) {
	r := &runner{cfg: Config{DataDir: t.TempDir(), E2EE: true, NoNewDevice: true}, log: zerolog.Nop()}
	// No messagix client: the refusal has to come before anything uses it.
	if _, err := r.connectE2EE(context.Background(), nil, 1); !errors.Is(err, ErrNoEncryptionDevice) {
		t.Fatalf("err = %v", err)
	}
}

func TestASecondRestoreIsRefusedWhileOneRunsAndAfterItSucceeded(t *testing.T) {
	h := newHistoryHarness(t)
	h.fake.recovered = make(chan struct{})
	if err := h.r.restoreHistory(context.Background(), fakePIN); err != nil {
		t.Fatal(err)
	}
	if err := h.r.restoreHistory(context.Background(), fakePIN); !errors.Is(err, ErrHistoryBusy) {
		t.Errorf("while running: %v", err)
	}
	close(h.fake.recovered)
	if out := last(h.until(t)); out.State != HistoryRestored {
		t.Fatalf("outcome = %+v", out)
	}
	// The busy flag is released after the outcome is emitted.
	deadline := time.Now().Add(5 * time.Second)
	for {
		err := h.r.restoreHistory(context.Background(), fakePIN)
		if errors.Is(err, ErrHistoryRestored) {
			break
		} else if !errors.Is(err, ErrHistoryBusy) || time.Now().After(deadline) {
			t.Fatalf("after success: %v", err)
		}
		time.Sleep(time.Millisecond)
	}
	if h.fake.recoverCalls != 1 || h.fake.addCalls != 1 {
		t.Errorf("calls: recover %d, add %d", h.fake.recoverCalls, h.fake.addCalls)
	}
}

func TestStartHistoryAsksForThePINWhenTheAccountHasABackup(t *testing.T) {
	h := newHistoryHarness(t)
	h.r.startHistory(context.Background())
	if out := last(h.until(t)); out.State != HistoryNeedsPIN {
		t.Fatalf("outcome = %+v", out)
	}
	// The backup found at start is reused by the restore.
	h.fake.backupErr = errors.New("asked twice")
	if err := h.r.restoreHistory(context.Background(), fakePIN); err != nil {
		t.Fatal(err)
	}
	if out := last(h.until(t)); out.State != HistoryRestored {
		t.Fatalf("restore outcome = %+v", out)
	}
}

func TestStartHistoryReportsAnAccountWithoutBackup(t *testing.T) {
	h := newHistoryHarness(t)
	h.fake.backupErr = securehistory.ErrNoPINBackup
	h.r.startHistory(context.Background())
	if out := last(h.until(t)); out.State != HistoryUnavailable {
		t.Fatalf("outcome = %+v", out)
	}
}

func TestTheNextStartRestoresWithTheStoredDeviceAndNoPIN(t *testing.T) {
	h := newHistoryHarness(t)
	h.fake.pages["555"] = []fakePage{{msgs: []*securehistory.DecryptedMessage{message("a", "555", "hi", 20)}}}
	if err := h.r.restoreHistory(context.Background(), fakePIN); err != nil {
		t.Fatal(err)
	}
	if out := last(h.until(t)); out.State != HistoryRestored {
		t.Fatalf("first restore = %+v", out)
	}
	h.restart()
	h.fake.fetches = nil
	h.r.startHistory(context.Background())
	got := h.until(t)
	if out := last(got); out.State != HistoryRestored || out.Messages != 1 {
		t.Fatalf("outcome = %+v", out)
	}
	if h.fake.recoverCalls != 1 || h.fake.addCalls != 1 || len(h.fake.fetches) != 1 {
		t.Errorf("calls: recover %d, add %d, fetches %v", h.fake.recoverCalls, h.fake.addCalls, h.fake.fetches)
	}
	if h.r.history.stored != nil {
		t.Error("core kept the stored item after reading it")
	}
	if err := h.r.restoreHistory(context.Background(), fakePIN); !errors.Is(err, ErrHistoryRestored) {
		t.Errorf("restore after start: %v", err)
	}
}

func TestStartHistoryConfirmsAnInterruptedEnrollment(t *testing.T) {
	h := newHistoryHarness(t)
	pending := &securehistory.Device{BackupID: "backup", Enrollment: &securehistory.DeviceInfo{TraceID: "trace"}}
	if err := h.r.saveHistoryDevice(pending); err != nil {
		t.Fatal(err)
	}
	h.restart()
	h.r.startHistory(context.Background())
	if out := last(h.until(t)); out.State != HistoryRestored {
		t.Fatalf("outcome = %+v", out)
	}
	if h.fake.addCalls != 1 || h.fake.recoverCalls != 0 {
		t.Errorf("calls: add %d, recover %d", h.fake.addCalls, h.fake.recoverCalls)
	}
}

func TestARejectedEnrollmentIsDropped(t *testing.T) {
	h := newHistoryHarness(t)
	h.fake.addErr = &securehistory.EnrollmentError{Code: "rejected"}
	if err := h.r.restoreHistory(context.Background(), fakePIN); err != nil {
		t.Fatal(err)
	}
	if out := last(h.until(t)); out.State != HistoryFailed {
		t.Fatalf("outcome = %+v", out)
	}
	if h.store.item != nil || h.store.deletes != 1 {
		t.Errorf("rejected enrollment kept: %d deletes", h.store.deletes)
	}
}

func TestADeletedArchiveDropsTheHistoryDevice(t *testing.T) {
	h := newHistoryHarness(t)
	if err := h.r.saveHistoryDevice(&securehistory.Device{ID: "history-device", BackupID: "backup"}); err != nil {
		t.Fatal(err)
	}
	h.restart()
	h.fake.fetchErr = securehistory.ErrArchiveDeleted
	h.r.startHistory(context.Background())
	if out := last(h.until(t)); out.State != HistoryFailed {
		t.Fatalf("outcome = %+v", out)
	}
	if h.store.item != nil {
		t.Error("history device kept in the store")
	}
	if h.r.historyDevice() != nil {
		t.Error("history device kept in memory")
	}
}

func TestBackfillFollowsPagesUpToTheLimit(t *testing.T) {
	h := newHistoryHarness(t)
	h.r.cfg.HistoryPages = 2
	h.fake.pages["555"] = []fakePage{
		{msgs: []*securehistory.DecryptedMessage{message("b", "555", "b", 30)}, more: true, before: 25},
		{msgs: []*securehistory.DecryptedMessage{message("a", "555", "a", 20)}, more: true, before: 15},
		{msgs: []*securehistory.DecryptedMessage{message("z", "555", "z", 10)}},
	}
	if err := h.r.restoreHistory(context.Background(), fakePIN); err != nil {
		t.Fatal(err)
	}
	if out := last(h.until(t)); out.Messages != 2 {
		t.Fatalf("outcome = %+v", out)
	}
	if len(h.fake.befores) != 2 || h.fake.befores[1] != 25 {
		t.Errorf("befores = %v", h.fake.befores)
	}
}

func TestArchiveMessageSkipsWhatIsNotATranscriptMessage(t *testing.T) {
	reaction := contentOf(&waConsumerApplication.ConsumerApplication_Content{
		Content: &waConsumerApplication.ConsumerApplication_Content_ReactionMessage{ReactionMessage: &waConsumerApplication.ConsumerApplication_ReactionMessage{}},
	})
	if m := archiveMessage(&securehistory.DecryptedMessage{ID: "x", Message: archived("x", "1", 1, reaction)}, "555"); m != nil {
		t.Errorf("reaction = %+v", m)
	}
	admin := &securehistory.DecryptedProtobuf{Message: &waArmadilloBackupMessage.BackupMessage{
		Payload: &waArmadilloBackupMessage.BackupMessage_MiTransportAdminMessage{},
	}}
	if m := archiveMessage(&securehistory.DecryptedMessage{ID: "y", Message: admin}, "555"); m != nil {
		t.Errorf("admin message = %+v", m)
	}
	// An edit by someone else does not change the text.
	m := archiveMessage(message("a", "1", "mine", 1, archived("e", "2", 2, editOf("a", "theirs"))), "555")
	if m == nil || m.Text != "mine" {
		t.Errorf("edit by another sender = %+v", m)
	}
}

func TestADamagedStoredItemIsDeletedAndThePINAskedAgain(t *testing.T) {
	for name, item := range map[string][]byte{
		"not JSON":  []byte("\x00garbage"),
		"no device": []byte(`{"identity":"AAAA"}`),
	} {
		t.Run(name, func(t *testing.T) {
			h := newHistoryHarness(t)
			h.store.item = item
			h.restart()
			h.r.startHistory(context.Background())
			if out := last(h.until(t)); out.State != HistoryNeedsPIN {
				t.Fatalf("outcome = %+v", out)
			}
			if h.store.item != nil || h.store.deletes != 1 {
				t.Errorf("damaged item kept: %d deletes", h.store.deletes)
			}
			if h.r.historyDevice() != nil || len(h.fake.fetches) != 0 {
				t.Error("a damaged item was used")
			}
		})
	}
}

func TestAStoredDeviceOfAnotherEncryptionDeviceIsDeleted(t *testing.T) {
	h := newHistoryHarness(t)
	if err := h.r.saveHistoryDevice(&securehistory.Device{ID: "history-device", BackupID: "backup"}); err != nil {
		t.Fatal(err)
	}
	h.restart()
	h.r.identity = keys.NewKeyPair() // e2ee.db was deleted and a new device registered
	h.r.startHistory(context.Background())
	if out := last(h.until(t)); out.State != HistoryNeedsPIN {
		t.Fatalf("outcome = %+v", out)
	}
	if h.store.item != nil || len(h.fake.fetches) != 0 {
		t.Errorf("item kept (%v) or used (%v)", h.store.item != nil, h.fake.fetches)
	}
}

func TestAnUnreadableStoredItemRefusesARestore(t *testing.T) {
	h := newHistoryHarness(t)
	h.r.cfg.HistoryDeviceError = "User interaction is not allowed."
	h.r.startHistory(context.Background())
	got := h.until(t)
	if out := last(got); out.State != HistoryFailed || got[len(got)-1].Error == "" {
		t.Fatalf("outcome = %+v", got[len(got)-1])
	}
	if err := h.r.restoreHistory(context.Background(), fakePIN); !errors.Is(err, ErrHistoryDeviceUnreadable) {
		t.Errorf("restore: %v", err)
	}
	if h.fake.recoverCalls != 0 || h.store.saves != 0 || h.store.deletes != 0 {
		t.Errorf("calls: recover %d, saves %d, deletes %d", h.fake.recoverCalls, h.store.saves, h.store.deletes)
	}
}

func TestAStoreThatFailsStopsTheRestoreBeforeMetaHearsOfTheDevice(t *testing.T) {
	h := newHistoryHarness(t)
	h.store.err = errors.New("keychain says no")
	if err := h.r.restoreHistory(context.Background(), fakePIN); err != nil {
		t.Fatal(err)
	}
	if out := last(h.until(t)); out.State != HistoryFailed {
		t.Fatalf("outcome = %+v", out)
	}
	if h.fake.addCalls != 0 {
		t.Error("Meta was told about a device that was not stored")
	}

	// Without a store at all, the same.
	h.r.store = nil
	if err := h.r.restoreHistory(context.Background(), fakePIN); err != nil {
		t.Fatal(err)
	}
	if out := last(h.until(t)); out.State != HistoryFailed || h.fake.addCalls != 0 {
		t.Fatalf("outcome = %+v, add calls %d", out, h.fake.addCalls)
	}
}

func TestALegacyHistoryFileMovesIntoTheStore(t *testing.T) {
	h := newHistoryHarness(t)
	path := filepath.Join(h.r.cfg.DataDir, legacyHistoryFile)
	legacy, err := json.Marshal(&securehistory.Device{ID: "history-device", BackupID: "backup", MailboxRootKey: []byte{1}})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, legacy, 0o600); err != nil {
		t.Fatal(err)
	}
	h.fake.pages["555"] = []fakePage{{msgs: []*securehistory.DecryptedMessage{message("a", "555", "hi", 20)}}}
	h.r.startHistory(context.Background())
	if out := last(h.until(t)); out.State != HistoryRestored || out.Messages != 1 {
		t.Fatalf("outcome = %+v", out)
	}
	if stored := h.store.stored(t); stored == nil || stored.Device.ID != "history-device" || !bytes.Equal(stored.Identity, h.r.identity.Pub[:]) {
		t.Fatalf("stored = %+v", stored)
	}
	noFiles(t, h.r.cfg.DataDir)
	if h.fake.recoverCalls != 0 || h.fake.addCalls != 0 {
		t.Errorf("calls: recover %d, add %d", h.fake.recoverCalls, h.fake.addCalls)
	}
}

func TestALegacyHistoryFileStaysWhenTheStoreRefusesIt(t *testing.T) {
	h := newHistoryHarness(t)
	path := filepath.Join(h.r.cfg.DataDir, legacyHistoryFile)
	if err := os.WriteFile(path, []byte(`{"id":"history-device","backup_id":"backup"}`), 0o600); err != nil {
		t.Fatal(err)
	}
	h.store.err = errors.New("keychain says no")
	h.r.startHistory(context.Background())
	if out := last(h.until(t)); out.State != HistoryFailed {
		t.Fatalf("outcome = %+v", out)
	}
	if _, err := os.Stat(path); err != nil {
		t.Errorf("the legacy file is gone: %v", err)
	}
}
