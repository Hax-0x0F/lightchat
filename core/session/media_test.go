package session

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/rs/zerolog"
	"go.mau.fi/mautrix-meta/pkg/messagix/securehistory"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waArmadilloApplication"
	"go.mau.fi/whatsmeow/proto/waArmadilloXMA"
	"go.mau.fi/whatsmeow/proto/waCommon"
	"go.mau.fi/whatsmeow/proto/waConsumerApplication"
	"go.mau.fi/whatsmeow/proto/waMediaTransport"
	"go.mau.fi/whatsmeow/types/events"
	"go.mau.fi/whatsmeow/util/cbcutil"
	"go.mau.fi/whatsmeow/util/hkdfutil"
	"google.golang.org/protobuf/proto"
)

func kinds(list []Attachment) string {
	out := make([]string, len(list))
	for i, a := range list {
		out[i] = string(a.Kind)
		if a.ViewOnce {
			out[i] += "(once)"
		}
		if a.Full != nil {
			out[i] += "+full"
		}
		if a.Thumbnail != nil {
			out[i] += "+thumb"
		}
	}
	return strings.Join(out, " ")
}

func TestPlainPhotosCarryWhatADownloadNeeds(t *testing.T) {
	photo := func(id string) *table.LSInsertBlobAttachment {
		return &table.LSInsertBlobAttachment{
			MessageId: "m1", ThreadKey: 7, AttachmentFbid: id, AttachmentType: table.AttachmentTypeImage, Filesize: 900,
			PreviewUrl: "https://scontent.xx.fbcdn.net/" + id, PreviewUrlMimeType: "image/jpeg", PreviewUrlExpirationTimestampMs: 99,
			PreviewWidth: 640, PreviewHeight: 480,
		}
	}
	msgs := messagesFrom(&table.LSTable{
		LSInsertMessage: []*table.LSInsertMessage{
			{MessageId: "m1", ThreadKey: 7, SenderId: 2, Text: "look", TimestampMs: 1000},
			{MessageId: "m2", ThreadKey: 7, SenderId: 2, Text: "only text", TimestampMs: 1001},
		},
		// Meta sent the second photo twice.
		LSInsertBlobAttachment: []*table.LSInsertBlobAttachment{photo("a"), photo("b"), photo("b")},
		LSInsertAttachment: []*table.LSInsertAttachment{{
			MessageId: "m1", AttachmentFbid: "c", AttachmentType: table.AttachmentTypeImage,
			PlayableUrl: "https://scontent.xx.fbcdn.net/c", PlayableUrlMimeType: "image/png",
			PreviewUrl: "https://scontent.xx.fbcdn.net/c-small", PreviewWidth: 100, PreviewHeight: 50,
		}},
	}, nil)
	if got := kinds(msgs[0].Attachments); got != "photo+full photo+full photo+full+thumb" || msgs[0].Text != "look" {
		t.Fatalf("attachments = %s, text %q", got, msgs[0].Text)
	}
	want := Attachment{
		ID: "a", Kind: AttachmentPhoto, MIMEType: "image/jpeg", Size: 900, Width: 640, Height: 480,
		Full:   &MediaSource{URL: "https://scontent.xx.fbcdn.net/a", Expires: 99, MIMEType: "image/jpeg", Width: 640, Height: 480},
		Origin: &MediaOrigin{ThreadID: "7", MessageID: "m1", Timestamp: 1000},
	}
	if !reflect.DeepEqual(msgs[0].Attachments[0], want) {
		t.Errorf("first photo = %+v", msgs[0].Attachments[0])
	}
	if msgs[0].Attachments[2].Thumbnail.URL != "https://scontent.xx.fbcdn.net/c-small" {
		t.Error("the thumbnail is not the preview")
	}
	if msgs[1].Attachments != nil {
		t.Errorf("a message without attachments has %v", kinds(msgs[1].Attachments))
	}
	if data, _ := json.Marshal(msgs[1]); strings.Contains(string(data), "attachments") {
		t.Errorf("a message without attachments says so: %s", data)
	}
}

