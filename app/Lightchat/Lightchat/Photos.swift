import CoreGraphics
import Foundation
import LightCore
import LightStore
import Observation

/// One photo of one message.
nonisolated struct PhotoID: Hashable, Sendable {
    var chatID: String
    var messageID: String
    /// Its place among the attachments of the message.
    var position: Int
}

/// Where the app gets the bytes of a photo. `Session` is the real one; tests and the demo have
/// their own, which never download.
nonisolated protocol PhotoDownloader: AnyObject, Sendable {
    func download(_ attachment: LightCore.Attachment, _ part: LightCore.Attachment.Part) async throws(DownloadError) -> Data
}

nonisolated extension Session: PhotoDownloader {}

/// Why a photo does not show.
nonisolated enum PhotoProblem: Error, Equatable {
    /// Its address expired for good, or it was removed. Another try does not help.
    case gone
    case tooLarge
    /// Worth another try.
    case failed

    init(_ error: DownloadError) {
        switch error {
        case .gone, .unavailable: self = .gone
        case .tooLarge: self = .tooLarge
        case .offline, .damaged, .stopped, .cancelled, .failed: self = .failed
        }
    }
}

/// A photo on screen. Each has an object of its own, so that a picture that has loaded redraws
/// its own view and no other.
@Observable
final class Photo {
    enum Phase {
        /// The store is being asked, which takes a moment only.
        case waiting
        case downloading
        case shown(CGImage)
        case problem(PhotoProblem)
    }

    let id: PhotoID
    fileprivate(set) var phase = Phase.waiting
    /// How many views show it: the transcript of a chat that is opened again appears before the
    /// old one is gone.
    @ObservationIgnored fileprivate var views = 0

    fileprivate init(id: PhotoID) {
        self.id = id
    }
}

/// The pictures of the transcript. A photo on screen gets its thumbnail from memory, from the
/// store, or from Meta, in this order; what comes from Meta is scaled down and saved. Signed
/// addresses expire, so the photos of a message are also fetched when it arrives.
///
/// In memory are the pictures on screen and a few that were there last. Downloads run beside the
/// store's queue, which they never hold up.
final class Photos {
    /// Decoded pictures that are kept after they leave the screen.
    static let cacheLimit = 30 << 20
    /// Of the four downloads `Session` runs at once, those for messages that arrived. The rest
    /// are for what the person looks at.
    private static let arrivalLimit = 2
    /// A thumbnail smaller than this is a blur in the transcript, so the photo itself is scaled
    /// down instead.
    private nonisolated static let smallestSide = 320

    private final class Job {
        var task: Task<Void, Never>?
        var isDownloading = false
        /// Started for a message that arrived: it goes on when the photo leaves the screen.
        let isForArrival: Bool

        init(isForArrival: Bool) { self.isForArrival = isForArrival }
    }

    private enum Outcome {
        case picture(CGImage)
        /// The thumbnail is in the store and nobody looked at it.
        case saved
        case problem(PhotoProblem)
        /// The photo left the screen before its download began.
        case dropped
    }

    /// Set with the session.
    var downloader: (any PhotoDownloader)?
    private var store: StoreQueue?
    private var shown: [PhotoID: Photo] = [:]
    private var jobs: [PhotoID: Job] = [:]
    private var arrivals: [PhotoID] = []
    /// What a photo that comes back into view shows without asking Meta again.
    private var problems: [PhotoID: PhotoProblem] = [:]
    private(set) var cache = PictureCache(limit: cacheLimit)

    /// Goes to the store of another account, or of none, and forgets what it has of the one before.
    func use(_ store: StoreQueue?) {
        self.store = store
        jobs.values.forEach { $0.task?.cancel() }
        jobs = [:]
        arrivals = []
        problems = [:]
        cache.removeAll()
        shown.values.forEach { $0.phase = .waiting }
    }

    // MARK: On screen

    /// The photo for a view that has come on screen. Give it back with `hide`.
    func show(_ id: PhotoID) -> Photo {
        let photo = shown[id] ?? Photo(id: id)
        photo.views += 1
        shown[id] = photo
        if photo.views == 1 { load(photo) }
        return photo
    }

