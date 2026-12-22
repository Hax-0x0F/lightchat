package session

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"strings"
	"sync"
	"syscall"
	"testing"
	"testing/synctest"
	"time"

	"github.com/rs/zerolog"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/store"
	waTypes "go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/mautrix-meta/pkg/messagix/cookies"
	"go.mau.fi/mautrix-meta/pkg/messagix/types"
)

// These tests run the libraries' own reconnect loops on synctest's fake clock,
// with a network that fails every request at once.

// outage is long enough for every delay to reach its limit. All delays are whole
// seconds, so the test never acts at the same instant as a reconnect loop.
const outage = time.Hour + 500*time.Millisecond

// deadNetwork fails every request and notes when it came.
type deadNetwork struct {
	mu     sync.Mutex
	dials  []time.Time
	status int // answer with this HTTP status instead of a network error
}

func (n *deadNetwork) RoundTrip(req *http.Request) (*http.Response, error) {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.dials = append(n.dials, time.Now())
	if n.status != 0 {
		return &http.Response{StatusCode: n.status, Header: http.Header{}, Body: io.NopCloser(strings.NewReader("")), Request: req}, nil
	}
	return nil, &net.OpError{Op: "dial", Net: "tcp", Err: syscall.ENETUNREACH}
}

func (n *deadNetwork) answer(status int) {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.status = status
}

func (n *deadNetwork) count() int {
	n.mu.Lock()
	defer n.mu.Unlock()
	return len(n.dials)
}

// gaps are the waits between the attempts so far.
func (n *deadNetwork) gaps() []time.Duration {
	n.mu.Lock()
	defer n.mu.Unlock()
	var out []time.Duration
	for i := 1; i < len(n.dials); i++ {
		out = append(out, n.dials[i].Sub(n.dials[i-1]))
	}
	return out
}

// wantLimited checks that the delays grew to the limit, stayed there and never
// fell below a second after the first attempts.
func wantLimited(t *testing.T, gaps []time.Duration) {
	t.Helper()
	if len(gaps) < 10 {
		t.Fatalf("only %d attempts to reconnect: %v", len(gaps), gaps)
	}
	for i, gap := range gaps {
		if gap > maxReconnectDelay {
			t.Errorf("wait %d is %v, over the limit of %v", i, gap, maxReconnectDelay)
		}
		if i > 0 && gap < time.Second {
			t.Errorf("wait %d is only %v", i, gap)
		}
	}
	if last := gaps[len(gaps)-1]; last != maxReconnectDelay {
		t.Errorf("the last wait is %v, want %v", last, maxReconnectDelay)
	}
}

func messagixClient(t *testing.T, network http.RoundTripper) *messagix.Client {
	t.Helper()
	cli := messagix.NewClient(&cookies.Cookies{Platform: types.Facebook}, zerolog.Nop(), &messagix.Config{})
	// A saved state stands in for the messages page.
	state, err := json.Marshal(map[string]any{
		"Timestamp": time.Now(),
		"Configs": map[string]any{"BrowserConfigTable": map[string]any{
			"CurrentUserInitialData": map[string]any{"ACCOUNT_ID": "1", "USER_ID": "1"},
		}},
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := cli.LoadState(state); err != nil {
		t.Fatal(err)
	}
	cli.GetHTTP().GetWebsocketDialer().HTTPClient.Transport = network
	return cli
}

// encryptedClient is the client connectE2EE gets, on the given network.
func encryptedClient(t *testing.T, network http.RoundTripper) *whatsmeow.Client {
	t.Helper()
	cli := messagixClient(t, network)
	cli.SetDevice(&store.Device{ID: &waTypes.JID{User: "1", Device: 1, Server: waTypes.MessengerServer}})
	e2ee, err := cli.PrepareE2EEClient()
	if err != nil {
		t.Fatal(err)
	}
	e2ee.SetWebsocketHTTPClient(&http.Client{Transport: network})
	return e2ee
}

func TestPlainConnectionKeepsTryingWithinTheLimit(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		network := &deadNetwork{}
		cli := messagixClient(t, network)
		if err := cli.Connect(t.Context()); err != nil {
			t.Fatal(err)
		}
		time.Sleep(outage)
		cli.Disconnect()
		wantLimited(t, network.gaps())
	})
}

