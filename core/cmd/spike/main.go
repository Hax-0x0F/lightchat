// Command spike checks whether one Messenger account works through messagix.
//
// It loads the account's session cookies from a file written by spike-login,
// lists the threads Messenger returns on login, prints incoming messages, and
// with -e2ee registers an end-to-end encryption device and prints decrypted
// messages too. It never sends anything to a chat and never prints cookies.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"path/filepath"
	"syscall"
	"time"

	_ "github.com/mattn/go-sqlite3"
	"github.com/rs/zerolog"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waConsumerApplication"
	"go.mau.fi/whatsmeow/store"
	"go.mau.fi/whatsmeow/store/sqlstore"
	"go.mau.fi/whatsmeow/types/events"
	waLog "go.mau.fi/whatsmeow/util/log"

	"go.mau.fi/mautrix-meta/pkg/messagix"
	"go.mau.fi/mautrix-meta/pkg/messagix/cookies"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	"go.mau.fi/mautrix-meta/pkg/messagix/types"
)

func main() {
	home, _ := os.UserHomeDir()
	defaultDir := filepath.Join(home, "Library", "Application Support", "lightchat-spike")
	dir := flag.String("dir", defaultDir, "directory with cookies.json; the e2ee device store is kept here too")
	e2ee := flag.Bool("e2ee", false, "register an end-to-end encryption device on the account and print decrypted messages")
	verbose := flag.Bool("v", false, "log messagix at debug level (never at trace, which would log request bodies)")
	flag.Parse()

	level := zerolog.InfoLevel
	if *verbose {
		level = zerolog.DebugLevel
	}
	log := zerolog.New(zerolog.ConsoleWriter{Out: os.Stderr, TimeFormat: time.TimeOnly}).
		Level(level).With().Timestamp().Logger()

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	if err := run(ctx, log, *dir, *e2ee); err != nil && !errors.Is(err, context.Canceled) {
		fmt.Fprintln(os.Stderr, "spike:", err)
		os.Exit(1)
	}
}