    /// The view is gone. A download that has not begun is dropped; one that runs ends, and its
    /// thumbnail is saved.
    func hide(_ photo: Photo) {
        photo.views -= 1
        guard photo.views == 0 else { return }
        photo.phase = .waiting
        guard shown[photo.id] === photo else { return }
        shown[photo.id] = nil
        if let job = jobs[photo.id], !job.isForArrival { job.task?.cancel() }
    }

    func retry(_ photo: Photo) {
        problems[photo.id] = nil
        load(photo)
    }

    /// Tries what failed again: the connection is back.
    func reconnected() {
        problems = problems.filter { $0.value != .failed }
        reload()
    }

    /// Tries everything again: with a history device Meta signs expired addresses anew.
    func historyRestored() {
        problems = [:]
        reload()
    }

    private func reload() {
        for photo in shown.values where problems[photo.id] == nil {
            if case .problem = photo.phase { load(photo) }
        }
    }

    /// The main window has closed: nothing is on screen until it opens again.
    func emptyCache() {
        cache.removeAll()
    }

    private func load(_ photo: Photo) {
        if let picture = cache[photo.id] {
            photo.phase = .shown(picture)
        } else if let problem = problems[photo.id] {
            photo.phase = .problem(problem)
        } else if let job = jobs[photo.id] {
            photo.phase = job.isDownloading ? .downloading : .waiting
        } else {
            photo.phase = .waiting
            start(photo.id, forArrival: false)
        }
    }

    // MARK: Arrivals

    /// Fetches the thumbnails of messages that have arrived, before their addresses expire. A
    /// known message counts too: it brought newer addresses.
    func arrived(_ messages: [Message]) {
        guard downloader != nil else { return }
        for message in messages {
            for (position, attachment) in message.attachments.enumerated() where attachment.isPhoto && attachment.isDownloadable {
                let id = PhotoID(chatID: message.chatID, messageID: message.id, position: position)
                problems[id] = nil
                arrivals.append(id)
            }
        }
        startArrivals()
    }

    private func startArrivals() {
        while !arrivals.isEmpty, jobs.values.count(where: \.isForArrival) < Self.arrivalLimit {
            let id = arrivals.removeFirst()
            if jobs[id] == nil { start(id, forArrival: true) }
        }
    }

    // MARK: Loading

    private func start(_ id: PhotoID, forArrival: Bool) {
        let job = Job(isForArrival: forArrival)
        jobs[id] = job
        job.task = Task {
            let outcome = await load(id, for: job)
            guard jobs[id] === job else { return } // another account by now
            jobs[id] = nil
            finish(id, outcome)
            startArrivals()
        }
    }

    private func finish(_ id: PhotoID, _ outcome: Outcome) {
        let photo = shown[id]
        switch outcome {
        case .picture(let picture):
            guard let photo else { return }
            cache[id] = picture
            photo.phase = .shown(picture)
        case .problem(let problem):
            // Gone stays gone. Anything else is tried again when the photo comes into view.
            if photo != nil || problem != .failed { problems[id] = problem }
            photo?.phase = .problem(problem)
        case .saved, .dropped:
            if let photo { load(photo) } // it came into view meanwhile
        }
    }

    private func load(_ id: PhotoID, for job: Job) async -> Outcome {
        guard let store else { return .problem(.failed) }
        if job.isForArrival {
            let isSaved = await store.ask { store throws(StoreError) in
                try await store.hasThumbnail(ofAttachment: id.position, message: id.messageID, in: id.chatID)
            }
            if isSaved == true { return .saved }
        } else {
            let saved = await store.ask { store throws(StoreError) in
                try await store.thumbnail(ofAttachment: id.position, message: id.messageID, in: id.chatID)
            }
            if Task.isCancelled { return .dropped }
            if let data = saved ?? nil, let picture = await PhotoScaler.picture(data) { return .picture(picture) }
        }
        do {
            let attachment = try await source(of: id)
            guard let downloader else { return .problem(.failed) }
            job.isDownloading = true
            shown[id]?.phase = .downloading
            let thumbnail = try await Self.fetchThumbnail(of: attachment, from: downloader)
            _ = await store.ask { store throws(StoreError) in
                try await store.saveThumbnail(thumbnail.data, width: thumbnail.width, height: thumbnail.height,
                                              ofAttachment: id.position, message: id.messageID, in: id.chatID)
            }
            guard shown[id] != nil else { return .saved }
            guard let picture = await PhotoScaler.picture(thumbnail.data) else { return .problem(.failed) }
            return .picture(picture)
        } catch DownloadError.cancelled {
            return .dropped
        } catch {
            return .problem((error as? DownloadError).map(PhotoProblem.init) ?? .gone)
        }
    }

