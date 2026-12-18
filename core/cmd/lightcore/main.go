// Command lightcore is built with -buildmode=c-archive into the library the
// Swift app links (ADR 0001). Its C API is four functions; everything else
// travels as JSON:
//
//	int64_t lc_start(const char *config_json, lc_event_cb cb, void *ctx, char **error_out);
//	void    lc_stop(int64_t handle);
//	void    lc_free(char *s);
//
// cb is called from Go threads with one JSON-encoded session.Event at a time;
// the string is valid only during the call. After lc_stop returns, cb is not
// called again for that handle.
package main

/*
#include <stdint.h>
#include <stdlib.h>

typedef void (*lc_event_cb)(void *ctx, const char *event_json);

static inline void lc_call(lc_event_cb cb, void *ctx, const char *event_json) {
	cb(ctx, event_json);
}
*/
import "C"

import (
	"encoding/json"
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
func lc_start(configJSON *C.char, cb C.lc_event_cb, ctx unsafe.Pointer, errorOut **C.char) C.int64_t {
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
	})
	if err != nil {
		return fail(err.Error())
	}
	id := nextID.Add(1)
	sessions.Store(id, s)
	return C.int64_t(id)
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