func TestOtherPlainKindsComeWithoutADownload(t *testing.T) {
	const address = "https://video.xx.fbcdn.net/x"
	blob := func(id string, kind table.AttachmentType, mime string) *table.LSInsertBlobAttachment {
		return &table.LSInsertBlobAttachment{MessageId: "m", AttachmentFbid: id, AttachmentType: kind, PlayableUrl: address, PlayableUrlMimeType: mime, PreviewUrl: address + "p", PlayableDurationMs: 5}
	}
	got := attachmentsIn(&table.LSTable{
		LSInsertBlobAttachment: []*table.LSInsertBlobAttachment{
			blob("1", table.AttachmentTypeVideo, "video/mp4"), blob("2", table.AttachmentTypeAudio, "audio/mp4"),
			blob("3", table.AttachmentTypeFile, "application/pdf"), blob("4", table.AttachmentTypeAnimatedImage, "image/gif"),
			blob("5", table.AttachmentTypeNone, "video/mp4"), blob("6", table.AttachmentTypeCatalogItem, ""),
			blob("7", table.AttachmentTypeEphemeralImage, "image/jpeg"), blob("8", 999, "image/jpeg"),
		},
		LSInsertStickerAttachment: []*table.LSInsertStickerAttachment{{MessageId: "m", AccessibilitySummaryText: "a cat", PreviewUrl: address}},
		LSInsertXmaAttachment: []*table.LSInsertXmaAttachment{
			{MessageId: "m", AttachmentFbid: "l", TitleText: "Title", SubtitleText: "example.com"},
			{MessageId: "m", AttachmentFbid: "g", ShouldAutoplayVideo: true},
			{MessageId: "m", AttachmentFbid: "p", TitleText: "Poll"},
		},
		LSInsertAttachmentCta: []*table.LSInsertAttachmentCta{
			{AttachmentFbid: "l", Type_: "xma_web_url", ActionUrl: "https://l.facebook.com/l.php?u=https%3A%2F%2Fexample.com%2Fa%3Fb%3D1&h=x"},
			{AttachmentFbid: "p", Type_: "xma_poll_details", ActionUrl: "https://example.com"},
		},
	})["m"]
	if k := kinds(got); k != "video voice file gif video other photo(once) other link gif other sticker" {
		t.Fatalf("kinds = %s", k)
	}
	if got[0].Duration != 5 || got[8].Link != "https://example.com/a?b=1" || got[8].Title != "Title" || got[11].Title != "a cat" {
		t.Errorf("metadata is missing: %+v", got)
	}
	if data, _ := json.Marshal(got); strings.Contains(string(data), "fbcdn") {
		t.Error("an attachment without a download carries an address")
	}
}

// encrypt makes the file the media hosts would hold, with an invented key.
func encrypt(t *testing.T, plain []byte, info whatsmeow.MediaType) (file []byte, integral *waMediaTransport.WAMediaTransport_Integral) {
	t.Helper()
	key := bytes.Repeat([]byte{7}, 32)
	keys := hkdfutil.SHA256(key, nil, []byte(info), 112)
	file, err := cbcutil.Encrypt(keys[16:48], keys[:16], plain)
	if err != nil {
		t.Fatal(err)
	}
	h := hmac.New(sha256.New, keys[48:80])
	h.Write(keys[:16])
	h.Write(file)
	file = append(file, h.Sum(nil)[:mediaMACLength]...)
	sum, encSum := sha256.Sum256(plain), sha256.Sum256(file)
	return file, &waMediaTransport.WAMediaTransport_Integral{
		DirectPath: proto.String("/v/file.enc?oh=signed"), MediaKey: key, FileSHA256: sum[:], FileEncSHA256: encSum[:],
	}
}

func imageTransport(integral *waMediaTransport.WAMediaTransport_Integral) *waMediaTransport.ImageTransport {
	return &waMediaTransport.ImageTransport{
		Integral: &waMediaTransport.ImageTransport_Integral{Transport: &waMediaTransport.WAMediaTransport{
			Integral: integral,
			Ancillary: &waMediaTransport.WAMediaTransport_Ancillary{
				FileLength: proto.Uint64(1234), Mimetype: proto.String("image/jpeg"), ObjectID: proto.String("object"),
				Thumbnail: &waMediaTransport.WAMediaTransport_Ancillary_Thumbnail{
					JPEGThumbnail: []byte("small"), ThumbnailWidth: proto.Uint32(40), ThumbnailHeight: proto.Uint32(30),
				},
			},
		}},
		Ancillary: &waMediaTransport.ImageTransport_Ancillary{Width: proto.Uint32(800), Height: proto.Uint32(600)},
	}
}

func videoTransport(integral *waMediaTransport.WAMediaTransport_Integral, mime string, gif bool) *waMediaTransport.VideoTransport {
	return &waMediaTransport.VideoTransport{
		Integral: &waMediaTransport.VideoTransport_Integral{Transport: &waMediaTransport.WAMediaTransport{
			Integral: integral, Ancillary: &waMediaTransport.WAMediaTransport_Ancillary{Mimetype: &mime},
		}},
		Ancillary: &waMediaTransport.VideoTransport_Ancillary{Seconds: proto.Uint32(3), GifPlayback: &gif},
	}
}

