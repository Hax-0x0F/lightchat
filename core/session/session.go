// Package session runs one Messenger account through messagix and reports what
// happens as Events. It is the only place that knows messagix; the C bridge in
// cmd/lightcore and the Swift app see Events as JSON.
package session

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"time"

	"github.com/rs/zerolog"
	zlog "github.com/rs/zerolog/log"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waConsumerApplication"
	"go.mau.fi/whatsmeow/store"
	"go.mau.fi/whatsmeow/store/sqlstore"
	waTypes "go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	"go.mau.fi/whatsmeow/util/keys"
	waLog "go.mau.fi/whatsmeow/util/log"

	_ "github.com/mattn/go-sqlite3" // device store for end-to-end encryption

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/mautrix-meta/pkg/messagix/cookies"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	"go.mau.fi/mautrix-meta/pkg/messagix/types"
)

// Config starts a session. Cookies are the Facebook session cookies the app
// read from its login web view; DataDir holds the encryption device store.
type Config struct {
	Cookies map[string]string `json:"cookies"`
	DataDir string            `json:"data_dir"`
	E2EE    bool              `json:"e2ee"`
	// LogPath receives the session's and messagix's log. Empty discards it.
	LogPath string `json:"log_path,omitempty"`
	// Debug logs at debug level instead of info. Never trace: it logs request bodies.
	Debug bool `json:"debug,omitempty"`
	// ThreadPages is how many older pages of threads to fetch per sync group
	// after connecting; 0 means DefaultThreadPages, -1 none.
	ThreadPages int `json:"thread_pages,omitempty"`
	// HistoryPages is how many pages of HistoryPageSize messages to restore
	// per encrypted chat; 0 means DefaultHistoryPages, -1 none.
	HistoryPages int `json:"history_pages,omitempty"`
	// NoNewDevice refuses to register an encryption device when DataDir holds
	// none, so a check can only use the device registered earlier.
	NoNewDevice bool `json:"no_new_device,omitempty"`
	// HistoryDevice is the item Start's HistoryStore saved last, read back by
	// the app from the Keychain; empty when there is none. It holds keys:
	// never log a Config.
	HistoryDevice []byte `json:"history_device,omitempty"`
	// HistoryDeviceError says why the app could not read that item; core then
	// reports a failed restore and refuses RestoreHistory.
	HistoryDeviceError string `json:"history_device_error,omitempty"`
}

// DefaultThreadPages fetches older threads in a few pages, like mautrix-meta's
// thread backfill, with ThreadPageDelay between pages to stay clear of rate limits.
const DefaultThreadPages = 10

const ThreadPageDelay = 2 * time.Second

// threadRangeTimeout bounds each wait for Meta's range update of encrypted threads.
const threadRangeTimeout = 30 * time.Second

// Sync groups Meta keeps threads in: 1 for plain chats, 95 for encrypted ones.
const (
	syncGroupPlain     = 1
	syncGroupEncrypted = 95
)

// Session is one running account. Start returns at once; progress arrives as Events.
type Session struct {
	ctx    context.Context // done when the session stops
	cancel context.CancelFunc
	done   chan struct{}
	logOut io.Closer
	r      *runner
}

// Start validates cfg and begins logging in in the background. emit is called
// from background goroutines, one event at a time, until the session stops;
// the last event is always EventStopped. store keeps the history device; with
// nil, RestoreHistory fails before it adds one.
func Start(cfg Config, emit func(Event), store HistoryStore) (*Session, error) {
	c, err := parseCookies(cfg.Cookies)
	if err != nil {
		return nil, err
	}
	if cfg.E2EE && cfg.DataDir == "" {
		return nil, errors.New("e2ee needs data_dir for the device store")
	}
	log, closer, err := newLogger(cfg)
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithCancel(context.Background())
	r := &runner{cfg: cfg, log: log, cookies: c, store: store, inbox: newInbox(), pins: newPins(), threadsLoaded: make(chan struct{})}
	r.history.stored, r.cfg.HistoryDevice = cfg.HistoryDevice, nil
	s := &Session{ctx: ctx, cancel: cancel, done: make(chan struct{}), logOut: closer, r: r}
	var mu sync.Mutex
	r.emit = func(e Event) {
		mu.Lock()
		defer mu.Unlock()
		emit(e)
	}
	go func() {
		defer close(s.done)
		err := r.run(ctx)
		if err != nil && !errors.Is(err, context.Canceled) {
			r.emit(Event{Type: EventError, Error: err.Error()})
		}
		r.emit(Event{Type: EventStopped})
	}()
	return s, nil
}

