package session

import (
	"cmp"
	"slices"
	"strconv"
	"sync"

	"go.mau.fi/mautrix-meta/pkg/messagix/table"
)

// inbox folds Meta's sync tables into one thread list: threads from both sync
// groups, contact names, participants, each chat's last message, and the
// mapping Meta sends from a plain thread key to the encrypted chat that
// replaced it. Every change yields a full snapshot; a list of a few hundred
// threads is cheap to resend.
type inbox struct {
	mu       sync.Mutex
	threads  map[int64]*rawThread // by plain thread key, or by JID user for encrypted-only chats
	contacts map[int64]string
	jidFor   map[int64]int64            // plain thread key -> encrypted chat JID user
	inChat   map[int64]map[int64]string // thread key as in threads -> contact ID -> nickname
	account  int64
}

type rawThread struct {
	key          int64
	name         string
	threadType   table.ThreadType
	lastActivity int64
	preview      Preview
	previewMs    int64 // time of the message preview describes; 0 with no preview
	hasPreview   bool
}

func newInbox() *inbox {
	return &inbox{
		threads:  make(map[int64]*rawThread),
		contacts: make(map[int64]string),
		jidFor:   make(map[int64]int64),
		inChat:   make(map[int64]map[int64]string),
	}
}

// setAccount names the logged-in user, who is a participant of every chat.
func (in *inbox) setAccount(id int64, name string) {
	in.mu.Lock()
	defer in.mu.Unlock()
	in.account = id
	in.setContact(id, name)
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
		in.setSnippet(t.ThreadKey, t.Snippet, t.SnippetSenderContactId, t.IsAdminSnippet, t.LastActivityTimestampMs)
		changed = true
	}
	for _, t := range tbl.LSUpdateOrInsertThread {
		changed = in.upsert(t.ThreadKey, t.ThreadName, t.ThreadType, t.LastActivityTimestampMs) || changed
		changed = in.setSnippet(t.ThreadKey, t.Snippet, t.SnippetSenderContactId, t.IsAdminSnippet, t.LastActivityTimestampMs) || changed
	}
	for _, s := range tbl.LSUpdateThreadSnippet {
		if t := in.threads[s.ThreadKey]; t != nil {
			changed = in.setSnippet(s.ThreadKey, s.Snippet, s.SnippetSenderContactId, s.IsAdminSnippet, max(t.lastActivity, t.previewMs)) || changed
		}
	}
	for _, c := range tbl.LSVerifyContactRowExists {
		changed = in.setContact(c.ContactId, c.Name) || changed
	}
	for _, c := range tbl.LSDeleteThenInsertContact {
		changed = in.setContact(c.Id, c.Name) || changed
	}
	// A participant record names the person only when no contact record has.
	for _, c := range tbl.LSVerifyContactParticipantExist {
		if in.contacts[c.ContactID] == "" {
			changed = in.setContact(c.ContactID, c.Name) || changed
		}
	}
	for _, p := range tbl.LSRemoveAllParticipantsForThread {
		if len(in.inChat[p.ThreadKey]) > 0 {
			delete(in.inChat, p.ThreadKey)
			changed = true
		}
	}
	for _, p := range tbl.LSAddParticipantIdToGroupThread {
		changed = in.addParticipant(p.ThreadKey, p.ContactId, p.Nickname) || changed
	}
	for _, p := range tbl.LSRemoveParticipantFromThread {
		if _, ok := in.inChat[p.ThreadKey][p.ParticipantId]; ok {
			delete(in.inChat[p.ThreadKey], p.ParticipantId)
			changed = true
		}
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

// setSnippet takes Meta's own preview of a thread's last message, unless a
// newer message already set one. Meta's snippet is already worded for the
// list, so an attachment shows as Meta's text.
func (in *inbox) setSnippet(key int64, snippet string, sender int64, admin bool, timestampMs int64) bool {
	t := in.threads[key]
	if t == nil || snippet == "" {
		return false
	}
	p := Preview{Text: snippet, Kind: PreviewText}
	if admin {
		p.Kind = PreviewOther
	}
	if sender != 0 {
		p.SenderID = strconv.FormatInt(sender, 10)
	}
	return in.setPreview(t, p, timestampMs)
}

func (in *inbox) setPreview(t *rawThread, p Preview, timestampMs int64) bool {
	if t.hasPreview && timestampMs < t.previewMs {
		return false
	}
	if t.hasPreview && t.preview == p && t.previewMs == timestampMs {
		return false
	}
	t.preview, t.previewMs, t.hasPreview = p, timestampMs, true
	return true
}

// noteMessage makes m the preview of its chat if it is the newest message
// seen there, and reports whether the thread list changed. The chat must be
// known already: for encrypted messages, call seen first.
func (in *inbox) noteMessage(m *Message) bool {
	p := m.preview()
	if p == nil {
		return false
	}
	n, err := strconv.ParseInt(m.ThreadID, 10, 64)
	if err != nil {
		return false
	}
	in.mu.Lock()
	defer in.mu.Unlock()
	t := in.threads[in.keyFor(n)]
	if t == nil {
		return false
	}
	changed := in.setPreview(t, *p, m.Timestamp)
	if m.Timestamp > t.lastActivity {
		t.lastActivity = m.Timestamp
		changed = true
	}
	return changed
}

// setParticipants replaces the participants of the chat with the given Thread ID,
// as the encryption client reports them for an encrypted group.
func (in *inbox) setParticipants(id string, contacts []int64) bool {
	n, err := strconv.ParseInt(id, 10, 64)
	if err != nil {
		return false
	}
	in.mu.Lock()
	defer in.mu.Unlock()
	key := in.keyFor(n)
	old := in.inChat[key]
	fresh := make(map[int64]string, len(contacts))
	for _, c := range contacts {
		fresh[c] = old[c]
	}
	same := len(old) == len(fresh)
	for c := range fresh {
		if _, ok := old[c]; !ok {
			same = false
		}
	}
	in.inChat[key] = fresh
	return !same
}

// needsParticipants reports whether the chat with the given Thread ID is a group
// with no participants known.
func (in *inbox) needsParticipants(id string) bool {
	n, err := strconv.ParseInt(id, 10, 64)
	if err != nil {
		return false
	}
	in.mu.Lock()
	defer in.mu.Unlock()
	key := in.keyFor(n)
	t := in.threads[key]
	if t == nil {
		return false
	}
	kind, _ := threadKind(t.threadType)
	return kind == ThreadGroup && len(in.inChat[key]) == 0
}

func (in *inbox) addParticipant(key, contact int64, nickname string) bool {
	m := in.inChat[key]
	if m == nil {
		m = make(map[int64]string)
		in.inChat[key] = m
	}
	if cur, ok := m[contact]; ok && cur == nickname {
		return false
	}
	m[contact] = nickname
	return true
}

// plainKey is the plain thread key of the encrypted chat with the given Thread
// ID. It is known only for a chat Meta moved from a plain thread.
func (in *inbox) plainKey(id string) (int64, bool) {
	n, err := strconv.ParseInt(id, 10, 64)
	if err != nil {
		return 0, false
	}
	in.mu.Lock()
	defer in.mu.Unlock()
	for key, jid := range in.jidFor {
		if jid == n {
			return key, true
		}
	}
	return 0, false
}

// keyFor turns a Thread ID into the key of threads. Callers hold mu.
func (in *inbox) keyFor(id int64) int64 {
	for k, jid := range in.jidFor {
		if jid == id {
			return k
		}
	}
	return id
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
		thread := Thread{
			ID:           strconv.FormatInt(id, 10),
			Name:         name,
			Kind:         kind,
			Encrypted:    encrypted,
			LastActivity: t.lastActivity,
			Participants: in.participants(t.key, id, kind),
		}
		if t.hasPreview {
			p := t.preview
			thread.Preview = &p
		}
		out = append(out, thread)
	}
	slices.SortFunc(out, func(a, b Thread) int {
		return cmp.Or(cmp.Compare(b.LastActivity, a.LastActivity), cmp.Compare(a.ID, b.ID))
	})
	return out
}

// participants lists the people in a chat, the own account included, sorted
// by ID. A direct chat without participant records is its peer, whose ID is
// the chat's own ID, and the own account. Callers hold mu.
func (in *inbox) participants(key, id int64, kind ThreadKind) []Participant {
	people := in.inChat[key]
	if len(people) == 0 && kind == ThreadDirect {
		people = map[int64]string{id: ""}
	}
	if len(people) == 0 {
		return nil
	}
	out := make([]Participant, 0, len(people)+1)
	hasAccount := false
	for c, nickname := range people {
		hasAccount = hasAccount || c == in.account
		name := nickname
		if name == "" {
			name = in.contacts[c]
		}
		out = append(out, Participant{ID: strconv.FormatInt(c, 10), Name: name})
	}
	if !hasAccount && in.account != 0 {
		out = append(out, Participant{ID: strconv.FormatInt(in.account, 10), Name: in.contacts[in.account]})
	}
	slices.SortFunc(out, func(a, b Participant) int { return cmp.Compare(a.ID, b.ID) })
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
