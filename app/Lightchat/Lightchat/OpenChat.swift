import Foundation
import LightStore

/// The selected chat: the only one whose messages are in memory (ADR 0004). It starts
/// with the newest page from the store and grows by a page at a time as the person
/// scrolls up. Another selection replaces it, which frees the messages.
struct OpenChat {
    let id: Chat.ID
    /// The loaded messages, oldest first.
    private(set) var messages: [Message] = []
    private(set) var pinned: Message?
    /// False until the newest page has come from the store.
    private(set) var isLoaded = false
    /// Whether the store may hold messages before the first loaded one.
    private(set) var hasOlder = false
    private(set) var isReadingOlder = false
    /// The time of the oldest message of the newest page. Older pages stay out of read reports.
    private var newestPageStart = Date.distantPast

    init(id: Chat.ID) {
        self.id = id
    }

    /// The messages a read report may take along: the newest page and what came after it.
    var recent: ArraySlice<Message> {
        messages.drop { $0.timestamp < newestPageStart }
    }

    /// The message to read the next older page before, or nil when there is nothing to
    /// read or a page is on its way.
    var olderPageStart: Message? {
        isLoaded && hasOlder && !isReadingOlder ? messages.first : nil
    }

    /// Notes that the caller reads the next older page.
    mutating func startReadingOlder() {
        isReadingOlder = true
    }

    /// Takes a page from the store. An older page asked for in an earlier visit to the chat
    /// comes before the newest one of this visit and is dropped.
    mutating func add(_ page: StoreQueue.Page) {
        if page.isNewest {
            guard !isLoaded else { return }
            isLoaded = true
            pinned = page.pinned
            messages = page.messages
            newestPageStart = page.messages.first?.timestamp ?? .distantPast
        } else {
            guard isReadingOlder else { return }
            isReadingOlder = false
            // A message whose time changed meanwhile may be in both.
            let loaded = Set(messages.map(\.id))
            messages.insert(contentsOf: page.messages.filter { !loaded.contains($0.id) }, at: 0)
        }
        hasOlder = page.hasOlder
    }

    mutating func pin(_ message: Message?) {
        guard isLoaded else { return } // the page on its way brings it
        pinned = message
    }

    /// Takes messages that were just saved, each to its place in time.
    mutating func add(_ saved: [Message], isNew: [Bool]) {
        guard isLoaded else { return } // the page on its way holds them
        for (message, isNew) in zip(saved, isNew) where message.chatID == id {
            var message = message
            // The same rules as in the store, so that the chat reads the same when it is opened again.
            if !isNew {
                guard let index = messages.lastIndex(where: { $0.id == message.id }) else { continue }
                let held = messages[index]
                if message.undecryptable && !held.undecryptable { continue }
                message.history = held.history
                if message.timestamp == held.timestamp {
                    messages[index] = message
                    continue
                }
                messages.remove(at: index)
            }
            insert(message)
        }
    }

    /// Finds the place by bisection instead of sorting. A message with the time of another
    /// goes after it.
    private mutating func insert(_ message: Message) {
        var low = 0, high = messages.count
        while low < high {
            let middle = (low + high) / 2
            if messages[middle].timestamp <= message.timestamp { low = middle + 1 } else { high = middle }
        }
        // Older than everything loaded, maybe with a gap in between: it comes with its page.
        if low == 0, hasOlder { return }
        messages.insert(message, at: low)
    }
}
