package session

import (
	"cmp"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"go.mau.fi/mautrix-meta/pkg/messagix/securehistory"
	"go.mau.fi/mautrix-meta/pkg/messagix/socket"
	"go.mau.fi/mautrix-meta/pkg/messagix/table"
	"go.mau.fi/mautrix-meta/pkg/messagix/useragent"
	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waArmadilloApplication"
	"go.mau.fi/whatsmeow/proto/waArmadilloXMA"
	"go.mau.fi/whatsmeow/proto/waConsumerApplication"
	"go.mau.fi/whatsmeow/proto/waMediaTransport"
	"go.mau.fi/whatsmeow/types/events"
	"go.mau.fi/whatsmeow/util/cbcutil"
	"go.mau.fi/whatsmeow/util/hkdfutil"
)

// AttachmentKind says what an attachment is. The values are part of the JSON
// contract with the Swift app, which reads one it does not know as other.
type AttachmentKind string

const (
	AttachmentPhoto   AttachmentKind = "photo"
	AttachmentVideo   AttachmentKind = "video"
	AttachmentSticker AttachmentKind = "sticker"
	AttachmentGIF     AttachmentKind = "gif"
	AttachmentVoice   AttachmentKind = "voice"
	AttachmentFile    AttachmentKind = "file"
	AttachmentLink    AttachmentKind = "link"
	AttachmentOther   AttachmentKind = "other"
)

// Attachment is one thing a message carries besides its text. It holds all
// that Session.Download needs, so one that was stored works after a restart.
// Its sources hold media keys and signed addresses: never log an Attachment.
//
// Zero and empty mean that Meta did not say. What Meta sends for each kind:
// docs/findings/media.md.
type Attachment struct {
	// ID is Meta's ID of the attachment; it may be empty.
	ID       string         `json:"id,omitempty"`
	Kind     AttachmentKind `json:"kind"`
	MIMEType string         `json:"mime_type,omitempty"`
	Size     int64          `json:"size,omitempty"`
	Width    int64          `json:"width,omitempty"`
	Height   int64          `json:"height,omitempty"`
	Duration int64          `json:"duration_ms,omitempty"`
	// Name is a file name.
	Name string `json:"name,omitempty"`
	// Title and Subtitle are the texts of a link preview; Title is also Meta's
	// description of a sticker.
	Title    string `json:"title,omitempty"`
	Subtitle string `json:"subtitle,omitempty"`
	// Link is where a link preview leads.
	Link string `json:"link,omitempty"`
	// ViewOnce marks a photo or video its sender let the others open once. It
	// has no source, so neither its key nor its address is ever stored.
	ViewOnce bool `json:"view_once,omitempty"`

	// Full and Thumbnail say where the file and a small version of it are. Only
	// photos have them so far. Without a Thumbnail, Full is all there is.
	Full      *MediaSource `json:"full,omitempty"`
	Thumbnail *MediaSource `json:"thumbnail,omitempty"`
	// Origin is set with Full, to ask Meta for a new address with.
	Origin *MediaOrigin `json:"origin,omitempty"`
}

// MediaSource is where one file is and how to read it: an address (plain
// chats), a path with a media key (encrypted chats), or the bytes themselves.
type MediaSource struct {
	MIMEType string `json:"mime_type,omitempty"`
	Width    int64  `json:"width,omitempty"`
	Height   int64  `json:"height,omitempty"`

	// URL is a signed address, which stops working at Expires.
	URL     string `json:"url,omitempty"`
	Expires int64  `json:"expires_ms,omitempty"`

	// Path is a signed path on the hosts Meta names to the encryption client.
	// MediaType is what those hosts call the file ("image"), which is also part
	// of how its keys are derived. ObjectID names it in the encrypted backup.
	Path      string `json:"path,omitempty"`
	MediaType string `json:"media_type,omitempty"`
	ObjectID  string `json:"object_id,omitempty"`
	Key       []byte `json:"key,omitempty"`
	SHA256    []byte `json:"sha256,omitempty"`
	EncSHA256 []byte `json:"enc_sha256,omitempty"`

	// Data is a small thumbnail that came inside the message.
	Data []byte `json:"data,omitempty"`
}

// String keeps the secrets of a source out of a text it is formatted into.
func (MediaSource) String() string { return "(media source)" }

// MediaOrigin is the message an attachment came with.
type MediaOrigin struct {
	ThreadID  string `json:"thread_id"`
	MessageID string `json:"message_id"`
	Timestamp int64  `json:"timestamp_ms"`
}

// setAttachments gives m its attachments. Those that can be downloaded get
// m as their origin; call it once m has its ID, thread and time.
func (m *Message) setAttachments(list []Attachment) {
	for i := range list {
		if list[i].Full != nil {
			list[i].Origin = &MediaOrigin{ThreadID: m.ThreadID, MessageID: m.ID, Timestamp: m.Timestamp}
		}
	}
	m.Attachments = list
}

// plainMedia is what LSInsertBlobAttachment and LSInsertAttachment have in common.
type plainMedia struct {
	message, id, name            string
	kind                         table.AttachmentType
	permanent                    bool // an ephemeral type that may be opened again
	mime                         string
	size, duration               int64
	playable, playableMIME       string
	playableExpires              int64
	preview, previewMIME         string
	previewExpires               int64
	previewWidth, previewHeight  int64
	largePreview, hasOriginalSum bool
}

