// Command lightcore is built with -buildmode=c-archive into the library the
// Swift app links (ADR 0001). Its C API is a few functions; everything else
// travels as JSON:
//
//	int64_t lc_start(const char *config_json, lc_event_cb cb, lc_store_cb store, void *ctx, char **error_out);
//	char   *lc_send(int64_t handle, const char *thread_id, const char *text, char **error_out);
//	int     lc_restore_history(int64_t handle, const char *pin, char **error_out);
//	int     lc_mark_read(int64_t handle, const char *thread_id, const char *messages_json, char **error_out);
//	int     lc_download(int64_t handle, const char *attachment_json, int thumbnail, void **bytes_out, size_t *len_out, char **error_out);
//	void    lc_stop(int64_t handle);
//	void    lc_free(char *s);
//
// lc_send blocks until Meta confirms the message, so call it off the main
// thread. It returns the sent message as JSON (session.Message) that lc_free
// releases, or NULL with a message in *error_out that lc_free releases too.
//
// lc_mark_read tells Meta the chat has been read, which the other
// participants see. messages_json is a JSON array of the messages that were
// read (session.ReadMessage), "[]" when the app holds none. It blocks like
// lc_send, so call it off the main thread. It returns 0 once Meta took it,
// else 1 with a message in *error_out that lc_free releases.
//
// lc_download fetches the full photo of an attachment (session.Attachment, as a
// message event carried it), or its thumbnail when thumbnail is not 0. It
// blocks until the file is there, so call it off the main thread; several
// calls may run at once, and lc_stop ends them. It returns LC_MEDIA_OK and
// the file in pages of its own, the only copy there is, which the caller
// releases with munmap(*bytes_out, *len_out). Any other value says what went
// wrong, with a message in *error_out that lc_free releases; it holds no
// address or key.
//
// lc_restore_history starts restoring encrypted history with the history PIN
// and returns at once. It returns LC_HISTORY_STARTED, after which progress
// and the outcome, a wrong PIN included, arrive as "history" events; any
// other value says why it did not start, with a message in *error_out that
// lc_free releases. Core never logs or keeps the PIN.
//
// cb is called from Go threads with one JSON-encoded session.Event at a time;
// the string is valid only during the call. After lc_stop returns, cb is not
// called again for that handle.
//
// store keeps the history device's keys where the app keeps secrets (ADR
// 0007): core calls it with the item to save, or with data NULL to delete
// it, and it returns 0 once that is done. The bytes are valid only during
// the call and are passed back in config_json's "history_device", base64, at
// the next start. Core saves a new device before telling Meta about it, so a
// non-zero result stops the restore. store may be NULL; restoring then fails.
package main

/*
#include <stdint.h>
#include <stdlib.h>
#include <sys/mman.h>

typedef void (*lc_event_cb)(void *ctx, const char *event_json);
typedef int (*lc_store_cb)(void *ctx, const void *data, size_t len);

// Results of lc_restore_history.
enum {
	LC_HISTORY_STARTED = 0,
	LC_HISTORY_INVALID_PIN = 1,
	LC_HISTORY_NO_DEVICE = 2,
	LC_HISTORY_BUSY = 3,
	LC_HISTORY_RESTORED = 4,
	LC_HISTORY_NO_SESSION = 5,
	LC_HISTORY_FAILED = 6,
};

// Results of lc_download.
enum {
	LC_MEDIA_OK = 0,
	LC_MEDIA_GONE = 1,        // the address expired, or the file was removed
	LC_MEDIA_OFFLINE = 2,     // no connection, or too slow
	LC_MEDIA_TOO_LARGE = 3,
	LC_MEDIA_DAMAGED = 4,     // not the file the message describes
	LC_MEDIA_UNAVAILABLE = 5, // nothing to download, such as no thumbnail
	LC_MEDIA_STOPPED = 6,     // the session stopped, or there is none
	LC_MEDIA_FAILED = 7,
};

static inline void *lc_map(size_t len) {
	void *p = mmap(NULL, len, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
	return p == MAP_FAILED ? NULL : p;
}

static inline void lc_call(lc_event_cb cb, void *ctx, const char *event_json) {
	cb(ctx, event_json);
}

static inline int lc_call_store(lc_store_cb cb, void *ctx, const void *data, size_t len) {
	return cb(ctx, data, len);
}
*/
import "C"

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"sync"
	"sync/atomic"
	"unsafe"

	"github.com/Hax-0x0F/lightchat/core/session"
)