func loadCookies(dir string) (*cookies.Cookies, error) {
	path := filepath.Join(dir, "cookies.json")
	info, err := os.Stat(path)
	if err != nil {
		return nil, fmt.Errorf("no session: run spike-login first (%w)", err)
	}
	if info.Mode().Perm()&0o077 != 0 {
		return nil, fmt.Errorf("%s is readable by other users; chmod 600 it", path)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	c := &cookies.Cookies{}
	if err := json.Unmarshal(data, c); err != nil {
		return nil, fmt.Errorf("parse %s: %w", path, err)
	}
	c.Platform = types.Facebook
	if missing := c.GetMissingCookieNames(); len(missing) > 0 {
		return nil, fmt.Errorf("session is missing cookies %v: log in again with spike-login", missing)
	}
	return c, nil
}

func run(ctx context.Context, log zerolog.Logger, dir string, e2ee bool) error {
	c, err := loadCookies(dir)
	if err != nil {
		return err
	}
	cli := messagix.NewClient(c, log.With().Str("component", "messagix").Logger(), &messagix.Config{})

	user, tbl, err := cli.LoadMessagesPage(ctx)
	if err != nil {
		return fmt.Errorf("load messages page: %w", err)
	}
	fmt.Printf("Logged in as %s (%d)\n", user.GetName(), user.GetFBID())
	printThreads(tbl)

	connected := make(chan struct{}, 1)
	cli.SetEventHandler(func(_ context.Context, evt any) {
		switch evt := evt.(type) {
		case *table.LSTable:
			printMessages(evt)
		case *messagix.ConnectedEvent:
			fmt.Println("Connected to the realtime socket; waiting for messages (Ctrl-C to stop)")
			select {
			case connected <- struct{}{}:
			default:
			}
		case *messagix.TransientDisconnectEvent:
			fmt.Println("Socket disconnected:", evt.Err)
		case *messagix.ReconnectedEvent:
			fmt.Println("Socket reconnected")
		}
	})
	if err := cli.Connect(ctx); err != nil {
		return fmt.Errorf("connect: %w", err)
	}
	defer cli.Disconnect()

	if e2ee {
		select {
		case <-connected:
		case <-ctx.Done():
			return ctx.Err()
		}
		e2eeCli, err := connectE2EE(ctx, log, cli, dir, user.GetFBID())
		if err != nil {
			return fmt.Errorf("e2ee: %w", err)
		}
		defer e2eeCli.Disconnect()
	}

	<-ctx.Done()
	return ctx.Err()
}

func printThreads(tbl *table.LSTable) {
	if tbl == nil {
		return
	}
	fmt.Printf("%d threads in the first page:\n", len(tbl.LSDeleteThenInsertThread))
	for _, t := range tbl.LSDeleteThenInsertThread {
		name := t.ThreadName
		if name == "" {
			name = fmt.Sprintf("(thread %d)", t.ThreadKey)
		}
		fmt.Printf("  %-40s type=%d last=%s\n", name, t.ThreadType,
			time.UnixMilli(t.LastActivityTimestampMs).Format(time.DateTime))
	}
}

func printMessages(tbl *table.LSTable) {
	for _, m := range tbl.LSInsertMessage {
		fmt.Printf("[%d] %d: %s\n", m.ThreadKey, m.SenderId, m.Text)
	}
	for _, m := range tbl.LSUpsertMessage {
		fmt.Printf("[%d] %d (upsert): %s\n", m.ThreadKey, m.SenderId, m.Text)
	}
}

// connectE2EE loads or registers the spike's encryption device, kept in
// e2ee.db next to the cookies, the way mautrix-meta's connectE2EE does.
func connectE2EE(ctx context.Context, log zerolog.Logger, cli *messagix.Client, dir string, fbid int64) (*whatsmeow.Client, error) {
	waLogger := waLog.Zerolog(log.With().Str("component", "e2ee").Logger())
	dbPath := filepath.Join(dir, "e2ee.db")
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
		fmt.Println("Using the encryption device registered earlier:", device.ID)
	} else {
		device = container.NewDevice()
		if suggested := cli.MessengerLite.GetSuggestedDeviceID(); suggested != [16]byte{} {
			device.FacebookUUID = suggested
		}
		cli.SetDevice(device)
		fmt.Println("Registering a new encryption device on the account")
		if err := cli.RegisterE2EE(ctx, fbid); err != nil {
			return nil, fmt.Errorf("register device: %w", err)
		}
		if err := device.Save(ctx); err != nil {
			return nil, fmt.Errorf("save device: %w", err)
		}
		fmt.Println("Registered encryption device", device.ID)
	}

	e2eeCli, err := cli.PrepareE2EEClient()
	if err != nil {
		return nil, fmt.Errorf("prepare client: %w", err)
	}
	e2eeCli.AddEventHandler(func(evt any) {
		switch evt := evt.(type) {
		case *events.FBMessage:
			text := fmt.Sprintf("(%T)", evt.Message)
			if app, ok := evt.Message.(*waConsumerApplication.ConsumerApplication); ok {
				if t := app.GetPayload().GetContent().GetMessageText().GetText(); t != "" {
					text = t
				}
			}
			fmt.Printf("[e2ee %s] %s: %s\n", evt.Info.Chat.User, evt.Info.Sender.User, text)
		case *events.UndecryptableMessage:
			fmt.Printf("[e2ee %s] undecryptable message from %s\n", evt.Info.Chat.User, evt.Info.Sender.User)
		case *events.Connected:
			fmt.Println("Connected to the encrypted socket")
		case *events.LoggedOut:
			fmt.Println("The encryption device was logged out")
		}
	})
	if err := e2eeCli.Connect(); err != nil {
		return nil, fmt.Errorf("connect: %w", err)
	}
	return e2eeCli, nil
}
