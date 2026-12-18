package session

import (
	"cmp"
	"slices"
	"strconv"
	"sync"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

// inbox folds Meta's sync tables into one thread list: threads from both sync
// groups, contact names for direct chats, and the mapping Meta sends from a
// plain thread key to the encrypted chat that replaced it. Every change yields
// a full snapshot; a list of a few hundred threads is cheap to resend.
type inbox struct {
	mu       sync.Mutex
	threads  map[int64]*rawThread // by plain thread key, or by JID user for encrypted-only chats
	contacts map[int64]string
	jidFor   map[int64]int64 // plain thread key -> encrypted chat JID user
}

type rawThread struct {
	key          int64
	name         string
	threadType   table.ThreadType
	lastActivity int64
}

func newInbox() *inbox {
	return &inbox{
		threads:  make(map[int64]*rawThread),
		contacts: make(map[int64]string),
		jidFor:   make(map[int64]int64),
	}
}

// apply records what tbl says about threads and contacts and reports whether
// the thread list changed.
func (in *inbox) apply(tbl *table.LSTable) bool {
	if tbl == nil {
		return false
	}
	in.mu.Lock()
	defer in.mu.Unlock()
	changed := false
	for _, t := range tbl.LSDeleteThenInsertThread {
		in.threads[t.ThreadKey] = &rawThread{key: t.ThreadKey, name: t.ThreadName, threadType: t.ThreadType, lastActivity: t.LastActivityTimestampMs}
		changed = true
	}
	for _, t := range tbl.LSUpdateOrInsertThread {
		changed = in.upsert(t.ThreadKey, t.ThreadName, t.ThreadType, t.LastActivityTimestampMs) || changed
	}
	for _, c := range tbl.LSVerifyContactRowExists {
		changed = in.setContact(c.ContactId, c.Name) || changed
	}
	for _, c := range tbl.LSDeleteThenInsertContact {
		changed = in.setContact(c.Id, c.Name) || changed
	}
	for _, m := range tbl.LSUpdateThreadAuthorityAndMappingWithOTIDFromJID {
		changed = in.setMapping(m.ThreadKey, m.ThreadJID) || changed
	}
	// A hybrid thread is a plain thread Meta moved to an encrypted chat; it may
	// be the only record of that chat in the sync.
	for _, m := range tbl.LSVerifyHybridThreadExists {
		changed = in.upsert(m.ThreadKey, "", m.ThreadType, m.LastActivityTimestampMS) || changed
		changed = in.setMapping(m.ThreadKey, m.ThreadJID) || changed
	}
	return changed
}

// upsert merges a partial thread record: fields Meta left empty keep their value.
func (in *inbox) upsert(key int64, name string, threadType table.ThreadType, lastActivity int64) bool {
	t := in.threads[key]
	if t == nil {
		in.threads[key] = &rawThread{key: key, name: name, threadType: threadType, lastActivity: lastActivity}
		return true
	}
	before := *t
	if name != "" {
		t.name = name
	}
	if threadType != table.UNKNOWN_THREAD_TYPE {
		t.threadType = threadType
	}
	if lastActivity > t.lastActivity {
		t.lastActivity = lastActivity
	}
	return *t != before
}

func (in *inbox) setContact(id int64, name string) bool {
	if name == "" || in.contacts[id] == name {
		return false
	}
	in.contacts[id] = name
	return true
}

func (in *inbox) setMapping(key, jid int64) bool {
	if jid == 0 || in.jidFor[key] == jid {
		return false
	}
	in.jidFor[key] = jid
	return true
}

// seen makes sure an encrypted chat that only showed up through a message is
// listed, and reports whether that added it.
func (in *inbox) seen(jidUser string, group bool, timestampMs int64) bool {
	id, err := strconv.ParseInt(jidUser, 10, 64)
	if err != nil {
		return false
	}
	in.mu.Lock()
	defer in.mu.Unlock()
	for key, jid := range in.jidFor {
		if jid == id {
			if t := in.threads[key]; t != nil && t.lastActivity < timestampMs {
				t.lastActivity = timestampMs
				return true
			}
			return false
		}
	}
	if t := in.threads[id]; t != nil {
		if t.lastActivity < timestampMs {
			t.lastActivity = timestampMs
			return true
		}
		return false
	}
	threadType := table.ENCRYPTED_OVER_WA_ONE_TO_ONE
	if group {
		threadType = table.ENCRYPTED_OVER_WA_GROUP
	}
	in.threads[id] = &rawThread{key: id, threadType: threadType, lastActivity: timestampMs}
	return true
}

// snapshot is the thread list, most recent first. Folders and other
// non-chat entries are left out.
func (in *inbox) snapshot() []Thread {
	in.mu.Lock()
	defer in.mu.Unlock()
	out := make([]Thread, 0, len(in.threads))
	for _, t := range in.threads {
		kind, encrypted := threadKind(t.threadType)
		if kind == ThreadOther {
			continue
		}
		id := t.key
		if jid, ok := in.jidFor[t.key]; ok {
			id, encrypted = jid, true
		}
		name := t.name
		if name == "" && kind == ThreadDirect {
			name = in.contacts[id]
		}
		out = append(out, Thread{
			ID:           strconv.FormatInt(id, 10),
			Name:         name,
			Kind:         kind,
			Encrypted:    encrypted,
			LastActivity: t.lastActivity,
		})
	}
	slices.SortFunc(out, func(a, b Thread) int {
		return cmp.Or(cmp.Compare(b.LastActivity, a.LastActivity), cmp.Compare(a.ID, b.ID))
	})
	return out
}

// lookup finds a thread in the snapshot by its Thread ID.
func (in *inbox) lookup(id string) (Thread, bool) {
	for _, t := range in.snapshot() {
		if t.ID == id {
			return t, true
		}
	}
	return Thread{}, false
}

// touch moves a thread's last activity forward to timestampMs and reports
// whether that changed the list. id is a Thread ID as the snapshot shows it:
// the plain thread key, or the JID user of an encrypted chat.
func (in *inbox) touch(id string, timestampMs int64) bool {
	n, err := strconv.ParseInt(id, 10, 64)
	if err != nil {
		return false
	}
	in.mu.Lock()
	defer in.mu.Unlock()
	key := n
	for k, jid := range in.jidFor {
		if jid == n {
			key = k
			break
		}
	}
	t := in.threads[key]
	if t == nil || t.lastActivity >= timestampMs {
		return false
	}
	t.lastActivity = timestampMs
	return true
}