func blobMedia(a *table.LSInsertBlobAttachment) plainMedia {
	return plainMedia{
		message: a.MessageId, id: a.AttachmentFbid, name: a.Filename, kind: a.AttachmentType, mime: a.AttachmentMimeType,
		size: a.Filesize, duration: a.PlayableDurationMs,
		playable: a.PlayableUrl, playableMIME: a.PlayableUrlMimeType, playableExpires: a.PlayableUrlExpirationTimestampMs,
		preview: a.PreviewUrl, previewMIME: a.PreviewUrlMimeType, previewExpires: a.PreviewUrlExpirationTimestampMs,
		previewWidth: a.PreviewWidth, previewHeight: a.PreviewHeight,
		largePreview: a.PreviewUrlLarge != "", hasOriginalSum: a.OriginalFileHash != "",
	}
}

func legacyMedia(a *table.LSInsertAttachment) plainMedia {
	return plainMedia{
		message: a.MessageId, id: a.AttachmentFbid, name: a.Filename, kind: a.AttachmentType, mime: a.AttachmentMimeType,
		permanent: a.EphemeralMediaViewMode == table.EphemeralMediaPermanent,
		size:      a.Filesize, duration: a.PlayableDurationMs,
		playable: a.PlayableUrl, playableMIME: a.PlayableUrlMimeType, playableExpires: a.PlayableUrlExpirationTimestampMs,
		preview: a.PreviewUrl, previewMIME: a.PreviewUrlMimeType, previewExpires: a.PreviewUrlExpirationTimestampMs,
		previewWidth: a.PreviewWidth, previewHeight: a.PreviewHeight, hasOriginalSum: a.OriginalFileHash != "",
	}
}

func plainMediaIn(tbl *table.LSTable) []plainMedia {
	out := make([]plainMedia, 0, len(tbl.LSInsertBlobAttachment)+len(tbl.LSInsertAttachment))
	for _, a := range tbl.LSInsertBlobAttachment {
		out = append(out, blobMedia(a))
	}
	for _, a := range tbl.LSInsertAttachment {
		out = append(out, legacyMedia(a))
	}
	return out
}

// attachment picks the addresses the way mautrix-meta does (pkg/msgconv,
// blobAttachmentToMatrix): the playable one is the file, and without it the
// preview is.
func (p plainMedia) attachment() Attachment {
	a := Attachment{
		ID: p.id, Name: p.name, Size: p.size, Duration: p.duration, Width: p.previewWidth, Height: p.previewHeight,
		MIMEType: cmp.Or(p.playableMIME, p.mime),
	}
	if p.playable == "" {
		a.MIMEType = cmp.Or(p.previewMIME, p.mime)
	}
	a.Kind, a.ViewOnce = plainKind(p.kind, a.MIMEType)
	a.ViewOnce = a.ViewOnce && !p.permanent
	if a.Kind != AttachmentPhoto || a.ViewOnce {
		return a
	}
	preview := &MediaSource{URL: p.preview, Expires: p.previewExpires, MIMEType: p.previewMIME, Width: p.previewWidth, Height: p.previewHeight}
	switch {
	case p.playable != "":
		a.Full = &MediaSource{URL: p.playable, Expires: p.playableExpires, MIMEType: a.MIMEType}
		if p.preview != "" && p.preview != p.playable {
			a.Thumbnail = preview
		}
	case p.preview != "":
		a.Full = preview
	}
	return a
}

// plainKind reads Meta's type of a plain attachment, and its MIME type when
// Meta gave none. The second result marks a type that is opened once.
func plainKind(t table.AttachmentType, mime string) (AttachmentKind, bool) {
	switch t {
	case table.AttachmentTypeImage:
		return AttachmentPhoto, false
	case table.AttachmentTypeEphemeralImage:
		return AttachmentPhoto, true
	case table.AttachmentTypeVideo:
		return AttachmentVideo, false
	case table.AttachmentTypeEphemeralVideo:
		return AttachmentVideo, true
	case table.AttachmentTypeAnimatedImage:
		return AttachmentGIF, false
	case table.AttachmentTypeAudio, table.AttachmentTypeSoundBite:
		return AttachmentVoice, false
	case table.AttachmentTypeFile:
		return AttachmentFile, false
	case table.AttachmentTypeSticker, table.AttachmentTypeSelfieSticker, table.AttachmentTypeThirdPartySticker:
		return AttachmentSticker, false
	case table.AttachmentTypeNone:
		switch major, _, _ := strings.Cut(mime, "/"); major {
		case "image":
			return AttachmentPhoto, false
		case "video":
			return AttachmentVideo, false
		case "audio":
			return AttachmentVoice, false
		}
	}
	return AttachmentOther, false
}

// attachmentsIn lists the attachments tbl carries, by message ID.
func attachmentsIn(tbl *table.LSTable) map[string][]Attachment {
	out := make(map[string][]Attachment)
	// Meta sometimes sends the same attachment of a message twice
	// (mautrix-meta, pkg/msgconv, ToMatrix).
	type key struct{ message, id string }
	seen := make(map[key]bool)
	for _, p := range plainMediaIn(tbl) {
		if k := (key{p.message, p.id}); p.id != "" {
			if seen[k] {
				continue
			}
			seen[k] = true
		}
		out[p.message] = append(out[p.message], p.attachment())
	}
	ctas := make(map[string]*table.LSInsertAttachmentCta, len(tbl.LSInsertAttachmentCta))
	for _, c := range tbl.LSInsertAttachmentCta {
		ctas[c.AttachmentFbid] = c
	}
	for _, x := range tbl.LSInsertXmaAttachment {
		out[x.MessageId] = append(out[x.MessageId], xmaAttachment(x, ctas[x.AttachmentFbid]))
	}
	for _, s := range tbl.LSInsertStickerAttachment {
		out[s.MessageId] = append(out[s.MessageId], Attachment{
			ID: s.AttachmentFbid, Kind: AttachmentSticker, Title: s.AccessibilitySummaryText,
			MIMEType: cmp.Or(s.PlayableUrlMimeType, s.PreviewUrlMimeType), Width: s.PreviewWidth, Height: s.PreviewHeight,
		})
	}
	return out
}