// Stop disconnects and waits until the last event has been emitted.
func (s *Session) Stop() {
	s.cancel()
	<-s.done
	if s.logOut != nil {
		_ = s.logOut.Close()
	}
}

func parseCookies(values map[string]string) (*cookies.Cookies, error) {
	c := &cookies.Cookies{Platform: types.Facebook}
	named := make(map[cookies.MetaCookieName]string, len(values))
	for k, v := range values {
		named[cookies.MetaCookieName(k)] = v
	}
	c.UpdateValues(named)
	if missing := c.GetMissingCookieNames(); len(missing) > 0 {
		return nil, fmt.Errorf("session cookies are missing %v", missing)
	}
	return c, nil
}

// newLogger sends the session's log and zerolog's global logger, which parts of
// messagix use directly (docs/findings/messagix.md), to cfg.LogPath.
func newLogger(cfg Config) (zerolog.Logger, io.Closer, error) {
	level := zerolog.InfoLevel
	if cfg.Debug {
		level = zerolog.DebugLevel
	}
	var out io.Writer = io.Discard
	var closer io.Closer
	if cfg.LogPath != "" {
		if err := os.MkdirAll(filepath.Dir(cfg.LogPath), 0o700); err != nil {
			return zerolog.Logger{}, nil, err
		}
		f, err := os.OpenFile(cfg.LogPath, os.O_WRONLY|os.O_CREATE|os.O_APPEND, 0o600)
		if err != nil {
			return zerolog.Logger{}, nil, err
		}
		out, closer = f, f
	}
	log := zerolog.New(out).Level(level).With().Timestamp().Logger()
	zlog.Logger = log
	return log, closer, nil
}

type runner struct {
	cfg     Config
	log     zerolog.Logger
	cookies *cookies.Cookies
	emit    func(Event)
	store   HistoryStore
	inbox   *inbox
	pins    *pins
	// threadsLoaded closes when the older threads have been fetched.
	threadsLoaded chan struct{}

	mu        sync.Mutex // guards the fields below
	cli       *messagix.Client
	e2ee      *whatsmeow.Client
	accountID string
	fbid      int64
	fetching  map[string]bool // encrypted groups whose participants were asked for
	archive   historyArchive  // set once the encryption device is known
	identity  *keys.KeyPair   // the encryption device's identity key
	history   historyRestore
}

func (r *runner) emitThreads() {
	threads := r.inbox.snapshot()
	if e := r.log.Debug(); e.Enabled() {
		previews, participants := 0, 0
		for _, t := range threads {
			if t.Preview != nil {
				previews++
			}
			if len(t.Participants) > 0 {
				participants++
			}
		}
		e.Int("threads", len(threads)).Int("with_preview", previews).Int("with_participants", participants).Msg("Thread list")
	}
	r.emit(Event{Type: EventThreads, Threads: threads})
}

// applyTable folds a sync table into the thread list and emits what changed:
// unpinned chats, the thread list, then the table's messages.
func (r *runner) applyTable(tbl *table.LSTable) {
	r.logPins(tbl)
	r.applyPins(tbl)
	changed := r.inbox.apply(tbl)
	msgs := messagesFrom(tbl, r.pins)
	for _, m := range msgs {
		changed = r.inbox.noteMessage(m) || changed
	}
	if changed {
		r.emitThreads()
	}
	for _, m := range msgs {
		r.emit(Event{Type: EventMessage, Message: m})
	}
}