func TestEncryptedConnectionKeepsTryingWithinTheLimit(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		network := &deadNetwork{}
		e2ee := encryptedClient(t, network)
		// The first connect fails too: it must not end encrypted chats.
		if err := connectEncrypted(t.Context(), e2ee, zerolog.Nop()); err != nil {
			t.Fatalf("a network error on the first connect is not final, got %v", err)
		}
		time.Sleep(outage)
		e2ee.Disconnect()
		wantLimited(t, network.gaps())
	})
}

func TestRefusedFirstEncryptedConnectIsRetried(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		network := &deadNetwork{status: http.StatusForbidden}
		e2ee := encryptedClient(t, network)
		if err := connectEncrypted(t.Context(), e2ee, zerolog.Nop()); err == nil {
			t.Fatal("want the error of the refused connect")
		}
		time.Sleep(outage)
		gaps := network.gaps()
		if len(gaps) < 10 || gaps[0] != minRefusedDelay || gaps[len(gaps)-1] != maxRefusedDelay {
			t.Fatalf("waits after a refusal = %v", gaps)
		}
		// Once the server no longer refuses, whatsmeow's own loop takes over.
		network.answer(0)
		time.Sleep(outage)
		e2ee.Disconnect()
		wantLimited(t, network.gaps()[len(gaps)+1:])
	})
}

func TestFailedTokenRefreshReconnects(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		network := &deadNetwork{}
		e2ee := encryptedClient(t, network)
		l := &encryptedLink{link: link{log: zerolog.Nop()}, e2ee: e2ee}
		l.handle(t.Context(), &events.CATRefreshError{Error: errors.New("network down")})
		time.Sleep(minRefusedDelay)
		synctest.Wait()
		if network.count() == 0 {
			t.Fatal("no new attempt after the token refresh failed")
		}
		e2ee.Disconnect()
	})
}

func TestStoppedSessionEndsWhatsmeowsLoop(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		network := &deadNetwork{}
		ctx, cancel := context.WithCancel(t.Context())
		e2ee := encryptedClient(t, network)
		if err := connectEncrypted(ctx, e2ee, zerolog.Nop()); err != nil {
			t.Fatal(err)
		}
		time.Sleep(outage)
		// No Disconnect: it can come too early to stop an attempt that just began.
		cancel()
		before := network.count()
		time.Sleep(outage)
		if after := network.count(); after > before+1 {
			t.Fatalf("%d attempts after the session stopped, want at most the one that was due", after-before)
		}
	})
}

func TestStoppedSessionDoesNotReconnect(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		network := &deadNetwork{status: http.StatusForbidden}
		ctx, cancel := context.WithCancel(t.Context())
		e2ee := encryptedClient(t, network)
		_ = connectEncrypted(ctx, e2ee, zerolog.Nop())
		cancel()
		e2ee.Disconnect()
		time.Sleep(outage)
		if network.count() != 1 {
			t.Fatalf("%d attempts, want only the first", network.count())
		}
	})
}

// whatsmeow compares the time since the last answered ping with the limit after
// each failed one, so a limit above the shortest interval would need two.
func TestFirstFailedPingDropsTheEncryptedConnection(t *testing.T) {
	if whatsmeow.KeepAliveMaxFailTime > whatsmeow.KeepAliveIntervalMin {
		t.Fatalf("pings may fail for %v, but come every %v", whatsmeow.KeepAliveMaxFailTime, whatsmeow.KeepAliveIntervalMin)
	}
	if noticed := whatsmeow.KeepAliveIntervalMax + whatsmeow.KeepAliveResponseDeadline; noticed > 40*time.Second {
		t.Fatalf("a dead encrypted connection takes %v to notice, which leaves too little of a minute to reconnect", noticed)
	}
}

func TestLinkLogsTheTimeOffline(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var out bytes.Buffer
		l := &link{log: zerolog.New(&out).Level(zerolog.InfoLevel)}
		l.up()
		l.lost()
		if strings.Contains(l.lostAt.String(), "m=") {
			t.Error("lostAt has a monotonic reading, which leaves out the time the Mac slept")
		}
		time.Sleep(time.Minute)
		l.lost() // a failed attempt to reconnect
		time.Sleep(9 * time.Minute)
		l.up()
		want := `{"level":"info","message":"Connected"}` + "\n" +
			`{"level":"info","message":"Connection lost"}` + "\n" +
			`{"level":"info","offline":"10m0s","message":"Connected again"}` + "\n"
		if out.String() != want {
			t.Fatalf("log:\n%swant:\n%s", out.String(), want)
		}
	})
}