// xmaAttachment reads what Meta calls an XMA: a link preview, a shared post, a
// GIF from a search, and also a call, a poll or a live location.
func xmaAttachment(x *table.LSInsertXmaAttachment, cta *table.LSInsertAttachmentCta) Attachment {
	a := Attachment{
		ID: x.AttachmentFbid, Kind: AttachmentOther, Name: x.Filename, Size: x.Filesize,
		MIMEType: cmp.Or(x.PlayableUrlMimeType, x.PreviewUrlMimeType), Width: x.PreviewWidth, Height: x.PreviewHeight,
		Title: x.TitleText, Subtitle: x.SubtitleText,
	}
	link, ctaType := x.ActionUrl, ""
	if cta != nil {
		link, ctaType = cmp.Or(cta.ActionUrl, link), cta.Type_
	}
	switch {
	case x.ShouldAutoplayVideo, x.AttachmentType == table.AttachmentTypeAnimatedImage:
		a.Kind = AttachmentGIF
	case strings.HasPrefix(ctaType, "xma_poll_"), ctaType == "xma_live_location_sharing":
	default:
		if a.Link = webLink(link); a.Link != "" {
			a.Kind = AttachmentLink
		}
	}
	return a
}

// webLink returns link when it leads to a web page, without the page Meta
// puts in between to count clicks.
func webLink(link string) string {
	u, err := url.Parse(link)
	if err != nil {
		return ""
	}
	if target := u.Query().Get("u"); u.Path == "/l.php" && target != "" {
		if u, err = url.Parse(target); err != nil {
			return ""
		}
		link = target
	}
	if (u.Scheme != "https" && u.Scheme != "http") || u.Host == "" {
		return ""
	}
	return link
}

// logAttachments logs which fields the plain attachments of tbl have, never
// what is in them: it answers what docs/findings/media.md leaves open.
func (r *runner) logAttachments(tbl *table.LSTable) {
	if !r.log.Debug().Enabled() {
		return
	}
	for _, p := range plainMediaIn(tbl) {
		e := r.log.Debug().Int64("type", int64(p.kind)).Str("mime", p.mime).
			Bool("playable", p.playable != "").Bool("preview", p.preview != "").Bool("large_preview", p.largePreview).
			Bool("original_hash", p.hasOriginalSum).Int64("size", p.size).
			Int64("preview_width", p.previewWidth).Int64("preview_height", p.previewHeight)
		if at := cmp.Or(p.playableExpires, p.previewExpires); at > 0 {
			e = e.Str("address_expires_in", time.Until(time.UnixMilli(at)).Round(time.Minute).String())
		}
		e.Msg("Plain attachment")
	}
}

// e2eeContent reads the text of an encrypted message, what it shows as in the
// chat list, and its attachments. The caption of a photo or video is the
// text. Reactions, edits and poll votes leave the preview alone.
func e2eeContent(evt *events.FBMessage) (string, PreviewKind, []Attachment) {
	switch app := evt.Message.(type) {
	case *waConsumerApplication.ConsumerApplication:
		return consumerContent(app.GetPayload().GetContent())
	case *waArmadilloApplication.Armadillo:
		return armadilloContent(app.GetPayload().GetContent())
	default:
		return "", PreviewOther, nil
	}
}

func consumerContent(content *waConsumerApplication.ConsumerApplication_Content) (string, PreviewKind, []Attachment) {
	switch c := content.GetContent().(type) {
	case *waConsumerApplication.ConsumerApplication_Content_MessageText:
		return c.MessageText.GetText(), PreviewText, nil
	case *waConsumerApplication.ConsumerApplication_Content_ExtendedTextMessage:
		m := c.ExtendedTextMessage
		var list []Attachment
		if link := webLink(cmp.Or(m.GetCanonicalURL(), m.GetMatchedText())); link != "" {
			list = []Attachment{{Kind: AttachmentLink, Link: link, Title: m.GetTitle(), Subtitle: m.GetDescription()}}
		}
		return m.GetText().GetText(), PreviewText, list
	case *waConsumerApplication.ConsumerApplication_Content_ImageMessage:
		return withAttachment(c.ImageMessage.GetCaption().GetText(), imageAttachment(c.ImageMessage.Decode()))
	case *waConsumerApplication.ConsumerApplication_Content_VideoMessage:
		return withAttachment(c.VideoMessage.GetCaption().GetText(), videoAttachment(c.VideoMessage.Decode()))
	case *waConsumerApplication.ConsumerApplication_Content_ViewOnceMessage:
		if v := c.ViewOnceMessage.GetVideoMessage(); v != nil {
			return withAttachment(v.GetCaption().GetText(), viewOnce(videoAttachment(v.Decode())))
		}
		i := c.ViewOnceMessage.GetImageMessage()
		return withAttachment(i.GetCaption().GetText(), viewOnce(imageAttachment(i.Decode())))
	case *waConsumerApplication.ConsumerApplication_Content_AudioMessage:
		t, _ := c.AudioMessage.Decode()
		a := encryptedAttachment(AttachmentVoice, t.GetIntegral().GetTransport())
		a.Duration = int64(t.GetAncillary().GetSeconds()) * 1000
		return withAttachment("", a)
	case *waConsumerApplication.ConsumerApplication_Content_DocumentMessage:
		t, _ := c.DocumentMessage.Decode()
		a := encryptedAttachment(AttachmentFile, t.GetIntegral().GetTransport())
		a.Name = c.DocumentMessage.GetFileName()
		return withAttachment("", a)
	case *waConsumerApplication.ConsumerApplication_Content_StickerMessage:
		t, _ := c.StickerMessage.Decode()
		a := encryptedAttachment(AttachmentSticker, t.GetIntegral().GetTransport())
		a.Width, a.Height = int64(t.GetAncillary().GetWidth()), int64(t.GetAncillary().GetHeight())
		a.Title = t.GetAncillary().GetAccessibilityLabel()
		return withAttachment("", a)
	case *waConsumerApplication.ConsumerApplication_Content_ReactionMessage,
		*waConsumerApplication.ConsumerApplication_Content_EditMessage,
		*waConsumerApplication.ConsumerApplication_Content_PollUpdateMessage:
		return "", "", nil
	case nil:
		// No content: an application message such as a revoke.
		return "", "", nil
	default:
		return "", PreviewOther, nil
	}
}