func (r *runner) run(ctx context.Context) error {
	cli := messagix.NewClient(r.cookies, r.log.With().Str("component", "messagix").Logger(), &messagix.Config{})
	user, tbl, err := cli.LoadMessagesPage(ctx)
	if err != nil {
		return fmt.Errorf("load messages page: %w", err)
	}
	r.mu.Lock()
	r.cli, r.accountID, r.fbid = cli, strconv.FormatInt(user.GetFBID(), 10), user.GetFBID()
	r.mu.Unlock()
	r.emit(Event{Type: EventAccount, Account: &Account{ID: strconv.FormatInt(user.GetFBID(), 10), Name: user.GetName()}})
	r.inbox.setAccount(user.GetFBID(), user.GetName())
	r.log.Debug().Strs("table_fields", tbl.NonNilFields()).Msg("Messages page table")
	// The messages page carries the latest messages of the first chats.
	r.applyTable(tbl)

	connected := make(chan struct{}, 1)
	cli.SetEventHandler(func(_ context.Context, raw any) {
		switch evt := raw.(type) {
		case *table.LSTable:
			r.log.Debug().Strs("table_fields", evt.NonNilFields()).Msg("Socket table")
			r.applyTable(evt)
		case *messagix.ConnectedEvent, *messagix.ReconnectedEvent:
			r.emit(Event{Type: EventConnected})
			select {
			case connected <- struct{}{}:
			default:
			}
		case *messagix.TransientDisconnectEvent:
			r.emit(Event{Type: EventDisconnected, Error: errString(evt.Err)})
		case *messagix.PermanentErrorEvent:
			r.emit(Event{Type: EventError, Error: errString(evt.Err)})
		}
	})
	if err := cli.Connect(ctx); err != nil {
		return fmt.Errorf("connect: %w", err)
	}
	defer cli.Disconnect()

	select {
	case <-connected:
	case <-ctx.Done():
		return ctx.Err()
	}
	go func() {
		defer close(r.threadsLoaded)
		r.fetchOlderThreads(ctx, cli)
	}()
	if r.cfg.E2EE {
		e2ee, err := r.connectE2EE(ctx, cli, user.GetFBID())
		if err != nil {
			r.emit(Event{Type: EventError, Error: "encrypted chats: " + err.Error()})
		} else {
			r.mu.Lock()
			r.e2ee = e2ee
			r.mu.Unlock()
			defer e2ee.Disconnect()
			go r.startHistory(ctx)
		}
	}
	<-ctx.Done()
	return ctx.Err()
}

// fetchOlderThreads pages back through both sync groups the way
// mautrix-meta's thread backfill does. Pages arrive as LSTable events too, so
// the inbox sees them through the normal event handler.
func (r *runner) fetchOlderThreads(ctx context.Context, cli *messagix.Client) {
	pages := r.cfg.ThreadPages
	if pages == 0 {
		pages = DefaultThreadPages
	}
	if pages < 0 {
		return
	}
	for _, group := range []int64{syncGroupPlain, syncGroupEncrypted} {
		log := r.log.With().Int64("sync_group", group).Logger()
		// Encrypted threads come as a range update after the initial fetch;
		// plain threads are paged from the key store the messages page set.
		if group == syncGroupEncrypted {
			waitCtx, cancel := context.WithTimeout(ctx, threadRangeTimeout)
			err := cli.WaitForInitialThreadRange(waitCtx, group)
			cancel()
			if ctx.Err() != nil {
				return
			} else if err != nil {
				log.Info().Err(err).Msg("No range of encrypted threads arrived")
				continue
			}
		}
		var prevMin int64
		for page := 0; page < pages; page++ {
			gen := cli.ThreadRangeGeneration(group)
			keys, tbl, err := cli.FetchMoreThreads(ctx, group)
			if err != nil {
				log.Warn().Err(err).Msg("Fetching older threads failed")
				break
			}
			if r.inbox.apply(tbl) {
				r.emitThreads()
			}
			if group == syncGroupEncrypted {
				waitCtx, cancel := context.WithTimeout(ctx, threadRangeTimeout)
				err := cli.WaitForThreadRange(waitCtx, group, gen)
				cancel()
				if ctx.Err() != nil {
					return
				} else if err != nil {
					log.Info().Err(err).Msg("Page of encrypted threads did not arrive")
					break
				}
				keys = cli.GetSyncGroupKeyStore(group)
			}
			if (group == syncGroupPlain && tbl == nil) || keys == nil || !keys.HasMoreBefore || keys.MinThreadKey == prevMin {
				break
			}
			prevMin = keys.MinThreadKey
			select {
			case <-time.After(ThreadPageDelay):
			case <-ctx.Done():
				return
			}
		}
	}
	r.log.Info().Int("threads", len(r.inbox.snapshot())).Msg("Fetched older threads")
}