func imageContent(t *testing.T, integral *waMediaTransport.WAMediaTransport_Integral, caption string) *waConsumerApplication.ConsumerApplication_Content {
	t.Helper()
	image := &waConsumerApplication.ConsumerApplication_ImageMessage{Caption: &waCommon.MessageText{Text: &caption}}
	if err := image.Set(imageTransport(integral)); err != nil {
		t.Fatal(err)
	}
	return &waConsumerApplication.ConsumerApplication_Content{Content: &waConsumerApplication.ConsumerApplication_Content_ImageMessage{ImageMessage: image}}
}

func TestEncryptedPhotoHasItsCaptionAndKey(t *testing.T) {
	_, integral := encrypt(t, []byte("photo"), whatsmeow.MediaImage)
	text, kind, list := e2eeContent(&events.FBMessage{Message: contentOf(imageContent(t, integral, "the caption"))})
	if text != "the caption" || kind != PreviewText || kinds(list) != "photo+full+thumb" {
		t.Fatalf("content = %q, %q, %s", text, kind, kinds(list))
	}
	a := list[0]
	if a.Width != 800 || a.Height != 600 || a.Size != 1234 || a.MIMEType != "image/jpeg" || a.ID != "object" {
		t.Errorf("photo = %+v", a)
	}
	if !bytes.Equal(a.Full.Key, integral.MediaKey) || a.Full.Path != integral.GetDirectPath() || a.Full.MediaType != "image" {
		t.Error("the photo lacks what a download needs")
	}
	if string(a.Thumbnail.Data) != "small" || a.Thumbnail.Width != 40 {
		t.Error("the thumbnail inside the message is missing")
	}
	if s := fmt.Sprintf("%v %+v", *a.Full, *a.Full); strings.Contains(s, "signed") {
		t.Errorf("a formatted source shows its address: %s", s)
	}
	if _, kind, _ := e2eeContent(&events.FBMessage{Message: contentOf(imageContent(t, integral, ""))}); kind != PreviewAttachment {
		t.Errorf("preview without a caption = %q", kind)
	}
}

func TestOtherEncryptedKinds(t *testing.T) {
	_, integral := encrypt(t, []byte("x"), whatsmeow.MediaVideo)
	video := func(mime string, gif bool) *waConsumerApplication.ConsumerApplication_VideoMessage {
		m := &waConsumerApplication.ConsumerApplication_VideoMessage{Caption: &waCommon.MessageText{Text: proto.String("clip")}}
		if err := m.Set(videoTransport(integral, mime, gif)); err != nil {
			t.Fatal(err)
		}
		return m
	}
	photo := imageContent(t, integral, "").GetImageMessage()
	type content = waConsumerApplication.ConsumerApplication_Content
	for _, c := range []struct {
		name, text, kinds string
		content           *content
	}{
		{"video", "clip", "video", &content{Content: &waConsumerApplication.ConsumerApplication_Content_VideoMessage{VideoMessage: video("video/mp4", false)}}},
		{"gif", "clip", "gif", &content{Content: &waConsumerApplication.ConsumerApplication_Content_VideoMessage{VideoMessage: video("video/mp4", true)}}},
		{"gif image", "clip", "gif", &content{Content: &waConsumerApplication.ConsumerApplication_Content_VideoMessage{VideoMessage: video("image/gif", false)}}},
		{"photo as video", "clip", "photo+full", &content{Content: &waConsumerApplication.ConsumerApplication_Content_VideoMessage{VideoMessage: video("image/jpeg", false)}}},
		{"voice", "", "voice", &content{Content: &waConsumerApplication.ConsumerApplication_Content_AudioMessage{}}},
		{"file", "", "file", &content{Content: &waConsumerApplication.ConsumerApplication_Content_DocumentMessage{}}},
		{"sticker", "", "sticker", &content{Content: &waConsumerApplication.ConsumerApplication_Content_StickerMessage{}}},
		{"unreadable photo", "", "photo", &content{Content: &waConsumerApplication.ConsumerApplication_Content_ImageMessage{}}},
		{"view once", "", "photo(once)", &content{Content: &waConsumerApplication.ConsumerApplication_Content_ViewOnceMessage{ViewOnceMessage: &waConsumerApplication.ConsumerApplication_ViewOnceMessage{
			ViewOnceContent: &waConsumerApplication.ConsumerApplication_ViewOnceMessage_ImageMessage{ImageMessage: photo},
		}}}},
		{"link", "see", "link", &content{Content: &waConsumerApplication.ConsumerApplication_Content_ExtendedTextMessage{ExtendedTextMessage: &waConsumerApplication.ConsumerApplication_ExtendedTextMessage{
			Text: &waCommon.MessageText{Text: proto.String("see")}, CanonicalURL: proto.String("https://example.com"), Title: proto.String("Example"),
		}}}},
	} {
		text, _, list := e2eeContent(&events.FBMessage{Message: contentOf(c.content)})
		if text != c.text || kinds(list) != c.kinds {
			t.Errorf("%s: %q, %s; want %q, %s", c.name, text, kinds(list), c.text, c.kinds)
		}
	}
}