// armadilloContent reads the messages only Messenger has: several photos in
// one message, media that is opened once, and shared links.
func armadilloContent(content *waArmadilloApplication.Armadillo_Content) (string, PreviewKind, []Attachment) {
	raven := func(m *waArmadilloApplication.Armadillo_Content_RavenMessage) (string, PreviewKind, []Attachment) {
		var a Attachment
		if m.GetVideoMessage() != nil {
			a = videoAttachment(m.DecodeVideoMessage())
		} else {
			a = imageAttachment(m.DecodeImageMessage())
		}
		if m.GetEphemeralType() != waArmadilloApplication.Armadillo_Content_RavenMessage_KEEP_IN_CHAT {
			a = viewOnce(a)
		}
		return withAttachment("", a)
	}
	switch c := content.GetContent().(type) {
	case *waArmadilloApplication.Armadillo_Content_ImageGalleryMessage_:
		images, err := c.ImageGalleryMessage.Decode()
		if err != nil {
			// The number of photos is known even when they cannot be read.
			images = make([]*waMediaTransport.ImageTransport, len(c.ImageGalleryMessage.GetImages()))
		}
		list := make([]Attachment, len(images))
		for i, image := range images {
			list[i] = imageAttachment(image, err)
		}
		return "", PreviewAttachment, list
	case *waArmadilloApplication.Armadillo_Content_RavenMessage_:
		return raven(c.RavenMessage)
	case *waArmadilloApplication.Armadillo_Content_RavenMessageMsgr:
		return raven(c.RavenMessageMsgr)
	case *waArmadilloApplication.Armadillo_Content_ExtendedContentMessage:
		return withAttachment(c.ExtendedContentMessage.GetMessageText(), extendedAttachment(c.ExtendedContentMessage))
	default:
		return "", PreviewOther, nil
	}
}

func withAttachment(text string, a Attachment) (string, PreviewKind, []Attachment) {
	kind := PreviewAttachment
	if text != "" {
		kind = PreviewText
	}
	return text, kind, []Attachment{a}
}

func viewOnce(a Attachment) Attachment {
	a.ViewOnce, a.Full, a.Thumbnail = true, nil, nil
	return a
}

func extendedAttachment(m *waArmadilloXMA.ExtendedContentMessage) Attachment {
	a := Attachment{Kind: AttachmentOther, Title: m.GetTitleText(), Subtitle: m.GetSubtitleText()}
	for _, cta := range m.GetCtas() {
		if a.Link = cmp.Or(webLink(cta.GetNativeURL()), webLink(cta.GetActionURL())); a.Link != "" {
			a.Kind = AttachmentLink
			break
		}
	}
	return a
}

// The names the media hosts give to the types of a file.
const (
	mediaTypeImage = "image"
	mediaTypeVideo = "video"
)

// imageAttachment and videoAttachment take the results of a Decode. One that
// failed gives an attachment with no more than its kind.
func imageAttachment(t *waMediaTransport.ImageTransport, _ error) Attachment {
	media := t.GetIntegral().GetTransport()
	a := encryptedAttachment(AttachmentPhoto, media)
	a.Width, a.Height = int64(t.GetAncillary().GetWidth()), int64(t.GetAncillary().GetHeight())
	a.setEncryptedSources(media, mediaTypeImage)
	return a
}

func videoAttachment(t *waMediaTransport.VideoTransport, _ error) Attachment {
	media := t.GetIntegral().GetTransport()
	a := encryptedAttachment(AttachmentVideo, media)
	a.Width, a.Height = int64(t.GetAncillary().GetWidth()), int64(t.GetAncillary().GetHeight())
	a.Duration = int64(t.GetAncillary().GetSeconds()) * 1000
	switch {
	case t.GetAncillary().GetGifPlayback(), a.MIMEType == "image/gif":
		a.Kind = AttachmentGIF
	case strings.HasPrefix(a.MIMEType, "image/"):
		// Meta sometimes sends a photo as a video message
		// (mautrix-meta, pkg/msgconv, addVideoMetadata).
		a.Kind = AttachmentPhoto
		a.setEncryptedSources(media, mediaTypeVideo)
	}
	return a
}

func encryptedAttachment(kind AttachmentKind, t *waMediaTransport.WAMediaTransport) Attachment {
	return Attachment{
		ID: t.GetAncillary().GetObjectID(), Kind: kind,
		MIMEType: t.GetAncillary().GetMimetype(), Size: int64(t.GetAncillary().GetFileLength()),
	}
}

// maxInlineThumbnail bounds a thumbnail that travels inside every copy of its
// message; Meta's are a few KB.
const maxInlineThumbnail = 64 << 10