var (
	sessions sync.Map // int64 -> *session.Session
	nextID   atomic.Int64
)

//export lc_start
func lc_start(configJSON *C.char, cb C.lc_event_cb, storeCB C.lc_store_cb, ctx unsafe.Pointer, errorOut **C.char) C.int64_t {
	fail := func(msg string) C.int64_t {
		if errorOut != nil {
			*errorOut = C.CString(msg)
		}
		return 0
	}
	if cb == nil {
		return fail("lc_start: callback is NULL")
	}
	var cfg session.Config
	if err := json.Unmarshal([]byte(C.GoString(configJSON)), &cfg); err != nil {
		return fail("lc_start: config: " + err.Error())
	}
	s, err := session.Start(cfg, func(e session.Event) {
		data, err := json.Marshal(e)
		if err != nil {
			data, _ = json.Marshal(session.Event{Type: session.EventError, Error: "encode event: " + err.Error()})
		}
		cs := C.CString(string(data))
		defer C.free(unsafe.Pointer(cs))
		C.lc_call(cb, ctx, cs)
	}, store(storeCB, ctx))
	if err != nil {
		return fail(err.Error())
	}
	id := nextID.Add(1)
	sessions.Store(id, s)
	return C.int64_t(id)
}

// store wraps the app's store callback. The item is passed as a pointer into
// Go memory, which holds no Go pointers and is cleared by core after the
// call, so no copy of it is left in the C heap.
func store(cb C.lc_store_cb, ctx unsafe.Pointer) session.HistoryStore {
	if cb == nil {
		return nil
	}
	return func(data []byte) error {
		var rc C.int
		if len(data) == 0 {
			rc = C.lc_call_store(cb, ctx, nil, 0)
		} else {
			rc = C.lc_call_store(cb, ctx, unsafe.Pointer(&data[0]), C.size_t(len(data)))
		}
		if rc != 0 {
			return fmt.Errorf("the app's key store failed with status %d", int(rc))
		}
		return nil
	}
}

//export lc_send
func lc_send(handle C.int64_t, threadID, text *C.char, errorOut **C.char) *C.char {
	fail := func(msg string) *C.char {
		if errorOut != nil {
			*errorOut = C.CString(msg)
		}
		return nil
	}
	v, ok := sessions.Load(int64(handle))
	if !ok {
		return fail("lc_send: no such session")
	}
	msg, err := v.(*session.Session).Send(context.Background(), C.GoString(threadID), C.GoString(text))
	if err != nil {
		return fail(err.Error())
	}
	data, err := json.Marshal(msg)
	if err != nil {
		return fail("lc_send: encode message: " + err.Error())
	}
	return C.CString(string(data))
}

//export lc_mark_read
func lc_mark_read(handle C.int64_t, threadID, messagesJSON *C.char, errorOut **C.char) C.int {
	fail := func(msg string) C.int {
		if errorOut != nil {
			*errorOut = C.CString(msg)
		}
		return 1
	}
	v, ok := sessions.Load(int64(handle))
	if !ok {
		return fail("lc_mark_read: no such session")
	}
	var read []session.ReadMessage
	if err := json.Unmarshal([]byte(C.GoString(messagesJSON)), &read); err != nil {
		return fail("lc_mark_read: messages: " + err.Error())
	}
	if err := v.(*session.Session).MarkRead(context.Background(), C.GoString(threadID), read); err != nil {
		return fail(err.Error())
	}
	return 0
}