func TestMessengersOwnEncryptedMessages(t *testing.T) {
	_, integral := encrypt(t, []byte("x"), whatsmeow.MediaImage)
	type content = waArmadilloApplication.Armadillo_Content
	gallery := &waArmadilloApplication.Armadillo_Content_ImageGalleryMessage{}
	if err := gallery.Set([]*waMediaTransport.ImageTransport{imageTransport(integral), imageTransport(integral), imageTransport(integral)}); err != nil {
		t.Fatal(err)
	}
	raven := func(kind waArmadilloApplication.Armadillo_Content_RavenMessage_EphemeralType) *content {
		m := &waArmadilloApplication.Armadillo_Content_RavenMessage{EphemeralType: &kind}
		if err := m.SetImageMessage(imageTransport(integral)); err != nil {
			t.Fatal(err)
		}
		return &content{Content: &waArmadilloApplication.Armadillo_Content_RavenMessage_{RavenMessage: m}}
	}
	for _, c := range []struct {
		name, text, kinds string
		content           *content
	}{
		{"gallery", "", "photo+full+thumb photo+full+thumb photo+full+thumb", &content{Content: &waArmadilloApplication.Armadillo_Content_ImageGalleryMessage_{ImageGalleryMessage: gallery}}},
		{"once", "", "photo(once)", raven(waArmadilloApplication.Armadillo_Content_RavenMessage_VIEW_ONCE)},
		{"replay", "", "photo(once)", raven(waArmadilloApplication.Armadillo_Content_RavenMessage_ALLOW_REPLAY)},
		{"kept", "", "photo+full+thumb", raven(waArmadilloApplication.Armadillo_Content_RavenMessage_KEEP_IN_CHAT)},
		{"shared link", "read this", "link", &content{Content: &waArmadilloApplication.Armadillo_Content_ExtendedContentMessage{ExtendedContentMessage: &waArmadilloXMA.ExtendedContentMessage{
			MessageText: proto.String("read this"), TitleText: proto.String("T"),
			Ctas: []*waArmadilloXMA.ExtendedContentMessage_CTA{{NativeURL: proto.String("fb://x"), ActionURL: proto.String("https://example.com")}},
		}}}},
	} {
		evt := &events.FBMessage{Message: &waArmadilloApplication.Armadillo{Payload: &waArmadilloApplication.Armadillo_Payload{
			Payload: &waArmadilloApplication.Armadillo_Payload_Content{Content: c.content},
		}}}
		text, _, list := e2eeContent(evt)
		if text != c.text || kinds(list) != c.kinds {
			t.Errorf("%s: %q, %s; want %q, %s", c.name, text, kinds(list), c.text, c.kinds)
		}
	}
}

func TestRestoredPhotoHasAFreshPathAndItsEditedCaption(t *testing.T) {
	_, integral := encrypt(t, []byte("photo"), whatsmeow.MediaImage)
	m := archiveMessage(&securehistory.DecryptedMessage{
		Message:       archived("9", "2", 5000, contentOf(imageContent(t, integral, "caption"))),
		Supplementals: map[string]*securehistory.DecryptedProtobuf{"e": archived("10", "2", 6000, editOf("9", "better caption"))},
		Attachments:   []securehistory.ArchiveAttachment{{ObjectID: "object", URL: "/v/fresh.enc?oh=new"}, {ObjectID: "other", URL: "/v/wrong"}},
	}, "77")
	if m == nil || m.Text != "better caption" || !m.History || kinds(m.Attachments) != "photo+full+thumb" {
		t.Fatalf("message = %+v", m)
	}
	a := m.Attachments[0]
	if a.Full.Path != "/v/fresh.enc?oh=new" || *a.Origin != (MediaOrigin{ThreadID: "77", MessageID: "9", Timestamp: 5000}) {
		t.Errorf("path %q, origin %+v", a.Full.Path, a.Origin)
	}
}

// mediaServer is a TLS server every host name leads to, so the rules for
// hosts stay in force.
type mediaServer struct {
	r        *runner
	backend  *fakeMedia
	mu       sync.Mutex
	requests []string // host and path
	log      bytes.Buffer
}

type fakeMedia struct {
	hostList []string
	hostsErr error
	onFetch  func(MediaOrigin) (*table.LSTable, error)
	fetches  int
}

func (f *fakeMedia) hosts(context.Context) ([]string, error) { return f.hostList, f.hostsErr }

func (f *fakeMedia) refetch(_ context.Context, _ int64, o MediaOrigin) (*table.LSTable, error) {
	f.fetches++
	return f.onFetch(o)
}