func (a *Attachment) setEncryptedSources(t *waMediaTransport.WAMediaTransport, mediaType string) {
	a.Full = encryptedSource(t.GetIntegral(), t.GetAncillary().GetObjectID(), mediaType)
	if a.Full == nil {
		return
	}
	a.Full.MIMEType = a.MIMEType
	thumb := t.GetAncillary().GetThumbnail()
	if data := thumb.GetJPEGThumbnail(); len(data) > 0 && len(data) <= maxInlineThumbnail {
		a.Thumbnail = &MediaSource{Data: data, MIMEType: "image/jpeg"}
	} else if d := thumb.GetDownloadableThumbnail(); d != nil {
		// mautrix-meta uploads these as images, whatever they belong to
		// (pkg/msgconv, reuploadMediaToWhatsApp).
		a.Thumbnail = encryptedSource(d, d.GetObjectID(), mediaTypeImage)
	}
	if a.Thumbnail != nil {
		a.Thumbnail.Width, a.Thumbnail.Height = int64(thumb.GetThumbnailWidth()), int64(thumb.GetThumbnailHeight())
	}
}

// encryptedSource is nil when something a download needs is missing.
func encryptedSource(t interface {
	GetDirectPath() string
	GetMediaKey() []byte
	GetFileSHA256() []byte
	GetFileEncSHA256() []byte
}, objectID, mediaType string) *MediaSource {
	if t.GetDirectPath() == "" || len(t.GetMediaKey()) == 0 || len(t.GetFileSHA256()) != 32 || len(t.GetFileEncSHA256()) != 32 {
		return nil
	}
	return &MediaSource{
		Path: t.GetDirectPath(), MediaType: mediaType, ObjectID: objectID,
		Key: t.GetMediaKey(), SHA256: t.GetFileSHA256(), EncSHA256: t.GetFileEncSHA256(),
	}
}

// Errors Download returns; the app words them. Their texts never hold an
// address or a key.
var (
	// ErrMediaGone: the address expired and Meta gave no new one, or the file
	// is no longer there.
	ErrMediaGone = errors.New("the file is no longer available")
	// ErrMediaOffline: Meta could not be reached, or too slowly.
	ErrMediaOffline  = errors.New("no connection to the media servers")
	ErrMediaTooLarge = errors.New("the file is over the size limit")
	// ErrMediaDamaged: what arrived is not the file the message describes.
	ErrMediaDamaged = errors.New("the file is damaged")
	// ErrNoMedia: the attachment has nothing to download, such as a photo
	// without a thumbnail, or a kind core cannot download yet.
	ErrNoMedia = errors.New("nothing to download")
	// ErrMediaAddress: the address is not one of Meta's over HTTPS.
	ErrMediaAddress = errors.New("the address of the file is refused")
	ErrMediaStopped = errors.New("the session stopped")

	// errMediaForbidden is what Meta answers for an address that expired. It
	// is the one case in which asking for a new address helps.
	errMediaForbidden = fmt.Errorf("%w: HTTP 403", ErrMediaGone)
)

const (
	// maxPhotoSize bounds a downloaded photo.
	maxPhotoSize = 25 << 20
	// mediaTimeout bounds one download, asking for a new address included.
	mediaTimeout = 2 * time.Minute
	// refetchTimeout bounds the wait for a message Meta was asked for again
	// (mautrix-meta's BackfillForwardTimeout).
	refetchTimeout = 15 * time.Second
	// maxEncryptedOverhead is what encryption adds to a file: up to one block
	// of padding, and the MAC.
	maxEncryptedOverhead = 16 + mediaMACLength
	mediaMACLength       = 10
)

// plainMediaDomain is where the files of plain chats are. mautrix-meta names no
// other for them (pkg/messagix/httpclient, checkHTTPRedirect; mediadl).
const plainMediaDomain = "fbcdn.net"

// Memory is realloc: it returns size bytes that begin with what old holds, and
// frees the rest of old, whose size is its capacity. Size 0 only frees. It
// returns nil, and leaves old as it is, when there is no memory.
// Download keeps a file in nothing else, so that with memory from outside Go
// the garbage collector never holds a photo.
type Memory func(old []byte, size int) []byte

// Download fetches the full file of a, or its thumbnail, into memory from mem,
// which the caller frees. It needs nothing but a: core remembers no messages.
// It blocks until the file is there; several calls may run at once, and all of
// them end when the session stops.
func (s *Session) Download(ctx context.Context, a Attachment, thumbnail bool, mem Memory) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, mediaTimeout)
	defer cancel()
	defer context.AfterFunc(s.ctx, cancel)()
	data, err := s.r.download(ctx, a, thumbnail, mem)
	if err != nil {
		if s.ctx.Err() != nil {
			err = ErrMediaStopped
		}
		s.r.log.Info().Err(err).Str("kind", string(a.Kind)).Bool("thumbnail", thumbnail).Msg("Downloading an attachment failed")
		return nil, err
	}
	// Give back what encryption and an unknown size took on top.
	if len(data) < cap(data) {
		if trimmed := mem(data, len(data)); trimmed != nil {
			data = trimmed
		}
	}
	return data, nil
}

// media is the runner's state for downloads. The zero value works.
type media struct {
	once      sync.Once
	transport http.RoundTripper
	// backend is what a download asks messagix and whatsmeow for; tests set it.
	backend mediaBackend

	refetching sync.Mutex // held while Meta is asked for one message again
	mu         sync.Mutex // guards wanted
	wanted     map[*wantedMessage]bool
}

type mediaBackend interface {
	// hosts lists the hosts of encrypted files, best first.
	hosts(ctx context.Context) ([]string, error)
	// refetch asks Meta to sync the message again. It arrives as a table, or
	// is in the one returned.
	refetch(ctx context.Context, thread int64, o MediaOrigin) (*table.LSTable, error)
}

// wantedMessage is a message a download waits for, to read its new address.
type wantedMessage struct {
	origin MediaOrigin
	thread int64
	got    chan []Attachment // holds one
}

