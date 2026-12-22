#if DEBUG
import Foundation
import LightCore
import LightStore

/// Synthetic chats for the `-demo` launch argument: screenshots, journeys and
/// layout checks need no real account. Every name and line here is invented.
/// Compiled in Debug builds only, and `AppModel` never starts a session with it.
///
/// The chats go into a message store in a temporary folder and take the same way to
/// the window as real ones. Two more arguments help with measurements:
/// - `-demoMessages <count>` adds that many invented messages, half of them to "Lunch Plans",
///   and keeps the store for the next run with the same count.
/// - `-demoArrivals <seconds>` lets a message arrive in "Lunch Plans" that often.
/// - `-demoPhotos <count>` adds that many invented photos to the chat with Ola Wiśniewska, with their
///   thumbnails, and keeps the store as `-demoMessages` does.
/// - `-demoScroll <points per second>` scrolls the chat that is opened to its top and back, and logs
///   the frames that came late and the memory footprint (`DemoScroll`).
///
/// The pictures are drawn by `DemoPhotos`, which stands in for the session: nothing is downloaded.
struct Demo {
    private struct Content: Sendable {
        var chats: [Chat]
        var messages: [Message]
        var unread: [Message]
        var pinned: [Message]
    }

    nonisolated static let accountID = "demome"
    nonisolated static let accountName = "Demo User"
    let storeLocation: StoreLocation
    let photos = DemoPhotos()
    private let arrivalInterval: Int?

