import AppKit
import Foundation
import LightCore
@testable import LightStore
import SwiftUI
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import Lightchat

/// A picture in one colour, or a noisy one that makes a larger file.
nonisolated func testPicture(width: Int, height: Int, type: UTType = .jpeg, orientation: Int = 1, alpha: Bool = false) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)!
    if !alpha {
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    CGImageDestinationFinalize(destination)
    return data as Data
}

/// Stands in for `Session.download`: answers from a table and never uses the network.
nonisolated final class FakeDownloader: PhotoDownloader {
    struct Call: Equatable, Sendable {
        var id: String?
        var part: LightCore.Attachment.Part
    }

    private struct State {
        var calls: [Call] = []
        var answers: [String: Result<Data, DownloadError>] = [:]
        var isHeld = false
        var held: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())
    private let picture = testPicture(width: 800, height: 600)

    var calls: [Call] { state.withLock(\.calls) }
    var heldCount: Int { state.withLock { $0.held.count } }

    /// The answer for an attachment ID, for its thumbnail with `/t` behind it.
    func answer(_ id: String, _ result: Result<Data, DownloadError>) { state.withLock { $0.answers[id] = result } }

    /// Lets downloads wait until `release`.
    func hold() { state.withLock { $0.isHeld = true } }

    func release() {
        state.withLock {
            $0.isHeld = false
            $0.held.forEach { $0.resume() }
            $0.held = []
        }
    }

    func releaseOne() {
        state.withLock { if !$0.held.isEmpty { $0.held.removeFirst().resume() } }
    }

    func download(_ attachment: LightCore.Attachment, _ part: LightCore.Attachment.Part) async throws(DownloadError) -> Data {
        if Task.isCancelled { throw .cancelled } // as in LightCore's queue: only before it begins
        await withCheckedContinuation { done in
            state.withLock {
                $0.calls.append(Call(id: attachment.id, part: part))
                if $0.isHeld { $0.held.append(done) } else { done.resume() }
            }
        }
        let key = (attachment.id ?? "") + (part == .thumbnail ? "/t" : "")
        return try (state.withLock { $0.answers[key] } ?? .success(picture)).get()
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
final class PhotoTests {
    private let suite = "lightchat-tests." + UUID().uuidString
    private let defaults: UserDefaults
    private var location = StoreLocation.temporary()
    private let downloader = FakeDownloader()

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
    }

    isolated deinit {
        downloader.release()
        defaults.removePersistentDomain(forName: suite)
        location.remove()
        NSApplication.shared.dockTile.badgeLabel = nil
    }

    // MARK: Builders

    private func launch(online: Bool = true) throws -> AppModel {
        let model = AppModel(defaults: defaults, storeLocation: location)
        if online { model.photos.downloader = downloader }
        model.handle(try event(#"{"type":"account","account":{"id":"me","name":"Test User"}}"#))
        return model
    }

    private func event(_ json: String) throws -> Event {
        try JSONDecoder().decode(Event.self, from: Data(json.utf8))
    }

    private func photo(_ id: String, thumbnail: Bool = false, address: String = "https://KNOWNADDRESS", size: String = #""width":800,"height":600,"#) -> String {
        let source = #"{"url":"\#(address)/\#(id)","key":"\#(Data("KNOWNKEY".utf8).base64EncodedString())"}"#
        return #"{"id":"\#(id)","kind":"photo",\#(size)"full":\#(source)\#(thumbnail ? #","thumbnail":\#(source)"# : "")}"#
    }

    private func message(_ id: String, text: String = "", at seconds: Int = 10, history: Bool = false, _ attachments: String...) throws -> Event {
        try event(#"{"type":"message","message":{"id":"\#(id)","thread_id":"a","sender_id":"other","text":"\#(text)","timestamp_ms":\#(seconds * 1000),"encrypted":true,"history":\#(history),"attachments":[\#(attachments.joined(separator: ","))]}}"#)
    }

    private func id(_ message: String, _ position: Int = 0) -> PhotoID {
        PhotoID(chatID: "a", messageID: message, position: position)
    }

    private func settle(_ model: AppModel) async {
        await model.store?.settle()
        await model.photos.settle()
        await model.store?.settle()
    }

    private func isShown(_ photo: Photo) -> Bool {
        if case .shown = photo.phase { true } else { false }
    }

    private func problem(_ photo: Photo) -> PhotoProblem? {
        if case .problem(let problem) = photo.phase { problem } else { nil }
    }

    /// Lets the main actor go on until `condition` holds; the time limit ends a wait in vain.
    private func wait(_ condition: () -> Bool) async throws {
        while !condition() { try await Task.sleep(for: .milliseconds(1)) }
    }

    // MARK: Store

    @Test func aPhotoShowsAfterARestartWithoutTheNetwork() async throws {
        let first = try launch()
        first.handle(try message("1", text: "caption", photo("p"), photo("q")))
        await settle(first)
        #expect(downloader.calls.count == 2) // when the message arrived, before anyone looked
        await first.prepareToQuit()

        let second = try launch(online: false)
        #expect(await second.shown(in: "a") == ["1"])
        let message = try #require(second.openChat?.messages.first)
        #expect(message.attachments.map(\.kind) == ["photo", "photo"])
        #expect(message.attachments.allSatisfy { $0.source == nil && $0.width == 800 })
        for position in 0...1 {
            let photo = second.photos.show(id("1", position))
            await settle(second)
            #expect(isShown(photo))
        }
        #expect(downloader.calls.count == 2)
    }

    @Test func aKnownMessageGetsTheAttachmentsTheStoreLacksAndLosesNone() async throws {
        let model = try launch()
        model.handle(try message("1", text: "caption"))
        #expect(await model.shown(in: "a") == ["1"])
        #expect(model.openChat?.messages[0].attachments == [])
        model.handle(try message("1", text: "caption", photo("p"))) // as after the update to this version
        await settle(model)
        #expect(model.openChat?.messages[0].attachments.map(\.id) == ["p"])
        model.handle(try message("1", text: "edited")) // a copy without them
        await settle(model)
        #expect(model.openChat?.messages[0].text == "edited")
        #expect(model.openChat?.messages[0].attachments.map(\.id) == ["p"])
        // The thumbnail is there, so a further copy fetches nothing.
        model.handle(try message("1", text: "edited", photo("p")))
        await settle(model)
        #expect(downloader.calls == [.init(id: "p", part: .full)])
    }

    @Test func aRestoredPhotoIsFetchedWhenItComesIntoView() async throws {
        let model = try launch()
        model.handle(try message("1", history: true, photo("p", thumbnail: true)))
        await settle(model)
        #expect(downloader.calls == [])
        let photo = model.photos.show(id("1"))
        await settle(model)
        #expect(isShown(photo))
        #expect(downloader.calls == [.init(id: "p", part: .thumbnail)])
    }

    @Test func aSignOutRemovesThumbnailsAlsoWithADownloadOnItsWay() async throws {
        let model = try launch()
        model.handle(try message("1", photo("p")))
        await settle(model)
        downloader.hold()
        model.handle(try message("2", photo("q")))
        await model.store?.settle()
        try await wait { downloader.heldCount == 1 }
        let store = model.store
        model.signOut()
        downloader.release()
        await store?.settle()
        try await Task.sleep(for: .milliseconds(50)) // the late thumbnail finds no store
        await store?.settle()
        #expect(location.files == [])
        #expect(model.photos.cache.count == 0)
        let photo = model.photos.show(id("1"))
        await model.photos.settle()
        #expect(!isShown(photo))
    }

    @Test func theFilesHoldNoPictureAddressOrKey() async throws {
        let model = try launch()
        let picture = testPicture(width: 640, height: 480) // small enough to be kept as it is
        downloader.answer("p", .success(picture))
        model.handle(try message("1", photo("p")))
        await settle(model)
        let saved = await model.store?.ask { store throws(StoreError) in
            try await store.thumbnail(ofAttachment: 0, message: "1", in: "a")
        }
        #expect(saved == picture)
        #expect(location.files.contains("messages-me.db"))
        for name in location.files {
            let data = try Data(contentsOf: location.directory.appending(path: name))
            for secret in [Data(picture.prefix(12)), Data("JFIF".utf8), Data("KNOWNADDRESS".utf8), Data("KNOWNKEY".utf8),
                           Data(Data("KNOWNKEY".utf8).base64EncodedString().utf8)] {
                #expect(data.range(of: secret) == nil, "\(name)")
            }
        }
    }

    @Test func aDownloadDoesNotHoldUpTheStore() async throws {
        let model = try launch()
        downloader.hold()
        for number in 1...6 { model.handle(try message("p\(number)", at: number, photo("p\(number)"))) }
        await model.store?.settle()
        try await wait { downloader.heldCount == 2 } // arrivals leave room for what is on screen
        let photo = model.photos.show(id("p6"))
        try await wait { downloader.heldCount == 3 }
        model.handle(try message("text", text: "words", at: 100))
        #expect(await model.shown(in: "a").last == "text")
        downloader.release()
        await settle(model)
        #expect(isShown(photo))
        #expect(downloader.calls.count == 6)
    }

    // MARK: Loading

    @Test func aFailedDownloadIsTriedAgain() async throws {
        let model = try launch()
        downloader.answer("p", .failure(.offline))
        model.handle(try message("1", history: true, photo("p")))
        await settle(model)
        let photo = model.photos.show(id("1"))
        await settle(model)
        #expect(problem(photo) == .failed)
        #expect(downloader.calls.count == 1) // not in a loop

        model.photos.retry(photo)
        await settle(model)
        #expect(problem(photo) == .failed)
        // The connection comes back.
        downloader.answer("p", .success(testPicture(width: 900, height: 600)))
        model.handle(try event(#"{"type":"connected"}"#))
        await settle(model)
        #expect(isShown(photo))
        #expect(downloader.calls.count == 3)
    }

    @Test func anExpiredPhotoIsNotAskedForAgainUntilItHasANewAddress() async throws {
        let model = try launch()
        downloader.answer("p", .failure(.gone))
        model.handle(try message("1", history: true, photo("p")))
        await settle(model)
        var photo = model.photos.show(id("1"))
        await settle(model)
        #expect(problem(photo) == .gone)
        model.photos.hide(photo)
        photo = model.photos.show(id("1"))
        #expect(problem(photo) == .gone)
        model.handle(try event(#"{"type":"connected"}"#))
        await settle(model)
        #expect(downloader.calls.count == 1)

        downloader.answer("p", .success(testPicture(width: 900, height: 600)))
        model.handle(try message("1", self.photo("p", address: "https://new")))
        await settle(model)
        #expect(isShown(photo))
    }

    @Test func aPhotoThatLeavesTheScreenIsStillSaved() async throws {
        let model = try launch()
        model.handle(try message("1", history: true, photo("p")))
        await settle(model)
        downloader.hold()
        let photo = model.photos.show(id("1"))
        try await wait { downloader.heldCount == 1 }
        model.photos.hide(photo)
        #expect(model.photos.shownCount == 0)
        downloader.release()
        await settle(model)
        #expect(!isShown(photo))
        #expect(model.photos.cache.count == 0) // nobody looked, so nothing was decoded for it
        #expect(isShown(await shownAgain("1", in: model)))
        #expect(downloader.calls.count == 1)
    }

    @Test func aPhotoThatComesBackBeforeItsDownloadEndsShows() async throws {
        let model = try launch()
        model.handle(try message("1", history: true, photo("p")))
        await settle(model)
        // Left before the download began, and back at once.
        let left = model.photos.show(id("1"))
        model.photos.hide(left)
        let photo = model.photos.show(id("1"))
        await settle(model)
        #expect(isShown(photo))
        #expect(downloader.calls.count == 1)
        // Two views of one photo, as when a chat is opened again: the first one to go changes nothing.
        let second = model.photos.show(id("1"))
        model.photos.hide(photo)
        #expect(isShown(second))
        model.photos.hide(second)
        #expect(!isShown(second))
    }

    private func shownAgain(_ message: String, in model: AppModel) async -> Photo {
        let photo = model.photos.show(id(message))
        await settle(model)
        return photo
    }

    @Test func aBlurredThumbnailMakesWayForThePhotoItself() async throws {
        let model = try launch()
        let tiny = testPicture(width: 40, height: 30)
        for name in ["p", "gone", "offline"] { downloader.answer(name + "/t", .success(tiny)) }
        downloader.answer("p", .success(testPicture(width: 3000, height: 2000)))
        downloader.answer("gone", .failure(.gone))
        downloader.answer("offline", .failure(.offline))
        for (number, name) in ["p", "gone", "offline"].enumerated() {
            model.handle(try message(name, at: number, history: true, photo(name, thumbnail: true)))
        }
        await settle(model)
        func width(_ photo: Photo) -> Int? { if case .shown(let picture) = photo.phase { picture.width } else { nil } }
        #expect(width(await shownAgain("p", in: model)) == 640)
        #expect(width(await shownAgain("gone", in: model)) == 40) // better than nothing
        #expect(problem(await shownAgain("offline", in: model)) == .failed)
    }

    @Test func aViewOncePhotoIsNamedAndNeverAskedFor() async throws {
        let model = try launch()
        model.handle(try message("1", #"{"kind":"photo","view_once":true}"#))
        #expect(await model.shown(in: "a") == ["1"])
        await settle(model)
        #expect(downloader.calls == [])
        let attachment = try #require(model.openChat?.messages.first?.attachments.first)
        #expect(attachment.isViewOnce && !attachment.isPhoto)
        #expect(attachment.label == String(localized: "View-once photo"))
    }

    @Test func aPhotoWithNothingToDownloadIsGone() async throws {
        let model = try launch()
        model.handle(try message("1", #"{"kind":"photo"}"#))
        await settle(model)
        #expect(problem(await shownAgain("1", in: model)) == .gone)
        #expect(downloader.calls == [])
    }

    // MARK: Pictures

    @Test func aThumbnailIsSmallUprightAndAJPEG() async throws {
        let large = await PhotoScaler.thumbnail(of: testPicture(width: 3000, height: 2000))
        #expect(large.map { [$0.width, $0.height] } == [640, 427])
        let turned = await PhotoScaler.thumbnail(of: testPicture(width: 600, height: 300, orientation: 6))
        #expect(turned.map { [$0.width, $0.height] } == [300, 600])
        let clear = try #require(await PhotoScaler.thumbnail(of: testPicture(width: 100, height: 50, type: .png, alpha: true)))
        #expect(PhotoScaler.type(of: clear.data) == .jpeg)
        #expect(clear.width == 100) // never larger than the photo
        let picture = try #require(await PhotoScaler.picture(clear.data))
        #expect(NSBitmapImageRep(cgImage: picture).colorAt(x: 50, y: 25)?.brightnessComponent ?? 0 > 0.95) // white, not black
        #expect(await PhotoScaler.thumbnail(of: Data("no picture".utf8)) == nil)
        #expect(await PhotoScaler.picture(Data()) == nil)
    }

    @Test func theCacheStaysUnderItsLimitAndDropsTheOldest() async throws {
        let picture = try #require(await PhotoScaler.picture(testPicture(width: 640, height: 480)))
        let cost = picture.bytesPerRow * picture.height
        var cache = PictureCache(limit: cost * 3)
        for number in 1...3 { cache[id("\(number)")] = picture }
        #expect(cache[id("1")] != nil) // used again, so 2 is the oldest now
        cache[id("4")] = picture
        #expect(cache[id("2")] == nil)
        #expect(cache[id("1")] != nil && cache[id("3")] != nil && cache[id("4")] != nil)
        cache[id("4")] = picture // the same one twice counts once
        #expect(cache.cost == cost * 3)
        cache.removeAll()
        #expect(cache.cost == 0 && cache.count == 0)
        #expect(Photos.cacheLimit == 30 * 1024 * 1024)
    }

    @Test func thePlaceOfAPhotoFollowsFromItsSize() {
        func size(_ width: Int?, _ height: Int?) -> [CGFloat] {
            let size = PhotoGroup.size(of: StoredAttachment(kind: "photo", width: width, height: height))
            return [size.width, size.height]
        }
        #expect(size(1600, 1200) == [320, 240])
        #expect(size(1200, 1600) == [240, 320])
        #expect(size(1000, 9000) == [107, 320]) // no thinner than a third
        #expect(size(200, 100) == [200, 100])
        #expect(size(20, 20) == [160, 160])
        #expect(size(nil, 600) == [320, 240])
    }

    // MARK: Chat list

    @Test func theChatListSaysPhotoForOneWithoutACaption() async throws {
        let model = try launch()
        let chat = Chat(id: "a", name: "", kind: .group, encrypted: true, lastActivity: .distantPast,
                        participants: [StoredParticipant(id: "other", name: "Some One")])
        func line() -> String? {
            ChatRow(chat: chat, unread: 0, preview: model.preview(for: chat), accountID: "me").previewLine.map { String($0.characters) }
        }
        model.handle(try event(#"{"type":"threads","threads":[{"id":"a","name":"","kind":"group","encrypted":true,"last_activity_ms":0}]}"#))
        model.handle(try message("1", at: 10, photo("p")))
        await settle(model)
        #expect(line() == "Some: " + String(localized: "Photo"))
        model.handle(try message("2", text: "caption", at: 11, photo("q")))
        await settle(model)
        #expect(line() == "Some: caption")
        model.handle(try message("3", at: 12, #"{"kind":"video"}"#))
        await settle(model)
        #expect(line() == "Some: " + String(localized: "Video"))
        await model.prepareToQuit()
        let next = try launch()
        await next.store?.settle()
        #expect(next.preview(for: chat)?.attachment == .video)
    }

    // MARK: The full photo

    @Test func theFullPhotoIsDownloadedForItsWindowAndCopied() async throws {
        let model = try launch()
        let file = testPicture(width: 3000, height: 1500, type: .png)
        downloader.answer("p", .success(file))
        model.handle(try message("1", photo("p")))
        await settle(model)
        let photo = await shownAgain("1", in: model)
        let stored = try #require(await model.store?.ask { store throws(StoreError) in
            try await store.messages(in: "a", limit: 1)
        }?.first)
        model.open(photo, of: stored, name: nil)
        let open = try #require(model.openPhoto)
        #expect(open.small != nil)
        await open.load(side: 2000)
        guard case .shown(let picture) = open.phase else { throw CancellationError() }
        #expect(picture.width == 2000)
        #expect(open.file?.data == file && open.file?.type == .png)

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        open.copy(to: pasteboard)
        #expect(pasteboard.data(forType: .png) == file)
        #expect(NSImage(pasteboard: pasteboard)?.size.width == 3000)
        #expect(open.fileName.hasSuffix("1970-01-01 " + open.timestamp.formatted(.verbatim("\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits)", timeZone: .current, calendar: .current))))

        downloader.answer("p", .failure(.gone))
        await open.load(side: 2000)
        guard case .problem(.gone) = open.phase else { throw CancellationError() }
        model.signOut()
        #expect(model.openPhoto == nil)
    }

    @Test func escapeClosesThePhotoWindow() async throws {
        let model = try launch()
        var closed = 0
        model.open(model.photos.show(id("1")), of: Message(id: "1", chatID: "a", senderID: "me", text: "", timestamp: .now), name: nil)
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 500, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: PhotoView(close: { closed += 1 }).environment(model))
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(100))
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                   context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
        #expect(closed == 0)
        #expect(window.performKeyEquivalent(with: escape))
        #expect(closed == 1)
    }
}