func (a *Attachment) source(thumbnail bool) *MediaSource {
	if thumbnail {
		return a.Thumbnail
	}
	return a.Full
}

func (r *runner) download(ctx context.Context, a Attachment, thumbnail bool, mem Memory) ([]byte, error) {
	src := a.source(thumbnail)
	if src == nil || a.Kind != AttachmentPhoto {
		return nil, ErrNoMedia
	}
	data, err := r.fetchMedia(ctx, src, mem)
	if !errors.Is(err, errMediaForbidden) || a.Origin == nil {
		return data, err
	}
	fresh, err := r.renewSource(ctx, a, thumbnail)
	if err != nil {
		return nil, err
	}
	return r.fetchMedia(ctx, fresh, mem)
}

func (r *runner) fetchMedia(ctx context.Context, src *MediaSource, mem Memory) ([]byte, error) {
	switch {
	case len(src.Data) > 0:
		data := mem(nil, len(src.Data))
		if data == nil {
			return nil, errNoMemory
		}
		copy(data, src.Data)
		return data, nil
	case src.Path != "":
		return r.fetchEncrypted(ctx, src, mem)
	case src.URL != "":
		return r.fetchPlain(ctx, src, mem)
	default:
		return nil, ErrNoMedia
	}
}

func (r *runner) fetchPlain(ctx context.Context, src *MediaSource, mem Memory) ([]byte, error) {
	// The headers of mautrix-meta's mediadl for an image.
	header := http.Header{
		"Accept":             {"image/avif,image/webp,*/*"},
		"Sec-Fetch-Dest":     {"image"},
		"Sec-Fetch-Mode":     {"no-cors"},
		"Sec-Fetch-Site":     {"cross-site"},
		"User-Agent":         {useragent.UserAgent},
		"Sec-Ch-Ua":          {useragent.SecCHUserAgent},
		"Sec-Ch-Ua-Platform": {useragent.SecCHPlatform},
	}
	return r.get(ctx, src.URL, header, isPlainMediaHost, maxPhotoSize, mem)
}

func isPlainMediaHost(host string) bool {
	return strings.HasSuffix(strings.ToLower(host), "."+plainMediaDomain)
}

// mediaKeyInfo is what the keys of a file are derived for, by MediaType.
var mediaKeyInfo = map[string]whatsmeow.MediaType{
	mediaTypeImage: whatsmeow.MediaImage,
	mediaTypeVideo: whatsmeow.MediaVideo,
}

// fetchEncrypted does what whatsmeow's DownloadFB does. That one keeps several
// copies of the file on the Go heap, has no size limit, and logs the signed
// address when the network fails, so only its parts are used here.
func (r *runner) fetchEncrypted(ctx context.Context, src *MediaSource, mem Memory) ([]byte, error) {
	info, known := mediaKeyInfo[src.MediaType]
	if !known || len(src.Key) == 0 || len(src.SHA256) != sha256.Size || len(src.EncSHA256) != sha256.Size {
		return nil, ErrNoMedia
	}
	if !strings.HasPrefix(src.Path, "/") {
		return nil, ErrMediaAddress
	}
	hosts, err := r.mediaBackend().hosts(ctx)
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrMediaOffline, err)
	}
	header := http.Header{
		"Origin":     {"https://www.facebook.com"},
		"Referer":    {"https://www.facebook.com/"},
		"User-Agent": {useragent.UserAgent},
	}
	allowed := func(host string) bool { return slices.Contains(hosts, host) }
	query := "&hash=" + base64.URLEncoding.EncodeToString(src.EncSHA256) + "&mms-type=" + src.MediaType + "&__wa-mms="
	err = fmt.Errorf("%w: Meta named no media host", ErrMediaOffline)
	for _, host := range hosts {
		var data []byte
		data, err = r.get(ctx, "https://"+host+src.Path+query, header, allowed, maxPhotoSize+maxEncryptedOverhead, mem)
		if err == nil {
			plain, err := decryptMedia(src, info, data)
			if err != nil {
				mem(data, 0)
				return nil, err
			}
			return plain, nil
		}
		if ctx.Err() != nil || errors.Is(err, ErrMediaGone) || errors.Is(err, ErrMediaTooLarge) {
			break
		}
	}
	return nil, err
}

// decryptMedia checks and decrypts data in place, and returns the part of it
// that holds the file: whatsmeow's downloadAndDecrypt.
func decryptMedia(src *MediaSource, info whatsmeow.MediaType, data []byte) ([]byte, error) {
	if len(data) <= mediaMACLength {
		return nil, fmt.Errorf("%w: too short", ErrMediaDamaged)
	}
	if sum := sha256.Sum256(data); !hmac.Equal(sum[:], src.EncSHA256) {
		return nil, fmt.Errorf("%w: wrong hash of the encrypted file", ErrMediaDamaged)
	}
	keys := hkdfutil.SHA256(src.Key, nil, []byte(info), 112)
	defer clear(keys)
	iv, cipherKey, macKey := keys[:16], keys[16:48], keys[48:80]
	file, mac := data[:len(data)-mediaMACLength], data[len(data)-mediaMACLength:]
	h := hmac.New(sha256.New, macKey)
	h.Write(iv)
	h.Write(file)
	if !hmac.Equal(h.Sum(nil)[:mediaMACLength], mac) {
		return nil, fmt.Errorf("%w: wrong MAC", ErrMediaDamaged)
	}
	plain, err := cbcutil.Decrypt(cipherKey, iv, file)
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrMediaDamaged, err)
	}
	// Decrypt works in place. Were that to change, this puts the file back
	// into the memory the caller frees.
	plain = data[:copy(data, plain)]
	if sum := sha256.Sum256(plain); len(plain) == 0 || !hmac.Equal(sum[:], src.SHA256) {
		return nil, fmt.Errorf("%w: wrong hash of the file", ErrMediaDamaged)
	}
	return plain, nil
}

