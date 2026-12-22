# Media

What Meta sends for photos and other attachments, and how to download them. The upstream sources are mautrix-meta
v0.2612.0 and whatsmeow 64f1e9c15737. Nothing here was checked on a real account yet. The last finding
lists what such a check has to answer.

## Plain chats send signed addresses, and a photo often has only a preview address

The sync table has one record per attachment, linked to its message by ID. A message with several photos has
several records. Meta sometimes sends the same record twice, so core drops a repeated attachment ID.

| Record | Holds | Core's kind |
|---|---|---|
| `LSInsertBlobAttachment`, `LSInsertAttachment` | photo, video, GIF, voice message, file, told apart by `AttachmentType` | `photo`, `video`, `gif`, `voice`, `file` |
| `LSInsertStickerAttachment` | sticker, with a description | `sticker` |
| `LSInsertXmaAttachment` with `LSInsertAttachmentCta` | link preview, shared post, GIF from a search, and also polls, calls and live locations | `link`, `gif`, `other` |

A record has a playable address and a preview address, each with a time at which it expires. mautrix-meta downloads
the playable one, and the preview when there is no other. It takes the size in pixels from the preview only. Core
does the same: with both, the preview is the thumbnail. With one, there is no thumbnail.

- Evidence: `pkg/messagix/table/attachments.go`, and `ToMatrix`, `blobAttachmentToMatrix` and
  `xmaAttachmentToMatrix` in `pkg/msgconv/from-meta.go`.
- Confidence: likely, read from code that bridges real accounts.

## Encrypted chats send a path, a media key and two hashes

| Message | Core's kind |
|---|---|
| `ImageMessage` | `photo`, with its caption as the text |
| `VideoMessage` | `video`, or `gif` when it is marked for GIF playback. With an image type it is a `photo`: Meta sometimes sends one this way |
| `AudioMessage`, `DocumentMessage`, `StickerMessage` | `voice`, `file`, `sticker` |
| `ExtendedTextMessage` with an address, Armadillo `ExtendedContentMessage` | `link` |
| Armadillo `ImageGalleryMessage` | several `photo` in one message |
| `ViewOnceMessage`, Armadillo `RavenMessage` | `photo` or `video` with `view_once` |

Locations, contacts and polls of encrypted chats give no attachment, as before.

The path is valid on the hosts Meta names to the encryption client (`media_conn`). The file is encrypted with keys
derived from the media key, and the message has the hash of the encrypted and of the plain file. A thumbnail is
either a small JPEG inside the message or a second encrypted file with its own key. mautrix-meta uploads that file
as an image also when it belongs to a video, so core reads it as one. The photos mautrix-meta itself sends have no
thumbnail, only its size.

- Evidence: `WAMediaTransport.proto`, `download.go` and `mediaconn.go` in whatsmeow. `from-whatsapp.go` and
  `reuploadMediaToWhatsApp` in `pkg/msgconv`.
- Confidence: likely, read from code that bridges real accounts.

## Restored history has the same messages with fresh paths

The encrypted backup returns each message as it was sent, and next to it a list of attachment IDs with newly signed
paths (`attachment_data`). The path inside the message is as old as the message, so core replaces it. An edit of a
photo or video message changes its caption.

- Evidence: `ArchiveMessage` in `pkg/messagix/securehistory/history.go`, and `pkg/connector/backfill_e2ee.go`.
- Confidence: likely, read from code that bridges real accounts.

## An expired address can be renewed

mautrix-meta takes HTTP 403 for an expired address and asks for a new one in two ways. Core does both, once per
download:

- **Plain chats:** `FetchMessagesTask` makes Meta sync the message again, inside a page of the chat. Core reads the
  new address and does not pass the old messages of that page on, since the app would take them for new ones.
  Requests go out one at a time, and one page serves every photo on it that waits. A page that comes later than 15
  seconds is passed on like any other sync.
- **Encrypted chats:** `ResignAttachmentPath` signs the path again. It needs a history device, and the message has
  to be in the encrypted backup. Without a history device, an expired photo is gone.