func newMediaServer(t *testing.T, handler http.HandlerFunc) *mediaServer {
	t.Helper()
	s := &mediaServer{backend: &fakeMedia{hostList: []string{"media.example"}}}
	srv := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		s.mu.Lock()
		s.requests = append(s.requests, req.Host+req.URL.Path)
		s.mu.Unlock()
		handler(w, req)
	}))
	t.Cleanup(srv.Close)
	transport := srv.Client().Transport.(*http.Transport).Clone()
	transport.TLSClientConfig.ServerName = "example.com" // what the test certificate is for
	transport.DialContext = func(ctx context.Context, network, _ string) (net.Conn, error) {
		return new(net.Dialer).DialContext(ctx, network, srv.Listener.Addr().String())
	}
	t.Cleanup(transport.CloseIdleConnections)
	s.r, _ = recordingRunner()
	s.r.log = zerolog.New(zerolog.SyncWriter(&s.log))
	s.r.media.transport, s.r.media.backend = transport, s.backend
	return s
}

// heap is a Memory that counts what was not freed.
type heap struct {
	mu   sync.Mutex
	live int
}

func (h *heap) realloc(old []byte, size int) []byte {
	h.mu.Lock()
	defer h.mu.Unlock()
	if old != nil {
		h.live--
	}
	if size == 0 {
		return nil
	}
	h.live++
	data := make([]byte, size)
	copy(data, old)
	return data
}

func (s *mediaServer) download(t *testing.T, a Attachment, thumbnail bool) ([]byte, error) {
	t.Helper()
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	h := &heap{}
	data, err := (&Session{ctx: ctx, cancel: cancel, r: s.r}).Download(t.Context(), a, thumbnail, h.realloc)
	want := 1
	if err != nil {
		want = 0
	}
	if h.live != want {
		t.Errorf("%d blocks are left, want %d", h.live, want)
	}
	text := s.log.String() + fmt.Sprint(err)
	for _, secret := range []string{"signed", "secret", "BwcH"} { // BwcH: the test key in base64
		if strings.Contains(text, secret) {
			t.Errorf("a log or an error holds %q: %s", secret, text)
		}
	}
	return data, err
}

func plainPhoto(address string) Attachment {
	return Attachment{
		ID: "a", Kind: AttachmentPhoto, Full: &MediaSource{URL: address},
		Origin: &MediaOrigin{ThreadID: "7", MessageID: "m1", Timestamp: 1000},
	}
}

func encryptedPhoto(t *testing.T, integral *waMediaTransport.WAMediaTransport_Integral) Attachment {
	t.Helper()
	_, _, list := e2eeContent(&events.FBMessage{Message: contentOf(imageContent(t, integral, ""))})
	m := &Message{ID: "9", ThreadID: "77", Timestamp: 5000}
	m.setAttachments(list)
	// What a store gives back after a restart.
	data, err := json.Marshal(m.Attachments[0])
	if err != nil {
		t.Fatal(err)
	}
	var stored Attachment
	if err := json.Unmarshal(data, &stored); err != nil {
		t.Fatal(err)
	}
	return stored
}

const plainAddress = "https://scontent.xx.fbcdn.net/photo.jpg?oh=signed"

func TestDownloadPlainPhoto(t *testing.T) {
	photo := bytes.Repeat([]byte("photo"), 200_000)
	for name, chunked := range map[string]bool{"known size": false, "unknown size": true} {
		s := newMediaServer(t, func(w http.ResponseWriter, _ *http.Request) {
			if chunked {
				w.(http.Flusher).Flush()
			} else {
				w.Header().Set("Content-Length", fmt.Sprint(len(photo)))
			}
			_, _ = w.Write(photo)
		})
		data, err := s.download(t, plainPhoto(plainAddress), false)
		if err != nil || !bytes.Equal(data, photo) {
			t.Errorf("%s: %d bytes, %v", name, len(data), err)
		}
	}
}

func TestDownloadEncryptedPhotoAndThumbnail(t *testing.T) {
	photo := bytes.Repeat([]byte("photo"), 200_001)
	file, integral := encrypt(t, photo, whatsmeow.MediaImage)
	s := newMediaServer(t, func(w http.ResponseWriter, req *http.Request) {
		if req.Host == "down.example" {
			w.WriteHeader(http.StatusBadGateway)
			return
		}
		if req.URL.Query().Get("mms-type") != "image" || req.URL.Query().Get("oh") != "signed" || req.URL.Query().Get("hash") == "" {
			t.Errorf("query = %s", req.URL.RawQuery)
		}
		_, _ = w.Write(file)
	})
	s.backend.hostList = []string{"down.example", "media.example"}
	a := encryptedPhoto(t, integral)
	if data, err := s.download(t, a, false); err != nil || !bytes.Equal(data, photo) {
		t.Errorf("photo: %d bytes, %v", len(data), err)
	}
	if data, err := s.download(t, a, true); err != nil || string(data) != "small" {
		t.Errorf("thumbnail: %q, %v", data, err)
	}
	if len(s.requests) != 2 {
		t.Errorf("requests = %v", s.requests)
	}
}

