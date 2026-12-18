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

	"github.com/rs/zerolog"
	zlog "github.com/rs/zerolog/log"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waConsumerApplication"
	"go.mau.fi/whatsmeow/store"
	"go.mau.fi/whatsmeow/store/sqlstore"
	"go.mau.fi/whatsmeow/types/events"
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
}

// Session is one running account. Start returns at once; progress arrives as Events.
type Session struct {
	cancel context.CancelFunc
	done   chan struct{}
	logOut io.Closer
}

// Start validates cfg and begins logging in in the background. emit is called
// from background goroutines, one event at a time, until the session stops;
// the last event is always EventStopped.
func Start(cfg Config, emit func(Event)) (*Session, error) {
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
	s := &Session{cancel: cancel, done: make(chan struct{}), logOut: closer}
	r := &runner{cfg: cfg, log: log, cookies: c}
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
}

func (r *runner) run(ctx context.Context) error {
	cli := messagix.NewClient(r.cookies, r.log.With().Str("component", "messagix").Logger(), &messagix.Config{})
	user, tbl, err := cli.LoadMessagesPage(ctx)
	if err != nil {
		return fmt.Errorf("load messages page: %w", err)
	}
	r.emit(Event{Type: EventAccount, Account: &Account{ID: strconv.FormatInt(user.GetFBID(), 10), Name: user.GetName()}})
	if threads := threadsFrom(tbl); len(threads) > 0 {
		r.emit(Event{Type: EventThreads, Threads: threads})
	}

	connected := make(chan struct{}, 1)
	cli.SetEventHandler(func(_ context.Context, raw any) {
		switch evt := raw.(type) {
		case *table.LSTable:
			if threads := threadsFrom(evt); len(threads) > 0 {
				r.emit(Event{Type: EventThreads, Threads: threads})
			}
			for _, m := range messagesFrom(evt) {
				r.emit(Event{Type: EventMessage, Message: m})
			}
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

	if r.cfg.E2EE {
		select {
		case <-connected:
		case <-ctx.Done():
			return ctx.Err()
		}
		e2ee, err := r.connectE2EE(ctx, cli, user.GetFBID())
		if err != nil {
			r.emit(Event{Type: EventError, Error: "encrypted chats: " + err.Error()})
		} else {
			defer e2ee.Disconnect()
		}
	}
	<-ctx.Done()
	return ctx.Err()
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
	e2ee.AddEventHandler(func(raw any) {
		switch evt := raw.(type) {
		case *events.FBMessage:
			r.emit(Event{Type: EventMessage, Message: &Message{
				ID:        evt.Info.ID,
				ThreadID:  evt.Info.Chat.User,
				SenderID:  evt.Info.Sender.User,
				Text:      e2eeText(evt),
				Timestamp: evt.Info.Timestamp.UnixMilli(),
				Encrypted: true,
			}})
		case *events.UndecryptableMessage:
			r.emit(Event{Type: EventMessage, Message: &Message{
				ID:            evt.Info.ID,
				ThreadID:      evt.Info.Chat.User,
				SenderID:      evt.Info.Sender.User,
				Timestamp:     evt.Info.Timestamp.UnixMilli(),
				Encrypted:     true,
				Undecryptable: true,
			}})
		case *events.Connected:
			r.emit(Event{Type: EventEncryptedConnected})
		case *events.LoggedOut:
			r.emit(Event{Type: EventError, Error: "the encryption device was logged out"})
		}
	})
	if err := e2ee.Connect(); err != nil {
		return nil, fmt.Errorf("connect: %w", err)
	}
	return e2ee, nil
}

func e2eeText(evt *events.FBMessage) string {
	if app, ok := evt.Message.(*waConsumerApplication.ConsumerApplication); ok {
		return app.GetPayload().GetContent().GetMessageText().GetText()
	}
	return ""
}

func errString(err error) string {
	if err == nil {
		return ""
	}
	return err.Error()
}
