# messagix

What `pkg/messagix` in mautrix-meta offers and how fast it changes, as checked before writing any code.

## Protocol code is separate from the Matrix bridge

`pkg/messagix` holds login, the realtime socket, thread sync, end-to-end encryption and stickers, and does
not import the Matrix side. Sibling packages `bloks` (Meta's server-driven login screens) and `msgconv`
(message conversion) are partly Matrix-specific.

- Evidence: package listing of `mautrix/meta` on GitHub, `pkg/` and `pkg/messagix/`, 2026-12-18.
- Confidence: likely (2026-12-18). Imports not yet read file by file.

## The license is AGPL-3.0

mautrix-meta is under the GNU Affero General Public License v3.0, written in Go, and depends on
`go.mau.fi/whatsmeow` and `go.mau.fi/libsignal` for encryption.

- Evidence: `gh repo view mautrix/meta` and its `go.mod`, 2026-12-18.
- Confidence: confirmed (2026-12-18)

## Upstream changes about 13 times a week

333 commits touched `pkg/messagix` from 2026-06-18 to 2026-12-18, by six people and a bot. About half of
the commit subjects concern login, Bloks or checkpoints; about 50 copy request details of the official apps
("like the app", "match messenger.com's flow"). A copied snapshot would fall behind within weeks, so the
app depends on the module and updates it often.

- Evidence: `gh api repos/mautrix/meta/commits?path=pkg/messagix&since=2026-06-18`, subjects counted by
  keyword, 2026-12-18.
- Confidence: confirmed (2026-12-18) for the counts; the topic split is a keyword estimate.

## A module that imports mautrix-meta must copy its replace directives

mautrix-meta's `go.mod` replaces `github.com/imroc/req/v3` with `github.com/beeper/req/v3`. Go applies
`replace` only in the main module, so without a copy the build picks the original `req` and fails to
compile against the newer `quic-go` (`undefined: quic.ConnectionTracingID`). Every upstream update has to
compare the directives again.

- Evidence: `go build ./cmd/spike` in `core/` at mautrix-meta `3fd0a309bb89`, before and after copying the
  directive, 2026-12-18.
- Confidence: confirmed (2026-12-18)