func TestDownloadRefusesADamagedEncryptedPhoto(t *testing.T) {
	file, integral := encrypt(t, []byte("photo"), whatsmeow.MediaImage)
	s := newMediaServer(t, func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write(file) })
	good := encryptedPhoto(t, integral)
	for name, change := range map[string]func(*MediaSource){
		"encrypted hash": func(m *MediaSource) { m.EncSHA256[0]++ },
		"file hash":      func(m *MediaSource) { m.SHA256[0]++ },
		"key":            func(m *MediaSource) { m.Key[0]++ },
	} {
		change(good.Full)
		if _, err := s.download(t, good, false); !errors.Is(err, ErrMediaDamaged) {
			t.Errorf("%s: %v", name, err)
		}
		good = encryptedPhoto(t, integral)
	}
	if _, err := s.download(t, good, false); err != nil {
		t.Errorf("the unchanged photo: %v", err)
	}
}

func TestDownloadStopsAtTheSizeLimit(t *testing.T) {
	block := make([]byte, 1<<20)
	for name, chunked := range map[string]bool{"known size": false, "unknown size": true} {
		s := newMediaServer(t, func(w http.ResponseWriter, _ *http.Request) {
			if !chunked {
				w.Header().Set("Content-Length", fmt.Sprint(maxPhotoSize+1))
			}
			for range maxPhotoSize>>20 + 1 {
				if _, err := w.Write(block); err != nil {
					return
				}
			}
		})
		if _, err := s.download(t, plainPhoto(plainAddress), false); !errors.Is(err, ErrMediaTooLarge) {
			t.Errorf("%s: %v", name, err)
		}
	}
}

func TestDownloadKeepsToMetasHosts(t *testing.T) {
	s := newMediaServer(t, func(w http.ResponseWriter, req *http.Request) {
		http.Redirect(w, req, "https://evil.example/secret", http.StatusFound)
	})
	for _, address := range []string{
		"http://scontent.xx.fbcdn.net/secret", "https://evil.example/secret", "https://evilfbcdn.net/secret",
		"https://fbcdn.net.evil.example/secret", "https://scontent.xx.fbcdn.net@evil.example/secret", "file:///secret", "https://%zz/secret",
	} {
		if _, err := s.download(t, plainPhoto(address), false); !errors.Is(err, ErrMediaAddress) {
			t.Errorf("%s: %v", address, err)
		}
	}
	if len(s.requests) != 0 {
		t.Fatalf("requests went out: %v", s.requests)
	}
	if _, err := s.download(t, plainPhoto(plainAddress), false); !errors.Is(err, ErrMediaAddress) {
		t.Errorf("a redirect: %v", err)
	}
	if len(s.requests) != 1 {
		t.Errorf("the redirect was followed: %v", s.requests)
	}
}

func TestDownloadTellsWhyThereIsNoFile(t *testing.T) {
	status := http.StatusNotFound
	s := newMediaServer(t, func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(status) })
	if _, err := s.download(t, plainPhoto(plainAddress), false); !errors.Is(err, ErrMediaGone) {
		t.Errorf("404: %v", err)
	}
	status = http.StatusInternalServerError
	if _, err := s.download(t, plainPhoto(plainAddress), false); err == nil || errors.Is(err, ErrMediaGone) || errors.Is(err, ErrMediaOffline) {
		t.Errorf("500: %v", err)
	}
	if _, err := s.download(t, plainPhoto(plainAddress), true); !errors.Is(err, ErrNoMedia) {
		t.Errorf("no thumbnail: %v", err)
	}
	if _, err := s.download(t, Attachment{Kind: AttachmentVideo, Full: &MediaSource{URL: plainAddress}}, false); !errors.Is(err, ErrNoMedia) {
		t.Errorf("a video: %v", err)
	}
	_, integral := encrypt(t, []byte("photo"), whatsmeow.MediaImage)
	s.backend.hostsErr = errors.New("websocket not connected")
	if _, err := s.download(t, encryptedPhoto(t, integral), false); !errors.Is(err, ErrMediaOffline) {
		t.Errorf("no encrypted connection: %v", err)
	}
	s.r.media.transport.(*http.Transport).DialContext = func(context.Context, string, string) (net.Conn, error) {
		return nil, errors.New("no route to host")
	}
	s.r.media.transport.(*http.Transport).CloseIdleConnections()
	if _, err := s.download(t, plainPhoto(plainAddress), false); !errors.Is(err, ErrMediaOffline) {
		t.Errorf("no network: %v", err)
	}
}