// connectE2EE loads the device registered earlier or registers one, the way
// mautrix-meta's connectE2EE does.
func (r *runner) connectE2EE(ctx context.Context, cli *messagix.Client, fbid int64) (*whatsmeow.Client, error) {
	if err := os.MkdirAll(r.cfg.DataDir, 0o700); err != nil {
		return nil, err
	}
	dbPath := filepath.Join(r.cfg.DataDir, "e2ee.db")
	waLogger := waLog.Zerolog(r.log.With().Str("component", "e2ee").Logger())
	container, err := sqlstore.New(ctx, "sqlite3", "file:"+dbPath+"?_foreign_keys=on&_busy_timeout=5000", waLogger)
	if err != nil {
		return nil, fmt.Errorf("open device store: %w", err)
	}
	if err := os.Chmod(dbPath, 0o600); err != nil {
		return nil, err
	}
	devices, err := container.GetAllDevices(ctx)
	if err != nil {
		return nil, err
	}
	var device *store.Device
	if len(devices) > 0 {
		device = devices[0]
		cli.SetDevice(device)
	} else if r.cfg.NoNewDevice {
		return nil, ErrNoEncryptionDevice
	} else {
		device = container.NewDevice()
		if suggested := cli.MessengerLite.GetSuggestedDeviceID(); suggested != [16]byte{} {
			device.FacebookUUID = suggested
		}
		cli.SetDevice(device)
		if err := cli.RegisterE2EE(ctx, fbid); err != nil {
			return nil, fmt.Errorf("register device: %w", err)
		}
		if err := device.Save(ctx); err != nil {
			return nil, fmt.Errorf("save device: %w", err)
		}
	}
	e2ee, err := cli.PrepareE2EEClient()
	if err != nil {
		return nil, fmt.Errorf("prepare client: %w", err)
	}
	r.mu.Lock()
	r.archive = messagixArchive{c: cli.GetSecureHistoryClient()}
	r.identity = device.IdentityKey
	r.mu.Unlock()
	e2ee.AddEventHandler(func(raw any) {
		switch evt := raw.(type) {
		case *events.FBMessage:
			text, kind := e2eeContent(evt)
			r.encryptedMessage(ctx, e2ee, evt.Info.Chat, evt.Info.IsGroup, &Message{
				ID:          evt.Info.ID,
				ThreadID:    evt.Info.Chat.User,
				SenderID:    evt.Info.Sender.User,
				Text:        text,
				Timestamp:   evt.Info.Timestamp.UnixMilli(),
				Encrypted:   true,
				previewKind: kind,
			})
		case *events.UndecryptableMessage:
			r.encryptedMessage(ctx, e2ee, evt.Info.Chat, evt.Info.IsGroup, &Message{
				ID:            evt.Info.ID,
				ThreadID:      evt.Info.Chat.User,
				SenderID:      evt.Info.Sender.User,
				Timestamp:     evt.Info.Timestamp.UnixMilli(),
				Encrypted:     true,
				Undecryptable: true,
				previewKind:   PreviewUndecryptable,
			})
		case *events.Connected:
			r.emit(Event{Type: EventEncryptedConnected})
			go r.fetchGroupParticipants(ctx, e2ee)
		case *events.LoggedOut:
			r.emit(Event{Type: EventError, Error: "the encryption device was logged out"})
		}
	})
	if err := e2ee.Connect(); err != nil {
		return nil, fmt.Errorf("connect: %w", err)
	}
	return e2ee, nil
}

// encryptedMessage lists the chat of an encrypted message, makes the message
// its preview, emits both, and asks for the participants of a group the
// thread list does not know them for.
func (r *runner) encryptedMessage(ctx context.Context, e2ee *whatsmeow.Client, chat waTypes.JID, group bool, m *Message) {
	changed := r.inbox.seen(m.ThreadID, group, m.Timestamp)
	changed = r.inbox.noteMessage(m) || changed
	if changed {
		r.emitThreads()
	}
	r.emit(Event{Type: EventMessage, Message: m})
	if group && e2ee != nil && r.inbox.needsParticipants(m.ThreadID) {
		go r.fetchParticipants(ctx, e2ee, chat)
	}
}

