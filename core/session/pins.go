package session

import (
	"strconv"
	"sync"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

// pins remembers which message is pinned in each plain chat. Meta sends one
// LSSetPinnedMessage record per pin it has seen for a chat, oldest first in no
// guaranteed order; the one with the latest pin time is the one the chat shows.
// Whether Meta keeps older records after an unpin is unchecked.
type pins struct {
	mu       sync.Mutex
	byThread map[int64]pin
}

type pin struct {
	messageID string
	pinnedMs  int64
}

func newPins() *pins {
	return &pins{byThread: make(map[int64]pin)}
}

// apply records tbl's pin changes and returns the chats left without a pin.
func (p *pins) apply(tbl *table.LSTable) (unpinned []int64) {
	if tbl == nil {
		return nil
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	for _, c := range tbl.LSClearPinnedMessages {
		if _, ok := p.byThread[c.ThreadKey]; ok {
			delete(p.byThread, c.ThreadKey)
			unpinned = append(unpinned, c.ThreadKey)
		}
	}
	reset := make(map[int64]bool)
	latest := make(map[int64]pin)
	for _, s := range tbl.LSSetPinnedMessage {
		if cur, ok := latest[s.ThreadKey]; !ok || s.PinnedTimestampMs > cur.pinnedMs {
			latest[s.ThreadKey] = pin{messageID: s.MessageId, pinnedMs: s.PinnedTimestampMs}
		}
	}
	for key, n := range latest {
		if cur, ok := p.byThread[key]; !ok || n.pinnedMs >= cur.pinnedMs {
			p.byThread[key] = n
			reset[key] = true
		}
	}
	kept := unpinned[:0]
	for _, key := range unpinned {
		if !reset[key] {
			kept = append(kept, key)
		}
	}
	return kept
}

func (p *pins) isPinned(thread int64, messageID string) bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	cur, ok := p.byThread[thread]
	return ok && cur.messageID == messageID
}

func threadIDString(key int64) string { return strconv.FormatInt(key, 10) }
