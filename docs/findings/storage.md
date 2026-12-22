# Storage

What we measured while choosing and building the encrypted message store
([ADR 0008](../adr/0008-build-sqlcipher-into-the-message-store.md)). All numbers are from an Apple M2 Pro with
macOS 27.3 and Swift 6.4.4.

## A second SQLite can silently replace the encrypted one

LightCore's Go archive exports 273 `sqlite3_*` functions of `mattn/go-sqlite3` v1.14.55, which has no encryption.
A C program linked `liblightcore.a` and Zetetic's `SQLCipher.framework` 4.22.0, opened a file, set a key and wrote
one row. The order of the two on the linker's command line decided which SQLite it got:

| First on the command line | `sqlite3_open_v2` came from | Result of `PRAGMA key` | File on disk |
|---|---|---|---|
| `SQLCipher.framework` | the framework | 0 | encrypted |
| `liblightcore.a` | the Go archive | 0 | `SQLite format 3`, plain text |

The build printed no warning. Both copies are SQLite 3.55.0, so the version number does not tell them apart. The
source ID does: SQLCipher's ends in `alt1`. With `sqlite3_key` instead of the pragma the wrong copy returned an
error, and still wrote the plain file when the program went on.

- Evidence: a test program outside the repo, `dladdr` on `sqlite3_open_v2`, the first bytes of each file and a
  search for the text, 2026-12-22.
- Confidence: confirmed (2026-12-22)

## LightStore and LightCore each use their own SQLite in one binary

`store-link-check` links `CLightCore.xcframework` and LightStore. It writes a file with the SQLite of each while the
store is open. The archive's copy has a source ID ending in `e56a985` and writes a plain file. LightStore's copy has
one ending in `e56alt1`, and its file has no SQLite header and does not contain the text.

In the linked binary `nm` lists `sqlite3_open_v2`, `sqlite3_sourceid` and `sqlite3_step` twice: global from the Go
archive, local from LightStore. LightStore's object file neither exports nor imports any `sqlite3_*` name, so the
link order cannot change which copy it uses. It does export 22 names of SQLCipher's own, such as
`sqlcipher_extra_init`. They would clash only with a second SQLCipher.

- Evidence: `swift run store-link-check` in `swift/LightStore/LinkCheck`, a step of `scripts/check.sh`, and `nm` on
  its debug binary and on `csqlcipher.o`, 2026-12-22.
- Confidence: confirmed (2026-12-22) for the command-line binary, and for the app by the next finding.

## The app writes an encrypted file in Debug and in Release

The app links LightCore's Go archive and LightStore. Its test `theFilesOfTheAppHoldNoText` saves a chat, a message and
a chat list through the app's own code and reads the files while the store is open. Neither the database nor its
write-ahead log has the SQLite header or the known text.

- Evidence: the test inside the app, built with the Debug and with the Release configuration (the latter with
  `ENABLE_TESTABILITY=YES`), 2026-12-22. The store of a demo run could not be read from Terminal: macOS protects the
  app's container.
- Confidence: confirmed (2026-12-22)

## The store takes about half a megabyte for 100,000 messages

`lightstore-probe` wrote 100,000 invented messages of 1 to 25 words, half of them in one chat, and opened the file
again in a new process:

| | Release build |
|---|---|
| Footprint before opening the store | 1.66 MB |
| Footprint after opening it and reading 50 messages | 2.13 MB |
| Footprint after paging through all 50,000 messages of the chat | 3.7 MB |
| Opening the file, key and schema check included | 0.8 to 0.9 ms |
| First page of 50 messages | 0.14 to 0.16 ms |
| Next page of 50 | 0.12 to 0.13 ms |
| Chat list, 100 chats with 5 participants each | 0.3 ms |
| Writing all messages in batches of 500, and the chat list | 2.6 s |
| File size | 29.4 MB, about 290 bytes per message |

SQLite's page cache is limited to 1 MB on purpose, and the last footprint includes it.

- Evidence: `lightstore-probe fill` and three runs of `open`, footprint from `proc_pid_rusage`, 2026-12-22.
- Confidence: confirmed (2026-12-22) with the file already in the system's file cache. The first opening after a
  restart of the Mac is not measured and should take longer. The app's footprint with a hidden window over an hour is
  in
  [baseline memory](baseline-memory.md).

## SQLCipher and SQLite3 Multiple Ciphers cost the same

One C program, compiled with each library's single source file, wrote 100,000 rows with two indexes and read 50 of
them in a new process, twice:

| | Write | Open and read 50 | Footprint after | Read all rows | File |
|---|---|---|---|---|---|
| SQLCipher 4.22.0, no key | 0.8 s | 0.7 ms | 1.94 MB | 9 ms | 26.4 MB |
| SQLCipher 4.22.0 | 1.4 s | 1.0 ms | 2.0 MB | 26 ms | 26.5 MB |
| SQLite3 Multiple Ciphers 2.8.0, ChaCha20 | 1.5 s | 0.9 ms | 1.98 MB | 28 ms | 26.5 MB |
| SQLite3 Multiple Ciphers 2.8.0, SQLCipher format | 2.6 s | 1.2 ms | 2.05 MB | 52 ms | 26.5 MB |

- Evidence: a test program outside the repo, `clang -O2`, raw keys, page cache 1 MB, WAL, 2026-12-22.
- Confidence: likely (2026-12-22). One write and two reads each, so small differences mean nothing.

## SQLCipher's single source file comes out the same each time

SQLCipher publishes no `sqlite3.c`. Its makefile generates one, with a small Tcl interpreter it builds itself. Three
builds of 4.22.0 in separate folders gave files with the same SHA-256, so `build-sqlcipher.sh` checks the result as
well as the download.

- Evidence: `shasum -a 256` on `sqlite3.c` and `sqlite3.h` of three builds, 2026-12-22.
- Confidence: confirmed (2026-12-22) on one Mac with one version of the Xcode tools.