    /// The attachment as core sent it, which only the store holds.
    private func source(of id: PhotoID) async throws -> LightCore.Attachment {
        let json = await store?.ask { store throws(StoreError) in
            try await store.source(ofAttachment: id.position, message: id.messageID, in: id.chatID)
        }
        guard let json = json ?? nil else { throw DownloadError.unavailable }
        return try JSONDecoder().decode(LightCore.Attachment.self, from: json)
    }

    private nonisolated static func fetchThumbnail(of attachment: LightCore.Attachment,
                                                   from downloader: any PhotoDownloader) async throws(DownloadError) -> PhotoScaler.Thumbnail {
        var tiny: PhotoScaler.Thumbnail?
        if attachment.has(.thumbnail) {
            do throws(DownloadError) {
                tiny = await PhotoScaler.thumbnail(of: try await downloader.download(attachment, .thumbnail))
            } catch {
                // The photo itself may still be there, unless the connection is not.
                switch error {
                case .gone, .damaged, .unavailable, .tooLarge: break
                case .offline, .stopped, .cancelled, .failed: throw error
                }
            }
        }
        if let tiny {
            let known = max(attachment.width ?? .max, attachment.height ?? .max)
            if tiny.longSide >= smallestSide || tiny.longSide >= known || !attachment.has(.full) { return tiny }
        }
        guard attachment.has(.full) else { throw .unavailable }
        do throws(DownloadError) {
            guard let thumbnail = await PhotoScaler.thumbnail(of: try await downloader.download(attachment, .full)) else {
                throw .damaged
            }
            return thumbnail
        } catch {
            // A blur is better than nothing when the photo will not come.
            if let tiny, PhotoProblem(error) != .failed || error == .damaged { return tiny }
            throw error
        }
    }

    // MARK: The full photo

    /// The thumbnail, if it is in memory.
    func cachedPicture(_ id: PhotoID) -> CGImage? { cache[id] }

    /// Downloads the photo itself. Nothing keeps it but the caller.
    func full(_ id: PhotoID) async throws(PhotoProblem) -> Data {
        do {
            let attachment = try await source(of: id)
            guard let downloader else { throw DownloadError.offline }
            return try await downloader.download(attachment, .full)
        } catch {
            throw (error as? DownloadError).map(PhotoProblem.init) ?? .gone
        }
    }

    // MARK: Tests

    /// Waits until no photo is being loaded any more.
    func settle() async {
        while let task = jobs.values.first?.task { await task.value }
    }

    var shownCount: Int { shown.count }
}

/// Decoded pictures up to a number of bytes. The one that was used longest ago goes first.
struct PictureCache {
    private struct Entry {
        var picture: CGImage
        var turn: Int
        var cost: Int { picture.bytesPerRow * picture.height }
    }

    let limit: Int
    private var entries: [PhotoID: Entry] = [:]
    private var turn = 0
    private(set) var cost = 0

    init(limit: Int) {
        self.limit = limit
    }

    var count: Int { entries.count }

    subscript(id: PhotoID) -> CGImage? {
        mutating get {
            turn += 1
            entries[id]?.turn = turn
            return entries[id]?.picture
        }
        set {
            cost -= entries.removeValue(forKey: id)?.cost ?? 0
            guard let newValue else { return }
            turn += 1
            let entry = Entry(picture: newValue, turn: turn)
            entries[id] = entry
            cost += entry.cost
            while cost > limit, let oldest = entries.min(by: { $0.value.turn < $1.value.turn }) {
                entries[oldest.key] = nil
                cost -= oldest.value.cost
            }
        }
    }

    mutating func removeAll() {
        entries = [:]
        cost = 0
    }
}
