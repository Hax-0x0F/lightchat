# 0008: Build SQLCipher into the message store as a private copy

- Status: proposed
- Date: 2026-12-22

## Context

[ADR 0004](0004-keep-history-in-a-local-encrypted-database.md) keeps messages in an encrypted SQLite database
and leaves the library open. The app already contains one SQLite: LightCore's Go archive carries
`mattn/go-sqlite3` and exports 273 `sqlite3_*` functions. That copy cannot encrypt.

A test program linked the archive and Zetetic's ready-made SQLCipher framework. When the archive came first on the
linker's command line, the program's calls went to the Go copy. It returned 0, no error, for `PRAGMA key` and for
the write, and left the text unencrypted
([finding](../findings/storage.md#a-second-sqlite-can-silently-replace-the-encrypted-one)). We do not control the
order in which SwiftPM and Xcode link, so a library that offers the `sqlite3_*` names to the linker is not safe here.

Search in v0.5 needs FTS5 inside the encrypted file, and the licence has to fit AGPL-3.0
([ADR 0002](0002-license-the-app-under-agpl-3.0.md)).

## Decision

The message store uses SQLCipher 4.22.0, compiled from source into one object file in which every `sqlite3_*`
function is local. `swift/LightStore/Sources/CSQLCipher` gives Swift 15 functions named `lsq_*`, and other code in
the app can neither call nor replace this SQLite. `swift/LightStore/LinkCheck` checks that in `scripts/check.sh`.

- Source: `swift/LightStore/build-sqlcipher.sh` downloads the release archive, checks its SHA-256, generates
  SQLCipher's single source file with SQLCipher's own makefile and checks the SHA-256 of the result. The file is
  10 MB, so Git ignores it.
- Key: 32 random bytes, passed as a raw key, so no key is derived from a passphrase. It has a Keychain item
  of its own per account, service `<bundle ID>.message-store`, with the attributes of
  [ADR 0007](0007-keep-the-history-device-in-the-keychain.md).
- File: one database per account. A sign-out deletes the file and the key.
- Boundary: only `CSQLCipher` and `Database.swift` know the library. The rest of the app sees `MessageStore`
  and its own records.

## Options

| | SQLCipher from source | SQLCipher.swift, with or without GRDB | SQLite3 Multiple Ciphers |
|---|---|---|---|
| Version | 4.22.0 (2026-12-15) | 4.22.0, GRDB 7.12.1 | 2.8.0 (2026-12-10) |
| SQLite | 3.55.0 | 3.55.0 | 3.54.1 |
| Can hide its `sqlite3_*` names | yes | no: a signed dynamic framework | yes |
| Encryption code | Apple's CommonCrypto | Apple's CommonCrypto | its own |
| FTS5 | yes, tested | not checked | compiles, not tested |
| Licence | BSD-3-Clause | BSD-3-Clause, GRDB MIT | MIT |
| Maintained by | Zetetic, a company | Zetetic, GRDB's author | mostly one person |

All three licences are permissive and can be combined with AGPL-3.0 code.

Speed and memory do not decide it: in the same test the two libraries differed by less than 0.1 MB and about
0.1 ms ([finding](../findings/storage.md#sqlcipher-and-sqlite3-multiple-ciphers-cost-the-same)).

SQLite3 Multiple Ciphers is the runner-up. It publishes the single source file that SQLCipher lacks and has more
ciphers. SQLCipher won because its release already has the current SQLite and because it leaves the encryption itself
to Apple's library.

GRDB calls `sqlite3_*` by name from its own object files, so it would bring the link order problem back unless we
kept a changed copy of it. With SwiftPM it needs a fork for SQLCipher anyway: its `Package.swift` has lines to
uncomment. The store has four tables and about ten queries, too few to repay that.

## Consequences

- A new checkout runs `build-sqlcipher.sh` once before it builds the package, as it runs `scripts/build-core.sh`
  for LightCore. That takes about 10 seconds and a download of the release archive.
- We update SQLCipher by hand: new version, new sums. Nothing tells us about a new release.
- SQLCipher 5 is a release candidate, and its default file format differs from version 4. The store names format 4
  when it opens a file, so an update should keep reading old files. This is not tested against version 5.
- We write SQL and its mapping to Swift by hand.
- BSD-3-Clause asks for the licence text with anything we distribute. It is in
  `swift/LightStore/LICENSE-SQLCipher.txt` and has to ship with the app before a release to others.
- Losing the Keychain item loses the store. Meta can send back only a part of the old messages.
- Revisit if Go's SQLite leaves the app, when SQLCipher 5 is stable, or if the SQL grows enough to want GRDB.

## Sources

Read on 2026-12-22:

- SQLCipher API, raw keys and `cipher_compatibility`: `www.zetetic.net/sqlcipher/sqlcipher-api/`, undated.
- SQLCipher 4.22.0 and 5.0.0-rc.1: `www.zetetic.net/blog/2026/12/15/sqlcipher-4.22.0-and-5.0.0-rc.1-release/`,
  2026-12-15, and `README.md` and `CHANGELOG.md` at tag `v4.22.0`.
- SQLCipher.swift: `Package.swift` and `README.md` at tag `4.22.0`.
- GRDB: `Package.swift` at tag `v7.12.1`, in `groue/GRDB.swift` and in Zetetic's fork `sqlcipher/GRDB.swift`.
- SQLite3 Multiple Ciphers: release notes and `CHANGELOG.md` at tag `v2.8.0`, and
  `utelle.github.io/SQLite3MultipleCiphers/docs/ciphers/cipher_overview/`, undated.