func TestACutOffDownloadIsANetworkError(t *testing.T) {
	s := newMediaServer(t, func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Length", "1000")
		_, _ = w.Write([]byte("part"))
	})
	if _, err := s.download(t, plainPhoto(plainAddress), false); !errors.Is(err, ErrMediaOffline) {
		t.Errorf("err = %v", err)
	}
}

func TestDownloadsStopWithTheSession(t *testing.T) {
	const downloads = 3
	arrived := make(chan struct{}, downloads)
	s := newMediaServer(t, func(w http.ResponseWriter, req *http.Request) {
		w.Header().Set("Content-Length", "1000")
		w.(http.Flusher).Flush()
		arrived <- struct{}{}
		<-req.Context().Done()
	})
	ctx, stop := context.WithCancel(t.Context())
	session := &Session{ctx: ctx, cancel: stop, r: s.r}
	h := &heap{}
	results := make(chan error, downloads)
	for range downloads {
		go func() {
			_, err := session.Download(t.Context(), plainPhoto(plainAddress), false, h.realloc)
			results <- err
		}()
	}
	for range downloads {
		<-arrived // all of them run at once
	}
	stop()
	for range downloads {
		if err := <-results; !errors.Is(err, ErrMediaStopped) {
			t.Errorf("err = %v", err)
		}
	}
	if h.live != 0 {
		t.Errorf("%d blocks are left", h.live)
	}
}