//export lc_restore_history
func lc_restore_history(handle C.int64_t, pin *C.char, errorOut **C.char) C.int {
	fail := func(code C.int, msg string) C.int {
		if errorOut != nil {
			*errorOut = C.CString(msg)
		}
		return code
	}
	v, ok := sessions.Load(int64(handle))
	if !ok {
		return fail(C.LC_HISTORY_NO_SESSION, "lc_restore_history: no such session")
	}
	err := v.(*session.Session).RestoreHistory(C.GoString(pin))
	switch {
	case err == nil:
		return C.LC_HISTORY_STARTED
	case errors.Is(err, session.ErrInvalidPIN):
		return fail(C.LC_HISTORY_INVALID_PIN, err.Error())
	case errors.Is(err, session.ErrNoEncryptionDevice):
		return fail(C.LC_HISTORY_NO_DEVICE, err.Error())
	case errors.Is(err, session.ErrHistoryBusy):
		return fail(C.LC_HISTORY_BUSY, err.Error())
	case errors.Is(err, session.ErrHistoryRestored):
		return fail(C.LC_HISTORY_RESTORED, err.Error())
	default:
		return fail(C.LC_HISTORY_FAILED, err.Error())
	}
}

//export lc_download
func lc_download(handle C.int64_t, attachmentJSON *C.char, thumbnail C.int, bytesOut *unsafe.Pointer, lenOut *C.size_t, errorOut **C.char) C.int {
	fail := func(code C.int, msg string) C.int {
		if errorOut != nil {
			*errorOut = C.CString(msg)
		}
		return code
	}
	if bytesOut == nil || lenOut == nil {
		return fail(C.LC_MEDIA_FAILED, "lc_download: no place for the file")
	}
	v, ok := sessions.Load(int64(handle))
	if !ok {
		return fail(C.LC_MEDIA_STOPPED, "lc_download: no such session")
	}
	var a session.Attachment
	if err := json.Unmarshal([]byte(C.GoString(attachmentJSON)), &a); err != nil {
		// The error is left out: it may quote the attachment.
		return fail(C.LC_MEDIA_FAILED, "lc_download: the attachment is not valid")
	}
	data, err := v.(*session.Session).Download(context.Background(), a, thumbnail != 0, pages)
	if err != nil {
		return fail(mediaResult(err), err.Error())
	}
	*bytesOut, *lenOut = unsafe.Pointer(unsafe.SliceData(data)), C.size_t(len(data))
	return C.LC_MEDIA_OK
}

func mediaResult(err error) C.int {
	for _, r := range []struct {
		err  error
		code C.int
	}{
		{session.ErrMediaGone, C.LC_MEDIA_GONE},
		{session.ErrMediaOffline, C.LC_MEDIA_OFFLINE},
		{session.ErrMediaTooLarge, C.LC_MEDIA_TOO_LARGE},
		{session.ErrMediaDamaged, C.LC_MEDIA_DAMAGED},
		{session.ErrNoMedia, C.LC_MEDIA_UNAVAILABLE},
		{session.ErrMediaStopped, C.LC_MEDIA_STOPPED},
	} {
		if errors.Is(err, r.err) {
			return r.code
		}
	}
	return C.LC_MEDIA_FAILED
}

// pages is a session.Memory outside the Go heap. It maps pages instead of
// calling malloc, which keeps freed blocks of this size: after 200 photos,
// 35 MB of them (docs/findings/media.md).
func pages(old []byte, size int) []byte {
	page := os.Getpagesize()
	mapped := (cap(old) + page - 1) / page * page
	needed := (size + page - 1) / page * page
	start := unsafe.Pointer(unsafe.SliceData(old))
	if needed <= mapped {
		if needed < mapped {
			C.munmap(unsafe.Add(start, needed), C.size_t(mapped-needed))
		}
		if size == 0 {
			return nil
		}
		return unsafe.Slice((*byte)(start), size)
	}
	p := C.lc_map(C.size_t(needed))
	if p == nil {
		return nil
	}
	data := unsafe.Slice((*byte)(p), size)
	if mapped > 0 {
		copy(data, old)
		C.munmap(start, C.size_t(mapped))
	}
	return data
}

//export lc_stop
func lc_stop(handle C.int64_t) {
	if s, ok := sessions.LoadAndDelete(int64(handle)); ok {
		s.(*session.Session).Stop()
	}
}

//export lc_free
func lc_free(s *C.char) {
	C.free(unsafe.Pointer(s))
}

func main() {}