var (
	errNoMemory         = errors.New("out of memory")
	errTooManyRedirects = errors.New("too many redirects")
)

// mediaTransport is what a session downloads with. HTTP/1.1 only: over HTTP/2,
// Go buffers up to 4 MB of each file on its heap.
func (r *runner) mediaTransport() http.RoundTripper {
	r.media.once.Do(func() {
		if r.media.transport != nil {
			return
		}
		protocols := new(http.Protocols)
		protocols.SetHTTP1(true)
		r.media.transport = &http.Transport{
			Proxy:                 http.ProxyFromEnvironment,
			DialContext:           (&net.Dialer{Timeout: 15 * time.Second}).DialContext,
			TLSHandshakeTimeout:   15 * time.Second,
			ResponseHeaderTimeout: 30 * time.Second,
			IdleConnTimeout:       30 * time.Second,
			MaxIdleConnsPerHost:   4,
			DisableCompression:    true,
			Protocols:             protocols,
		}
	})
	return r.media.transport
}

// get fetches address into memory from mem, following redirects only to hosts
// that are allowed.
func (r *runner) get(ctx context.Context, address string, header http.Header, allowed func(host string) bool, limit int64, mem Memory) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return nil, ErrMediaAddress // err quotes the address
	}
	check := func(u *url.URL) error {
		if u.Scheme != "https" || !allowed(u.Hostname()) {
			return fmt.Errorf("%w: %s on %q", ErrMediaAddress, u.Scheme, u.Hostname())
		}
		return nil
	}
	if err := check(req.URL); err != nil {
		return nil, err
	}
	req.Header = header
	client := http.Client{
		Transport: r.mediaTransport(),
		CheckRedirect: func(next *http.Request, via []*http.Request) error {
			if len(via) > 5 {
				return errTooManyRedirects
			}
			return check(next.URL)
		},
	}
	resp, err := client.Do(req)
	if err != nil {
		err = withoutAddress(err)
		if errors.Is(err, ErrMediaAddress) || errors.Is(err, errTooManyRedirects) {
			return nil, err
		}
		return nil, fmt.Errorf("%w: %v", ErrMediaOffline, err)
	}
	defer func() { _ = resp.Body.Close() }()
	switch resp.StatusCode {
	case http.StatusOK:
		return readMedia(resp, limit, mem)
	case http.StatusForbidden:
		return nil, errMediaForbidden
	case http.StatusNotFound, http.StatusGone:
		return nil, fmt.Errorf("%w: HTTP %d", ErrMediaGone, resp.StatusCode)
	default:
		return nil, fmt.Errorf("the media server answered HTTP %d", resp.StatusCode)
	}
}

// withoutAddress unwraps the error of an HTTP client, whose text is the
// address and the cause, to the cause.
func withoutAddress(err error) error {
	var wrapped *url.Error
	for errors.As(err, &wrapped) {
		err = wrapped.Err
	}
	return err
}

// readMedia reads the body into one block when the server says how long it is,
// else into one that doubles.
func readMedia(resp *http.Response, limit int64, mem Memory) (_ []byte, err error) {
	size := resp.ContentLength
	switch {
	case size > limit:
		return nil, fmt.Errorf("%w: %d bytes", ErrMediaTooLarge, size)
	case size == 0:
		return nil, fmt.Errorf("%w: empty", ErrMediaDamaged)
	case size < 0:
		size = 256 << 10
	}
	data := mem(nil, int(size))
	if data == nil {
		return nil, errNoMemory
	}
	defer func() {
		if err != nil {
			mem(data, 0)
		}
	}()
	n := 0
	for {
		read, err := io.ReadFull(resp.Body, data[n:])
		n += read
		switch {
		case err == nil && int64(n) == resp.ContentLength:
			return data, nil
		case err == nil && int64(n) > limit:
			return nil, fmt.Errorf("%w: more than %d bytes", ErrMediaTooLarge, limit)
		case err == nil:
			// One byte over the limit tells a file that is too large.
			more := mem(data, int(min(int64(2*n), limit+1)))
			if more == nil {
				return nil, errNoMemory
			}
			data = more
		case resp.ContentLength < 0 && (errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF)):
			if n == 0 {
				return nil, fmt.Errorf("%w: empty", ErrMediaDamaged)
			}
			return data[:n], nil
		default:
			return nil, fmt.Errorf("%w: %v", ErrMediaOffline, withoutAddress(err))
		}
	}
}

// renewSource gets a new address for a source Meta answered 403 for, the way
// mautrix-meta does (pkg/connector/directmedia.go): a file of a plain chat by
// syncing its message again, one of an encrypted chat from the encrypted
// backup, when this Mac has a history device. The new address is used once;
// the attachment the app holds keeps the old one.
func (r *runner) renewSource(ctx context.Context, a Attachment, thumbnail bool) (*MediaSource, error) {
	src := a.source(thumbnail)
	if src.Path != "" {
		return r.renewPath(ctx, *a.Origin, *src)
	}
	thread, err := strconv.ParseInt(a.Origin.ThreadID, 10, 64)
	if err != nil || a.ID == "" {
		return nil, errMediaForbidden
	}
	w := &wantedMessage{origin: *a.Origin, thread: thread, got: make(chan []Attachment, 1)}
	r.media.want(w)
	defer r.media.drop(w)
	list, err := r.refetch(ctx, w)
	if err != nil {
		return nil, err
	}
	for i := range list {
		if fresh := list[i].source(thumbnail); list[i].ID == a.ID && fresh != nil && fresh.URL != src.URL {
			return fresh, nil
		}
	}
	return nil, fmt.Errorf("%w: Meta sent no new address", errMediaForbidden)
}