// expiredServer answers 403 for every address but the ones with "fresh".
func expiredServer(t *testing.T, file []byte) *mediaServer {
	return newMediaServer(t, func(w http.ResponseWriter, req *http.Request) {
		if !strings.Contains(req.URL.Path, "fresh") {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		_, _ = w.Write(file)
	})
}

// pageWith is what Meta answers when a message is asked for again: a page of
// the chat, with new addresses.
func pageWith(address string) *table.LSTable {
	return &table.LSTable{
		LSInsertNewMessageRange: []*table.LSInsertNewMessageRange{{ThreadKey: 7}},
		LSUpsertMessage: []*table.LSUpsertMessage{
			{MessageId: "m0", ThreadKey: 7, Text: "older", TimestampMs: 900},
			{MessageId: "m1", ThreadKey: 7, TimestampMs: 1000},
		},
		LSInsertMessage: []*table.LSInsertMessage{{MessageId: "new", ThreadKey: 7, Text: "new", TimestampMs: 2000}},
		LSInsertBlobAttachment: []*table.LSInsertBlobAttachment{{
			MessageId: "m1", AttachmentFbid: "a", AttachmentType: table.AttachmentTypeImage, PreviewUrl: address,
		}},
	}
}

func TestAnExpiredPlainAddressIsRenewedOnce(t *testing.T) {
	s := expiredServer(t, []byte("photo"))
	var emitted []string
	s.r.emit = func(e Event) {
		if e.Type == EventMessage {
			emitted = append(emitted, e.Message.ID)
		}
	}
	s.backend.onFetch = func(o MediaOrigin) (*table.LSTable, error) {
		if o != (MediaOrigin{ThreadID: "7", MessageID: "m1", Timestamp: 1000}) {
			t.Errorf("asked for %+v", o)
		}
		s.r.applyTable(pageWith("https://scontent.xx.fbcdn.net/fresh?oh=signed"))
		return nil, nil
	}
	if data, err := s.download(t, plainPhoto(plainAddress), false); err != nil || string(data) != "photo" {
		t.Fatalf("%q, %v", data, err)
	}
	if fmt.Sprint(emitted) != "[new]" {
		t.Errorf("the app got %v, want only the new message", emitted)
	}
	// Without a waiting download the same page is an ordinary sync.
	emitted = nil
	s.r.applyTable(pageWith(plainAddress))
	if len(emitted) != 3 {
		t.Errorf("the app got %v, want all three", emitted)
	}

	// The new address does not work either: one more try, no loop.
	s.backend.fetches, s.requests = 0, nil
	s.backend.onFetch = func(MediaOrigin) (*table.LSTable, error) {
		return pageWith("https://scontent.xx.fbcdn.net/stale?oh=signed"), nil
	}
	if _, err := s.download(t, plainPhoto(plainAddress), false); !errors.Is(err, ErrMediaGone) || s.backend.fetches != 1 || len(s.requests) != 2 {
		t.Errorf("%v after %d requests to Meta and %v", err, s.backend.fetches, s.requests)
	}
	s.backend.onFetch = func(MediaOrigin) (*table.LSTable, error) { return nil, ErrNotConnected }
	if _, err := s.download(t, plainPhoto(plainAddress), false); !errors.Is(err, ErrMediaOffline) {
		t.Errorf("not connected: %v", err)
	}
}

func TestExpiredPhotosOfOnePageNeedOneRequest(t *testing.T) {
	s := expiredServer(t, []byte("photo"))
	var waiting sync.WaitGroup
	waiting.Add(5)
	s.r.media.refetching.Lock() // until all five wait
	s.backend.onFetch = func(MediaOrigin) (*table.LSTable, error) {
		return pageWith("https://scontent.xx.fbcdn.net/fresh?oh=signed"), nil
	}
	var done sync.WaitGroup
	for range 5 {
		done.Go(func() {
			data, err := s.r.download(t.Context(), plainPhoto(plainAddress), false, (&heap{}).realloc)
			if err != nil || string(data) != "photo" {
				t.Errorf("%q, %v", data, err)
			}
		})
	}
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(time.Millisecond) {
		s.r.media.mu.Lock()
		n := len(s.r.media.wanted)
		s.r.media.mu.Unlock()
		if n == 5 {
			break
		} else if time.Now().After(deadline) {
			t.Fatalf("%d downloads wait", n)
		}
	}
	s.r.media.refetching.Unlock()
	done.Wait()
	if s.backend.fetches != 1 {
		t.Errorf("Meta was asked %d times", s.backend.fetches)
	}
}

func TestAnExpiredEncryptedPathIsRenewedFromTheBackup(t *testing.T) {
	file, integral := encrypt(t, []byte("photo"), whatsmeow.MediaImage)
	s := expiredServer(t, file)
	a := encryptedPhoto(t, integral)
	if _, err := s.download(t, a, false); !errors.Is(err, ErrMediaGone) {
		t.Errorf("without a history device: %v", err)
	}
	archive := &fakeArchive{newPath: "/v/fresh.enc?oh=signed"}
	s.r.archive, s.r.history.device = archive, &securehistory.Device{ID: "1"}
	if data, err := s.download(t, a, false); err != nil || string(data) != "photo" {
		t.Errorf("%q, %v", data, err)
	}
	archive.resignErr = errors.New("not in the backup")
	if _, err := s.download(t, a, false); !errors.Is(err, ErrMediaGone) {
		t.Errorf("Meta refused: %v", err)
	}
}

// LightCore's tests decode the same text; it is one attachment of every shape.
func TestAttachmentJSONContract(t *testing.T) {
	got, err := json.Marshal(Event{Type: EventMessage, Message: &Message{
		ID: "9", ThreadID: "77", SenderID: "2", Text: "caption", Timestamp: 5000, Encrypted: true,
		Attachments: []Attachment{
			{ID: "o", Kind: AttachmentPhoto, MIMEType: "image/jpeg", Size: 1234, Width: 800, Height: 600,
				Full:      &MediaSource{Path: "/v/f?oh=1", MediaType: "image", ObjectID: "o", Key: []byte("key"), SHA256: []byte("sum"), EncSHA256: []byte("enc")},
				Thumbnail: &MediaSource{Width: 40, Height: 30, Data: []byte("small")},
				Origin:    &MediaOrigin{ThreadID: "77", MessageID: "9", Timestamp: 5000}},
			{ID: "p", Kind: AttachmentPhoto, Full: &MediaSource{URL: "https://scontent.xx.fbcdn.net/p?oh=1&oe=2", Expires: 6000},
				Origin: &MediaOrigin{ThreadID: "77", MessageID: "9", Timestamp: 5000}},
			{Kind: AttachmentPhoto, ViewOnce: true},
			{Kind: AttachmentVoice, Duration: 3000},
			{Kind: AttachmentFile, Name: "a.pdf"},
			{Kind: AttachmentLink, Title: "T", Subtitle: "S", Link: "https://example.com"},
		},
	}})
	if err != nil {
		t.Fatal(err)
	}
	want := `{"type":"message","message":{"id":"9","thread_id":"77","sender_id":"2","text":"caption","timestamp_ms":5000,"encrypted":true,"attachments":[` +
		`{"id":"o","kind":"photo","mime_type":"image/jpeg","size":1234,"width":800,"height":600,` +
		`"full":{"path":"/v/f?oh=1","media_type":"image","object_id":"o","key":"a2V5","sha256":"c3Vt","enc_sha256":"ZW5j"},` +
		`"thumbnail":{"width":40,"height":30,"data":"c21hbGw="},"origin":{"thread_id":"77","message_id":"9","timestamp_ms":5000}},` +
		`{"id":"p","kind":"photo","full":{"url":"https://scontent.xx.fbcdn.net/p?oh=1\u0026oe=2","expires_ms":6000},"origin":{"thread_id":"77","message_id":"9","timestamp_ms":5000}},` +
		`{"kind":"photo","view_once":true},{"kind":"voice","duration_ms":3000},{"kind":"file","name":"a.pdf"},` +
		`{"kind":"link","title":"T","subtitle":"S","link":"https://example.com"}]}}`
	if string(got) != want {
		t.Fatalf("JSON contract changed:\n got %s\nwant %s", got, want)
	}
}