The new address is used for that one download. The attachment in the app's store keeps the old address, so the app
should save the photo.

- Evidence: `refreshBlobMedia` and `refreshArchiveMediaPath` in `pkg/connector/directmedia.go`. Core's side:
  `TestAnExpiredPlainAddressIsRenewedOnce` and the tests after it in `core/session/media_test.go`.
- Confidence: likely for Meta's side, confirmed (2026-12-22) for core's side against a local server.

## Plain files come only from fbcdn.net

The only domain mautrix-meta names for the files of plain chats is `fbcdn.net`. Core accepts its subdomains over
HTTPS, also after a redirect, and refuses everything else. The error names the host, so a photo from another domain
of Meta shows up as a refused address with that name. For encrypted files Meta names the hosts over the encrypted
connection, and core accepts exactly those.

- Evidence: `checkHTTPRedirect` in `pkg/messagix/httpclient/http.go`, `pkg/msgconv/mediadl/download.go`.
- Confidence: likely. That no photo comes from another domain is a hypothesis.

## The upstream downloaders do not fit, so core has its own

Core uses whatsmeow's list of hosts, key derivation and decryption, but sends the requests itself.

- `mediadl.DownloadMedia` of mautrix-meta does not check where a redirect leads, uses one client for the whole
  process and does not read encrypted files. Size does not speak against it: it adds 0.8 MB to the static library,
  since `messagix` already brings most of what it imports.
- `DownloadFB` of whatsmeow reads the whole file into the Go heap, growing the buffer as it goes, and has no size
  limit. When the network fails, it logs an error that holds the signed address.

The list of hosts comes from `DangerousInternals().RefreshMediaConn`, since whatsmeow has no public call for it. An
update can break that at compile time.

- Evidence: `pkg/msgconv/mediadl/download.go`, whatsmeow's `download.go`. The size: `go build
  -buildmode=c-archive` with and without the import, 61,454,008 against 60,630,256 bytes, 2026-12-22.
- Confidence: confirmed (2026-12-22)

## 200 downloads leave 3.5 MB behind when they bypass malloc

After 50 downloads of 5 MB one after another, the process held 11.1 MB, against 10.8 MB before (after two
downloads to warm up). While it held one photo it was at 16.1 MB. After 200 downloads, half of them four at a time
and half of them encrypted, it held 14.3 MB.

With memory from `malloc`, the same 200 downloads left 49.7 MB: 35 MB were freed blocks that `malloc` kept and did
not give back when asked (`malloc_zone_pressure_relief`). So core maps pages for each photo, and `Data` unmaps them.
The bytes are never on the Go heap. Core uses HTTP/1.1, because Go's HTTP/2 client can buffer up to 4 MB of each
file there.

All of this added 0.31 MB to the static library (60,630,256 to 60,944,832 bytes) and 0.17 MB to the linked and
stripped probe.

- Evidence: a copy of core with a test server in place of Meta, driven through `Session.download` in a release build
  of LightCore, `ri_phys_footprint`, 2026-12-22. The copy is not in the repo.
- Confidence: confirmed (2026-12-22) for the footprint and sizes. The effect of HTTP/2 was read in Go's source and
  not measured.

## What only a real account can confirm

Each of these is a hypothesis. `LIGHTCORE_DEBUG=1 swift run lightcore-probe 120 --download` in `swift/LightCore`
answers most of them. The log is `lightcore-probe.log` next to the spike's session.

- The preview address of a plain photo leads to the photo in full size. The probe prints the pixels it got, and the
  log has the size Meta gave (`Plain attachment`). The record also has a field for a larger preview
  (`large_preview`), which mautrix-meta and core ignore.
- How long an address works. The log says when Meta wants it to expire (`address_expires_in`).
- Meta answers 403, and not another status, once it has expired.
- Photos in encrypted chats bring a thumbnail, and which kind.
- Several photos sent at once arrive as one message in plain chats, and as a gallery or as separate messages in
  encrypted ones.

- Evidence: none yet. The probe was only built: running it needs the account owner's session.
- Confidence: unknown
