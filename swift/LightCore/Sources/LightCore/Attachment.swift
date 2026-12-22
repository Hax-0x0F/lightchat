import CLightCore
import Foundation
import Synchronization

/// One thing a message carries besides its text (`Attachment` in
/// core/session/media.go). It holds everything `Session.download` needs, so
/// one that was encoded, stored and decoded works after a restart. Encode it
/// with a plain `JSONEncoder`; core reads the same JSON.
///
/// The encoded form holds media keys and signed addresses: keep it only in the
/// encrypted message store, and never log it. `description` leaves them out.
public struct Attachment: Codable, Sendable, Equatable {
    public enum Kind: String, Sendable {
        case photo, video, sticker, gif, voice, file
        /// A link preview: `title`, `subtitle` and `link`.
        case link
        /// Something else, or a kind this version does not know.
        case other
    }

    /// Which file of an attachment to download.
    public enum Part: Sendable {
        case full, thumbnail
    }

    /// Meta's ID of the attachment; nil when it gave none.
    public let id: String?
    public var kind: Kind { Kind(rawValue: rawKind) ?? .other }
    /// Nil, here and below, means that Meta did not say.
    public let mimeType: String?
    /// The size of the full file in bytes.
    public let size: Int?
    public let width: Int?
    public let height: Int?
    public let duration: Duration?
    public let fileName: String?
    /// The title of a link preview, or Meta's description of a sticker.
    public let title: String?
    public let subtitle: String?
    public let link: String?
    /// Its sender let the others open it once. It has nothing to download.
    public let isViewOnce: Bool

    /// What core said, kept so that a stored attachment gets its kind back
    /// once the app knows it.
    private let rawKind: String
    private let full: Source?
    private let thumbnail: Source?
    private let origin: Origin?

    /// Whether `Session.download` can fetch this part. Without a thumbnail,
    /// scale the full photo down.
    public func has(_ part: Part) -> Bool {
        switch part {
        case .full: full != nil
        case .thumbnail: thumbnail != nil
        }
    }

    /// Where a file is and how to read it (`MediaSource` in core). Only core
    /// looks inside.
    private struct Source: Codable, Sendable, Equatable {
        var mimeType: String?
        var width: Int?
        var height: Int?
        var url: String?
        var expires: Int64?
        var path: String?
        var mediaType: String?
        var objectID: String?
        var key: Data?
        var sha256: Data?
        var encryptedSHA256: Data?
        var data: Data?

        enum CodingKeys: String, CodingKey {
            case width, height, url, path, key, sha256, data
            case mimeType = "mime_type"
            case expires = "expires_ms"
            case mediaType = "media_type"
            case objectID = "object_id"
            case encryptedSHA256 = "enc_sha256"
        }
    }

    private struct Origin: Codable, Sendable, Equatable {
        var threadID: String
        var messageID: String
        var timestamp: Int64

        enum CodingKeys: String, CodingKey {
            case threadID = "thread_id"
            case messageID = "message_id"
            case timestamp = "timestamp_ms"
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, size, width, height, title, subtitle, link, full, thumbnail, origin
        case mimeType = "mime_type"
        case duration = "duration_ms"
        case fileName = "name"
        case isViewOnce = "view_once"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        rawKind = try c.decode(String.self, forKey: .kind)
        mimeType = try c.decodeIfPresent(String.self, forKey: .mimeType)
        size = try c.decodeIfPresent(Int.self, forKey: .size)
        width = try c.decodeIfPresent(Int.self, forKey: .width)
        height = try c.decodeIfPresent(Int.self, forKey: .height)
        duration = try c.decodeIfPresent(Int64.self, forKey: .duration).map { .milliseconds($0) }
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        link = try c.decodeIfPresent(String.self, forKey: .link)
        isViewOnce = try c.decodeIfPresent(Bool.self, forKey: .isViewOnce) ?? false
        full = try c.decodeIfPresent(Source.self, forKey: .full)
        thumbnail = try c.decodeIfPresent(Source.self, forKey: .thumbnail)
        origin = try c.decodeIfPresent(Origin.self, forKey: .origin)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encode(rawKind, forKey: .kind)
        try c.encodeIfPresent(mimeType, forKey: .mimeType)
        try c.encodeIfPresent(size, forKey: .size)
        try c.encodeIfPresent(width, forKey: .width)
        try c.encodeIfPresent(height, forKey: .height)
        try c.encodeIfPresent(duration.map { Int64($0 / .milliseconds(1)) }, forKey: .duration)
        try c.encodeIfPresent(fileName, forKey: .fileName)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(subtitle, forKey: .subtitle)
        try c.encodeIfPresent(link, forKey: .link)
        if isViewOnce { try c.encode(true, forKey: .isViewOnce) }
        try c.encodeIfPresent(full, forKey: .full)
        try c.encodeIfPresent(thumbnail, forKey: .thumbnail)
        try c.encodeIfPresent(origin, forKey: .origin)
    }
}

extension Attachment: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String { "Attachment(\(rawKind), \(size.map { "\($0) bytes" } ?? "size unknown"))" }
    public var debugDescription: String { description }
}