// refetch asks for one message at a time. Meta answers with a page of the
// chat, so the photos next to each other often need only one request.
func (r *runner) refetch(ctx context.Context, w *wantedMessage) ([]Attachment, error) {
	r.media.refetching.Lock()
	defer r.media.refetching.Unlock()
	select {
	case list := <-w.got:
		return list, nil
	default:
	}
	ctx, cancel := context.WithTimeout(ctx, refetchTimeout)
	defer cancel()
	tbl, err := r.mediaBackend().refetch(ctx, w.thread, w.origin)
	if err != nil {
		return nil, fmt.Errorf("%w: asking for a new address: %v", ErrMediaOffline, withoutAddress(err))
	}
	if tbl != nil {
		r.refetched(tbl, messagesFrom(tbl, nil))
	}
	select {
	case list := <-w.got:
		return list, nil
	case <-ctx.Done():
		return nil, fmt.Errorf("%w: Meta did not send the message again", errMediaForbidden)
	}
}

func (m *media) want(w *wantedMessage) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.wanted == nil {
		m.wanted = make(map[*wantedMessage]bool)
	}
	m.wanted[w] = true
}

func (m *media) drop(w *wantedMessage) {
	m.mu.Lock()
	defer m.mu.Unlock()
	delete(m.wanted, w)
}

// refetched hands msgs, the messages of tbl, to the downloads that wait for one
// of them, and returns those that are news to the app. A page Meta sent only
// because a download asked for it is not: the app would take its old messages
// for new ones.
func (r *runner) refetched(tbl *table.LSTable, msgs []*Message) []*Message {
	r.media.mu.Lock()
	defer r.media.mu.Unlock()
	if len(r.media.wanted) == 0 {
		return msgs
	}
	until := make(map[string]int64) // thread ID -> time of the newest wanted message
	for w := range r.media.wanted {
		for _, m := range msgs {
			if m.ID != w.origin.MessageID || m.ThreadID != w.origin.ThreadID {
				continue
			}
			select {
			case w.got <- m.Attachments:
			default:
			}
			until[m.ThreadID] = max(until[m.ThreadID], m.Timestamp)
		}
	}
	if len(until) == 0 {
		return msgs
	}
	page := make(map[string]bool, len(tbl.LSUpsertMessage))
	for _, m := range tbl.LSUpsertMessage {
		page[m.MessageId] = true
	}
	return slices.DeleteFunc(msgs, func(m *Message) bool {
		return page[m.ID] && m.Timestamp <= until[m.ThreadID]
	})
}

func (r *runner) renewPath(ctx context.Context, o MediaOrigin, src MediaSource) (*MediaSource, error) {
	r.mu.Lock()
	archive, device := r.archive, r.history.device
	r.mu.Unlock()
	if archive == nil || device == nil || device.ID == "" || src.ObjectID == "" {
		return nil, errMediaForbidden
	}
	path, err := archive.resign(ctx, device, o, src.ObjectID, src.MediaType)
	if err != nil {
		var network net.Error
		if errors.As(err, &network) || ctx.Err() != nil {
			return nil, fmt.Errorf("%w: asking for a new address: %v", ErrMediaOffline, withoutAddress(err))
		}
		return nil, fmt.Errorf("%w: %v", errMediaForbidden, err)
	}
	src.Path = path
	return &src, nil
}

func (a messagixArchive) resign(ctx context.Context, d *securehistory.Device, o MediaOrigin, objectID, mediaType string) (string, error) {
	return a.c.ResignAttachmentPath(ctx, d, o.ThreadID, o.MessageID, objectID, mediaType, time.UnixMilli(o.Timestamp))
}

// useArchivePaths replaces the paths in list with the ones the backup signed
// when it was asked for the message: those in the message are as old as it is.
func useArchivePaths(list []Attachment, signed []securehistory.ArchiveAttachment) {
	for _, s := range signed {
		if s.ObjectID == "" || !strings.HasPrefix(s.URL, "/") {
			continue
		}
		for _, a := range list {
			for _, src := range []*MediaSource{a.Full, a.Thumbnail} {
				if src != nil && src.ObjectID == s.ObjectID {
					src.Path = s.URL
				}
			}
		}
	}
}

func (r *runner) mediaBackend() mediaBackend {
	if r.media.backend != nil {
		return r.media.backend
	}
	return liveMedia{r}
}

// liveMedia is the mediaBackend of a real session.
type liveMedia struct{ r *runner }

func (l liveMedia) hosts(ctx context.Context) ([]string, error) {
	l.r.mu.Lock()
	e2ee := l.r.e2ee
	l.r.mu.Unlock()
	if e2ee == nil {
		return nil, errors.New("encrypted chats are not connected")
	}
	// whatsmeow has no public call for this. It caches the answer.
	conn, err := e2ee.DangerousInternals().RefreshMediaConn(ctx, false)
	if err != nil {
		return nil, err
	}
	hosts := make([]string, len(conn.Hosts))
	for i, h := range conn.Hosts {
		hosts[i] = h.Hostname
	}
	return hosts, nil
}

func (l liveMedia) refetch(ctx context.Context, thread int64, o MediaOrigin) (*table.LSTable, error) {
	l.r.mu.Lock()
	cli := l.r.cli
	l.r.mu.Unlock()
	if cli == nil {
		return nil, ErrNotConnected
	}
	return cli.ExecuteTasks(ctx, &socket.FetchMessagesTask{
		ThreadKey:            thread,
		ReferenceTimestampMs: o.Timestamp + 1,
		ReferenceMessageId:   o.MessageID,
		SyncGroup:            syncGroupPlain,
		Cursor:               cli.GetCursor(syncGroupPlain),
	})
}
