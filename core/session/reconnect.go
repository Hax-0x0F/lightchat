package session

import (
	"context"
	"errors"
	"sync"
	"time"

	"github.com/rs/zerolog"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/store"
	"go.mau.fi/whatsmeow/types/events"

	"go.mau.fi/mautrix-meta/pkg/messagix"
)

// maxReconnectDelay bounds the wait between two attempts to reconnect, for both
// connections. An attempt that hangs while the network returns can take 30
// seconds more, which still leaves both connections back within a minute.
const maxReconnectDelay = 20 * time.Second

// whatsmeowDelayStep is how much whatsmeow adds to its delay per failed attempt.
const whatsmeowDelayStep = 2 * time.Second

// Delays between our own attempts at an encrypted connection that whatsmeow gave
// up on. The server answered and refused, so they grow further than the ones above.
const (
	minRefusedDelay = 2 * time.Second
	maxRefusedDelay = 5 * time.Minute
)

// Both limits are package variables of the libraries. Setting them here, before
// any session exists, keeps clear of the goroutines that read them.
func init() {
	messagix.MaxConnectBackoff = maxReconnectDelay
	// whatsmeow drops a dead socket only after pings failed for this long, 3
	// minutes by default. Pings are at least KeepAliveIntervalMin apart, so with
	// this value the first one without an answer drops it.
	whatsmeow.KeepAliveMaxFailTime = whatsmeow.KeepAliveIntervalMin
}

// link logs when a connection goes away and when it is back.
type link struct {
	log    zerolog.Logger
	mu     sync.Mutex
	lostAt time.Time // zero while connected and before the first connect
}

// lost notes that the connection is gone. Further failed attempts change nothing.
func (l *link) lost() {
	l.mu.Lock()
	defer l.mu.Unlock()
	if !l.lostAt.IsZero() {
		return
	}
	// Round drops the monotonic clock, which stands still while the Mac sleeps.
	l.lostAt = time.Now().Round(0)
	l.log.Info().Msg("Connection lost")
}

func (l *link) up() {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.lostAt.IsZero() {
		l.log.Info().Msg("Connected")
		return
	}
	l.log.Info().Stringer("offline", time.Since(l.lostAt).Round(time.Second)).Msg("Connected again")
	l.lostAt = time.Time{}
}

// encryptedLink keeps the encrypted connection up. whatsmeow reconnects by itself
// after a network error; the rest is here: a limit on its delay, and new attempts
// where it gives up although the reason can pass.
type encryptedLink struct {
	link
	e2ee *whatsmeow.Client

	refusedMu sync.Mutex
	refused   time.Duration // the last delay before an attempt of our own; 0 once connected
}

// connectEncrypted connects e2ee and keeps it connected until ctx is done. It
// returns the error of a first attempt that failed for another reason than the
// network, and goes on trying.
func connectEncrypted(ctx context.Context, e2ee *whatsmeow.Client, log zerolog.Logger) error {
	l := &encryptedLink{link: link{log: log}, e2ee: e2ee}
	e2ee.InitialAutoReconnect = true
	e2ee.AutoReconnectHook = func(error) bool {
		// whatsmeow calls this on the goroutine that reads the counter next.
		e2ee.AutoReconnectErrors = min(e2ee.AutoReconnectErrors, int(maxReconnectDelay/whatsmeowDelayStep))
		// An attempt that starts just as the session stops clears whatsmeow's own
		// mark of a wanted disconnect, and would go on forever.
		return ctx.Err() == nil
	}
	e2ee.AddEventHandler(func(evt any) { l.handle(ctx, evt) })
	err := e2ee.Connect()
	if err != nil {
		l.lost()
		go l.retry(ctx)
	}
	return err
}

func (l *encryptedLink) handle(ctx context.Context, raw any) {
	switch evt := raw.(type) {
	case *events.Connected:
		l.refusedMu.Lock()
		l.refused = 0
		l.refusedMu.Unlock()
		l.up()
	case *events.Disconnected:
		l.lost()
	case *events.KeepAliveTimeout:
		l.log.Info().Int("failed_pings", evt.ErrorCount).Msg("No answer to a ping")
	case *events.CATRefreshError:
		// The token for the encrypted connection expired and fetching a new one
		// failed, which a network that is only just back can cause.
		l.lost()
		l.log.Warn().Err(evt.Error).Msg("Refreshing the encrypted connection's token failed")
		go l.retry(ctx)
	case events.PermanentDisconnect:
		l.lost()
		l.log.Warn().Str("reason", evt.PermanentDisconnectDescription()).Msg("Connection closed for good")
	}
}

// retry connects again after a growing delay, until whatsmeow takes over.
func (l *encryptedLink) retry(ctx context.Context) {
	for {
		delay := l.nextRefusedDelay()
		l.log.Info().Stringer("reconnect_in", delay).Msg("Connecting again later")
		select {
		case <-time.After(delay):
		case <-ctx.Done():
			return
		}
		l.e2ee.Disconnect() // the refused socket may still be open
		err := l.e2ee.Connect()
		if ctx.Err() != nil {
			// The session stopped meanwhile, and its own Disconnect may have come first.
			l.e2ee.Disconnect()
			return
		}
		if err == nil || errors.Is(err, store.ErrDeviceDeleted) {
			return
		}
		l.log.Warn().Err(err).Msg("Connecting failed")
	}
}

func (l *encryptedLink) nextRefusedDelay() time.Duration {
	l.refusedMu.Lock()
	defer l.refusedMu.Unlock()
	l.refused = min(max(2*l.refused, minRefusedDelay), maxRefusedDelay)
	return l.refused
}