/// Why a download gave no file. The app words these; the texts here are for
/// the log and hold no address or key.
public enum DownloadError: Error, Equatable, CustomStringConvertible {
    /// The address expired and Meta gave no new one, or the file was removed.
    case gone
    /// Meta could not be reached, or too slowly. Worth another try.
    case offline
    /// Over core's limit, 25 MB for a photo.
    case tooLarge
    /// What arrived is not the file the message describes.
    case damaged
    /// The attachment does not have this part, or is of a kind core cannot
    /// download yet: `Attachment.has(_:)` says so before.
    case unavailable
    /// The session stopped.
    case stopped
    /// The task was cancelled before the download began.
    case cancelled
    /// Core's text, in English.
    case failed(String)

    public var description: String {
        switch self {
        case .gone: "gone"
        case .offline: "offline"
        case .tooLarge: "too large"
        case .damaged: "damaged"
        case .unavailable: "nothing to download"
        case .stopped: "session stopped"
        case .cancelled: "cancelled"
        case .failed(let message): message
        }
    }

    init(result: Int32, message: String) {
        self = switch Int(result) {
        case LC_MEDIA_GONE: .gone
        case LC_MEDIA_OFFLINE: .offline
        case LC_MEDIA_TOO_LARGE: .tooLarge
        case LC_MEDIA_DAMAGED: .damaged
        case LC_MEDIA_UNAVAILABLE: .unavailable
        case LC_MEDIA_STOPPED: .stopped
        default: .failed(message)
        }
    }
}

extension Session {
    static func download(_ attachment: Attachment, _ part: Attachment.Part, handle: Int64) throws(DownloadError) -> Data {
        guard let json = try? JSONEncoder().encode(attachment) else { throw .failed("the attachment does not encode") }
        var bytes: UnsafeMutableRawPointer?
        var count = 0
        var errorOut: UnsafeMutablePointer<CChar>?
        let result = String(decoding: json, as: UTF8.self).withCString {
            lc_download(handle, UnsafeMutablePointer(mutating: $0), part == .thumbnail ? 1 : 0, &bytes, &count, &errorOut)
        }
        guard Int(result) == LC_MEDIA_OK, let bytes else {
            let message = errorOut.map { String(cString: $0) } ?? "lightcore did not download the file"
            if let errorOut { lc_free(errorOut) }
            throw DownloadError(result: result, message: message)
        }
        // The only copy of the file: it moves into the Data, which unmaps it.
        return Data(bytesNoCopy: bytes, count: count, deallocator: .unmap)
    }
}

/// Runs downloads, which block their thread, off Swift's cooperative threads,
/// and no more than four at once: a chat full of photos does not hold them all
/// in memory.
final class DownloadQueue: Sendable {
    static let limit = 4
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = limit
        queue.qualityOfService = .userInitiated
        return queue
    }()

    func run(_ download: @escaping @Sendable () throws(DownloadError) -> Data) async throws(DownloadError) -> Data {
        let cancelled = Atomic(false)
        let result: Result<Data, DownloadError> = await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                queue.addOperation {
                    let skip = cancelled.load(ordering: .relaxed)
                    done.resume(returning: skip ? .failure(.cancelled) : Result(catching: download))
                }
            }
        } onCancel: {
            cancelled.store(true, ordering: .relaxed)
        }
        return try result.get()
    }
}