// e2eeContent reads the text of an encrypted message and what it shows as in
// the chat list. Reactions, edits and poll votes leave the preview alone.
func e2eeContent(evt *events.FBMessage) (string, PreviewKind) {
	app, ok := evt.Message.(*waConsumerApplication.ConsumerApplication)
	if !ok {
		return "", PreviewOther
	}
	content := app.GetPayload().GetContent()
	switch c := content.GetContent().(type) {
	case *waConsumerApplication.ConsumerApplication_Content_MessageText:
		return c.MessageText.GetText(), PreviewText
	case *waConsumerApplication.ConsumerApplication_Content_ExtendedTextMessage:
		return c.ExtendedTextMessage.GetText().GetText(), PreviewText
	case *waConsumerApplication.ConsumerApplication_Content_ImageMessage,
		*waConsumerApplication.ConsumerApplication_Content_VideoMessage,
		*waConsumerApplication.ConsumerApplication_Content_AudioMessage,
		*waConsumerApplication.ConsumerApplication_Content_DocumentMessage,
		*waConsumerApplication.ConsumerApplication_Content_StickerMessage,
		*waConsumerApplication.ConsumerApplication_Content_ViewOnceMessage:
		return "", PreviewAttachment
	case *waConsumerApplication.ConsumerApplication_Content_ReactionMessage,
		*waConsumerApplication.ConsumerApplication_Content_EditMessage,
		*waConsumerApplication.ConsumerApplication_Content_PollUpdateMessage:
		return "", ""
	case nil:
		// No content: an application message such as a revoke.
		return "", ""
	default:
		return "", PreviewOther
	}
}

// groupInfoDelay spaces out group lookups so a long list does not hit rate limits.
const groupInfoDelay = 500 * time.Millisecond

// fetchGroupParticipants asks the encryption client for the participants of every
// encrypted group whose participants the sync did not carry.
func (r *runner) fetchGroupParticipants(ctx context.Context, e2ee *whatsmeow.Client) {
	for _, t := range r.inbox.snapshot() {
		if t.Kind != ThreadGroup || !t.Encrypted || !r.inbox.needsParticipants(t.ID) {
			continue
		}
		jid, err := chatJID(t)
		if err != nil {
			continue
		}
		r.fetchParticipants(ctx, e2ee, jid)
		select {
		case <-time.After(groupInfoDelay):
		case <-ctx.Done():
			return
		}
	}
}

func (r *runner) fetchParticipants(ctx context.Context, e2ee *whatsmeow.Client, jid waTypes.JID) {
	if !r.claimParticipantsFetch(jid.User) {
		return
	}
	info, err := e2ee.GetGroupInfo(ctx, jid)
	if err != nil {
		r.log.Info().Err(err).Msg("Fetching participants of an encrypted group failed")
		r.releaseParticipantsFetch(jid.User)
		return
	}
	ids := make([]int64, 0, len(info.Participants))
	for _, p := range info.Participants {
		if id, err := strconv.ParseInt(p.JID.User, 10, 64); err == nil {
			ids = append(ids, id)
		}
	}
	r.log.Debug().Int("participants", len(ids)).Msg("Encrypted group participants")
	if r.inbox.setParticipants(jid.User, ids) {
		r.emitThreads()
	}
}

// claimParticipantsFetch makes sure each group is looked up once at a time.
func (r *runner) claimParticipantsFetch(id string) bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.fetching == nil {
		r.fetching = make(map[string]bool)
	}
	if r.fetching[id] {
		return false
	}
	r.fetching[id] = true
	return true
}

func (r *runner) releaseParticipantsFetch(id string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	delete(r.fetching, id)
}

func errString(err error) string {
	if err == nil {
		return ""
	}
	return err.Error()
}

// applyPins records pin changes before the table's messages go out, so they
// carry the right mark, and reports chats whose pin was removed.
func (r *runner) applyPins(tbl *table.LSTable) {
	for _, key := range r.pins.apply(tbl) {
		r.emit(Event{Type: EventUnpinned, ThreadID: threadIDString(key)})
	}
}

// logPins logs pin records and the matching messages' timestamps, never text.
func (r *runner) logPins(tbl *table.LSTable) {
	for _, p := range tbl.LSSetPinnedMessage {
		r.log.Debug().Int64("thread", p.ThreadKey).Str("message", p.MessageId).Int64("pinned_ms", p.PinnedTimestampMs).Msg("Pinned message record")
	}
	for _, m := range messagesFrom(tbl, nil) {
		for _, p := range tbl.LSSetPinnedMessage {
			if p.MessageId == m.ID {
				r.log.Debug().Str("message", m.ID).Int64("timestamp_ms", m.Timestamp).Msg("Pinned message arrived as message")
			}
		}
	}
}