    init(arguments: [String]) {
        func number(_ flag: String) -> Int? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return Int(arguments[index + 1])
        }
        arrivalInterval = number("-demoArrivals")
        var location = StoreLocation.temporary()
        let extra = number("-demoMessages") ?? 0
        let photoCount = number("-demoPhotos") ?? 0
        if extra > 0 || photoCount > 0 {
            location.directory = .temporaryDirectory.appending(path: "demo-\(extra)-\(photoCount)", directoryHint: .isDirectory)
            // The next run has to open the file again. The key guards nothing but invented text.
            location.key = { _ in Data(repeating: 0x42, count: 32) }
        }
        location.fill = { store throws(StoreError) in
            guard try await store.chats().isEmpty else { return }
            let content = Self.make()
            try await Self.addMessages(extra, to: content, in: store)
            try await Self.addPhotos(photoCount, in: store)
            try await store.save(content.messages)
            try await store.save(content.unread, countingUnreadFor: Self.accountID)
            for message in content.pinned { try await store.savePinned(message) }
            try await store.saveChats(content.chats)
        }
        storeLocation = location
        if let speed = number("-demoScroll"), speed > 0 { DemoScroll.start(speed: CGFloat(speed)) }
    }

    /// Hands over a new message every `-demoArrivals` seconds.
    func arrivals(_ receive: @escaping (Message) -> Void) {
        guard let arrivalInterval, arrivalInterval > 0 else { return }
        Task {
            for number in 1... {
                try? await Task.sleep(for: .seconds(arrivalInterval))
                receive(Self.message("arrival\(number)", "demo-long", "demo-ola", "Arrival number \(number).", .now))
            }
        }
    }

    private nonisolated static let me = accountID
    private nonisolated static let people: [String: String] = [
        "demo-anna": "Anna Kowalska",
        "demo-marek": "Marek Nowak",
        "demo-ola": "Ola Wiśniewska",
        "demo-piotr": "Piotr Zieliński",
        "demo-kasia": "Kasia Lis",
    ]

    private nonisolated static func make(now: Date = .now) -> Content {
        func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }
        let minute: TimeInterval = 60, hour = 3600 * 1.0, day = 86400 * 1.0

        // A 1:1 chat with a short conversation.
        let annaMessages = [
            message("a1", "demo-anna", "demo-anna", "Are we still on for Saturday?", ago(2 * day + 3 * hour)),
            message("a2", "demo-anna", me, "Yes. I will bring the map.", ago(2 * day + 2 * hour)),
            message("a3", "demo-anna", "demo-anna", "Great.", ago(2 * day + 2 * hour - 20)),
            message("a4", "demo-anna", "demo-anna", "I booked the table for seven.", ago(2 * day + 2 * hour - 40)),
            message("a5", "demo-anna", me, "Perfect, thank you.", ago(day + 5 * hour)),
            message("a6", "demo-anna", "demo-anna", "Running ten minutes late today, sorry!", ago(40 * minute)),
            message("a7", "demo-anna", "demo-anna", "See you at six?", ago(38 * minute)),
        ]

        // A group with several senders, runs, day separators and a pinned message.
        let hikeMessages = [
            message("h1", "demo-hike", "demo-marek", "Trail is open again after the storm.", ago(3 * day + 4 * hour)),
            message("h2", "demo-hike", "demo-marek", "The upper path is still muddy though.", ago(3 * day + 4 * hour - 30)),
            message("h3", "demo-hike", "demo-ola", "Good to know. Boots, then.", ago(3 * day + 3 * hour)),
            message("h4", "demo-hike", me, "I can drive. Room for four.", ago(3 * day + 2 * hour)),
            message("h5", "demo-hike", "demo-anna", "Count me in.", ago(3 * day + hour)),
            message("h6", "demo-hike", "demo-anna", "Should I bring the small stove?", ago(3 * day + hour - 15)),
            message("h7", "demo-hike", "demo-ola", "Yes please, and the good coffee.", ago(3 * day + hour - 90)),
            message("h8", "demo-hike", me, "Meeting point: the car park by the lake, 7:30.", ago(day + 6 * hour)),
            message("h9", "demo-hike", me, "Not 8:00. The light is gone early.", ago(day + 6 * hour - 20)),
            message("h10", "demo-hike", "demo-marek", "Understood. I will set two alarms.", ago(day + 5 * hour)),
            message("h11", "demo-hike", "demo-ola", "A longer message, so the bubble wraps onto a second line and shows how the text and the name sit together in a group.", ago(2 * hour)),
            message("h12", "demo-hike", "demo-ola", "Photo from last year:", ago(2 * hour - 10)),
            message("h13", "demo-hike", "demo-ola", "", ago(2 * hour - 20),
                    [photo("lake-1", 1600, 1200), photo("lake-2", 1200, 1600), photo("lake-3", 1600, 900)]),
            message("h14", "demo-hike", "demo-marek", "Nice. Same spot again?", ago(hour + 20 * minute)),
        ]

        // A group where the last message is your own.
        let designMessages = [
            message("d1", "demo-design", "demo-piotr", "The new sidebar reads better in dark mode.", ago(5 * hour)),
            message("d2", "demo-design", me, "Agreed. I will ship it tomorrow.", ago(4 * hour)),
        ]

        // Every state of a photo, and the other kinds of attachments.
        let photoMessages = [
            message("p1", "demo-photo", "demo-ola", "Look who came to breakfast.", ago(5 * day + 5 * hour), [photo("breakfast", 1600, 1200)]),
            message("p2", "demo-photo", me, "", ago(5 * day + 5 * hour - minute), [photo("tower", 900, 2400)]),
            message("p3", "demo-photo", "demo-ola", "The whole weekend", ago(5 * day + 4 * hour), (1...5).map { photo("weekend-\($0)", 1600, 1200) }),
            message("p4", "demo-photo", "demo-ola", "", ago(5 * day + 4 * hour - 20), [photo("demo-loading", 1200, 1200)]),
            message("p5", "demo-photo", "demo-ola", "", ago(5 * day + 4 * hour - 40), [photo("demo-gone", 1600, 1000)]),
            message("p6", "demo-photo", "demo-ola", "", ago(5 * day + 4 * hour - 60), [photo("demo-failed", 1600, 1200)]),
            message("p7", "demo-photo", "demo-ola", "", ago(5 * day + 3 * hour), [attachment(["kind": "photo", "view_once": true])]),
            message("p8", "demo-photo", "demo-ola", "", ago(5 * day + 3 * hour - 10), [attachment(["kind": "voice", "duration_ms": 9000])]),
            message("p9", "demo-photo", "demo-ola", "", ago(5 * day + 3 * hour - 20), [attachment(["kind": "file", "name": "Packing list.pdf"])]),
            message("p10", "demo-photo", "demo-ola", "This one: https://example.com/trail", ago(5 * day + 3 * hour - 30),
                    [attachment(["kind": "link", "title": "The lake trail", "link": "https://example.com/trail"])]),
            message("p11", "demo-photo", me, "", ago(5 * day), [photo("harbour", 1600, 900)]),
        ]

        // More than two pages, for scrolling back. Runs of up to three, some of them days apart.
        let lunchSenders = ["demo-marek", "demo-ola", me]
        let lunchLines = [
            "Soup again?", "I would rather have the dumplings.", "Table for three at half past twelve.",
            "They were closed last time, so I will call ahead.", "Fine with me.",
            "Can we make it a little later? My meeting runs until noon and the way there takes a while.",
        ]
        let lunchMessages = (1...129).map { number in
            message("l\(number)", "demo-long", lunchSenders[number / 3 % 3], "\(number). \(lunchLines[number % lunchLines.count])",
                    ago(3 * day + Double(130 - number) * 2 * hour + Double(number % 3) * minute))
        } + [message("l130", "demo-long", "demo-ola", lunchPreview, ago(3 * day))]

        let hikePinned = message("hp", "demo-hike", "demo-marek", "Meeting point: car park by the lake, 7:30.", ago(4 * day))

        let hikeParticipants = ["demo-anna", "demo-marek", "demo-ola", me]
        let chats: [Chat] = [
            chat("demo-anna", "Anna Kowalska", .direct, last: ago(38 * minute), participants: ["demo-anna", me],
                 preview: ("text", "See you at six?", "demo-anna")),
            chat("demo-hike", "Weekend Hike", .group, last: ago(hour + 20 * minute), participants: hikeParticipants,
                 preview: ("text", "Nice. Same spot again?", "demo-marek")),
            chat("demo-design", "Design Team", .group, last: ago(4 * hour), participants: ["demo-piotr", "demo-anna", me],
                 preview: ("text", "Agreed. I will ship it tomorrow.", me)),
            chat("demo-piotr", "Piotr Zieliński", .direct, encrypted: true, last: ago(6 * hour), participants: ["demo-piotr", me],
                 preview: ("attachment", nil, "demo-piotr")),
            chat("demo-family", "Family", .group, last: ago(day + 2 * hour), participants: ["demo-ola", "demo-marek", "demo-kasia", me],
                 preview: ("undecryptable", nil, "demo-ola")),
            chat("demo-kasia", "Kasia Lis", .direct, last: ago(day + 9 * hour), participants: ["demo-kasia", me],
                 preview: ("other", "Kasia reacted ❤️ to your message", "demo-kasia")),
            chat("demo-long", "Lunch Plans", .group, last: ago(3 * day), participants: ["demo-marek", "demo-ola", me],
                 preview: ("text", lunchPreview, "demo-ola")),
            chat("demo-photo", "Ola Wiśniewska", .direct, last: ago(5 * day), participants: ["demo-ola", me],
                 preview: ("attachment", nil, me)),
            chat("demo-empty", "", .group, last: ago(20 * day), participants: [], preview: nil),
            chat("demo-old", "Marek Nowak", .direct, encrypted: true, last: ago(60 * day), participants: ["demo-marek", me],
                 preview: ("text", "Thanks, got it.", "demo-marek")),
        ]

        return Content(chats: chats, messages: annaMessages.dropLast(2) + hikeMessages.dropLast() + designMessages + photoMessages + lunchMessages,
                       unread: annaMessages.suffix(2) + hikeMessages.suffix(1), pinned: [hikePinned])
    }

    private nonisolated static let lunchPreview = "The new place on the corner has a lunch menu for eight euros, soup and a main course, and they take reservations for groups of up to ten."

    /// Invented messages from before the demo's own, a minute apart.
    private nonisolated static func addMessages(_ count: Int, to content: Content, in store: MessageStore) async throws(StoreError) {
        let words = "an invented message about nothing with words of every usual length żółw".split(separator: " ")
        let others = content.chats.map(\.id).filter { $0 != "demo-long" }
        let end = Date.now.addingTimeInterval(-90 * 86400)
        for start in stride(from: 0, to: count, by: 500) {
            let batch = (start..<min(start + 500, count)).map { number in
                let text = (0..<Int.random(in: 1...25)).map { _ in words.randomElement()! }.joined(separator: " ")
                return message("x\(number)", number % 2 == 0 ? "demo-long" : others[number / 2 % others.count],
                               number % 5 == 0 ? me : "demo-ola", text, end.addingTimeInterval(Double(number - count) * 60))
            }
            try await store.save(batch)
        }
    }

    /// Photos of every usual shape, some with text in between, older than those the demo always has.
    private nonisolated static func addPhotos(_ count: Int, in store: MessageStore) async throws(StoreError) {
        let sizes = [(1600, 1200), (1200, 1600), (1600, 900), (1200, 1200), (900, 1600)]
        let start = Date.now.addingTimeInterval(-60 * 86400)
        for number in 0..<count {
            let id = "bulk-\(number)", (width, height) = sizes[number % sizes.count]
            let sender = number % 3 == 0 ? me : "demo-ola", time = start.addingTimeInterval(Double(number) * 600)
            try await store.save([message(id, "demo-photo", sender, number % 4 == 0 ? "Photo number \(number + 1)" : "", time,
                                          [photo(id, width, height)])])
            if number % 2 == 0 {
                try await store.save([message(id + "-text", "demo-photo", sender, "Some words after photo \(number + 1).", time.addingTimeInterval(60))])
            }
            guard let data = DemoPhotos.draw(id, width: width, height: height, side: PhotoScaler.thumbnailSide),
                  let thumbnail = await PhotoScaler.thumbnail(of: data) else { continue }
            try await store.saveThumbnail(thumbnail.data, width: thumbnail.width, height: thumbnail.height,
                                          ofAttachment: 0, message: id, in: "demo-photo")
        }
    }

    /// The history event for `-demoHistory <state>`: needs_pin, wrong_pin, restoring,
    /// restored, pin_limit, unavailable or failed. Nil without the argument or for
    /// a state the demo does not know. The numbers are invented.
    static func historyEvent(arguments: [String]) -> Event? {
        guard let flag = arguments.firstIndex(of: "-demoHistory"), arguments.indices.contains(flag + 1) else { return nil }
        let state = arguments[flag + 1]
        var history: [String: Any] = ["state": state]
        switch state {
        case "needs_pin", "restoring", "pin_limit", "unavailable", "failed": break
        case "wrong_pin": history["attempts_remaining"] = 2
        case "restored": history["chats"] = 3; history["messages"] = 120
        default: return nil
        }
        return decode(Event.self, ["type": "history", "history": history])
    }

    // MARK: Builders

    /// An `Event` decodes from core's JSON and has no other initialiser, so the demo builds that JSON.
    private nonisolated static func decode<T: Decodable>(_ type: T.Type, _ json: [String: Any]) -> T {
        do {
            return try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: json))
        } catch {
            fatalError("Demo data does not decode: \(error)")
        }
    }

    private nonisolated static func message(_ id: String, _ chat: String, _ sender: String, _ text: String, _ date: Date,
                                            _ attachments: [StoredAttachment] = []) -> Message {
        Message(id: id, chatID: chat, senderID: sender, text: text, timestamp: date, attachments: attachments)
    }

    /// `name` decides what `DemoPhotos` draws. The address leads nowhere.
    private nonisolated static func photo(_ name: String, _ width: Int, _ height: Int) -> StoredAttachment {
        attachment(["id": name, "kind": "photo", "width": width, "height": height, "full": ["url": "demo:\(name)"]])
    }

    private nonisolated static func attachment(_ json: [String: Any]) -> StoredAttachment {
        StoredAttachment(decode(LightCore.Attachment.self, json))
    }

    private nonisolated static func chat(_ id: String, _ name: String, _ kind: Chat.Kind, encrypted: Bool = false, last: Date,
                                         participants: [String],
                                         preview: (kind: String, text: String?, sender: String)?) -> Chat {
        Chat(id: id, name: name, kind: kind, encrypted: encrypted, lastActivity: last,
             preview: preview.map { StoredPreview(kind: .init(rawValue: $0.kind)!, text: $0.text, senderID: $0.sender) },
             participants: participants.map { StoredParticipant(id: $0, name: $0 == me ? accountName : people[$0] ?? "") })
    }
}
#endif
