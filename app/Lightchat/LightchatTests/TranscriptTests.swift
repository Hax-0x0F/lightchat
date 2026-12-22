import AppKit
import Foundation
import LightCore
import LightStore
import SwiftUI
import Testing
@testable import Lightchat

/// The transcript in a real window of its own, off the screen. It gets scroll events straight
/// from the test, so no pointer moves and nothing takes the focus.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
final class TranscriptTests {
    private let location: StoreLocation
    private let model: AppModel
    private let window: NSWindow
    private var scrollDone: CheckedContinuation<Void, Never>?
    private let downloader = FakeDownloader()
    /// The chat in the window: "a" holds text only, "b" every third message is a photo or a group.
    private var chat = "a"

    init() async throws {
        var location = StoreLocation.temporary()
        location.fill = { store throws(StoreError) in
            try await store.save((1...170).map { number in
                Message(id: "\(number)", chatID: "a", senderID: number % 4 == 0 ? "me" : "other",
                        text: "\(number). " + String(repeating: "invented words ", count: 1 + number * 7 % 23),
                        timestamp: Date(timeIntervalSince1970: 1_766_000_000 + Double(number) * 400))
            })
            try await store.save((1...170).map(Self.photoMessage))
        }
        self.location = location
        model = AppModel(storeLocation: location)
        model.handle(try JSONDecoder().decode(Event.self, from: Data(
            #"{"type":"account","account":{"id":"me","name":"Test User"}}"#.utf8)))
        window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 680, height: 532), styleMask: [.titled],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        model.photos.downloader = downloader
        window.contentView = NSHostingView(rootView: Open().environment(model))
        window.orderBack(nil)
        await open()
    }

    /// The selected chat, as in the main window.
    private struct Open: View {
        @Environment(AppModel.self) private var model

        var body: some View {
            // The window takes the size of its content, so there is some without a chat as well.
            ZStack {
                Color.clear
                if let selection = model.selection {
                    ChatView(chat: Chat(id: selection, name: "Chat", kind: .direct, encrypted: false, lastActivity: .distantPast))
                }
            }
            .frame(width: 680, height: 532)
        }
    }

    /// Photos come from others, so they lead, and most text is the person's own, so it trails:
    /// the right half of the window shows only text, whose place can be compared while pictures load.
    private nonisolated static func photoMessage(_ number: Int) -> StoredMessage {
        let sizes = [(800, 600), (600, 800), (1600, 900), (300, 2400), (500, 500)]
        let count = number % 15 == 0 ? 5 : number % 9 == 0 ? 2 : number % 3 == 0 ? 1 : 0
        let photos = (0..<count).map { place in
            let (width, height) = sizes[(number / 3 + place) % sizes.count], id = "\(number)-\(place)"
            return StoredAttachment(id: id, kind: "photo", width: width, height: height, isDownloadable: true, source: Data(#"""
                {"id":"\#(id)","kind":"photo","width":\#(width),"height":\#(height),"full":{"url":"none"}}
                """#.utf8))
        }
        return StoredMessage(id: "\(number)", chatID: "b", senderID: count > 0 ? "other" : "me",
                       text: count > 0 ? "" : "\(number). " + String(repeating: "invented words ", count: 1 + number * 7 % 11),
                       timestamp: Date(timeIntervalSince1970: 1_766_000_000 + Double(number) * 400), attachments: photos)
    }

    isolated deinit {
        downloader.release()
        window.close()
        location.remove()
    }

    /// Opens the chat again and waits until its transcript stands at the bottom.
    private func open() async {
        model.selection = nil
        // The old transcript may outlive the selection for a moment, and it may stand at the bottom.
        repeat { await drawn() } while transcript != nil
        model.selection = chat
        await drawnAtBottom()
    }

    /// Waits until the transcript stands at the bottom; the time limit ends a wait in vain.
    private func drawnAtBottom() async {
        let watch = reportHang("the bottom")
        repeat { await drawn() } while distanceFromBottom >= 2
        watch.cancel()
    }

    /// A wait that never ends fails by the time limit, which does not say where. This does.
    private func reportHang(_ wait: String) -> Task<Void, any Error> {
        Task {
            try await Task.sleep(for: .seconds(20))
            Issue.record("still waiting for \(wait): \(distanceFromBottom) from the bottom, \(state)")
        }
    }

    /// Waits until the store has nothing left to do and what came from it is on the screen. The
    /// first commit may still be the one before an older page shows.
    private func drawn() async {
        await model.store?.settle()
        await Commits.next()
        await Commits.next()
    }

    /// Sends a scroll event and waits until AppKit has carried it out, which is some time after
    /// the event when the main thread is busy.
    private func scrolled(by points: Int32) async {
        let observer = NotificationCenter.default.addObserver(
            forName: NSScrollView.didLiveScrollNotification, object: scrollView, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scrollDone?.resume()
                self?.scrollDone = nil
            }
        }
        let watch = reportHang("the scroll by \(points)")
        await withCheckedContinuation {
            scrollDone = $0
            scroll(by: points)
        }
        watch.cancel()
        NotificationCenter.default.removeObserver(observer)
        await drawn()
    }

    private var scrollView: NSScrollView { transcript! }

    /// Nil while no chat is open.
    private var transcript: NSScrollView? {
        func find(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.frame.height > 200 { return scroll }
            return view.subviews.lazy.compactMap(find).first
        }
        return find(window.contentView!)
    }

    private struct Picture {
        /// The brightness of the transcript in eight bands, for each point of height.
        var rows: [[Int]]
        /// The same for each pixel, and only on the right, where no photo of others is.
        var textPixels: [[Int]]
        var bitmap: NSBitmapImageRep
    }

    private func picture() -> Picture {
        let view = scrollView
        view.window?.displayIfNeeded()
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = bitmap.pixelsHigh / Int(view.bounds.height)
        let bytes = bitmap.bitmapData!, step = bitmap.bitsPerPixel / 8
        let left = 20 * scale, band = (bitmap.pixelsWide - 50 * scale) / 8 // without the scroller
        let rows = (0..<Int(view.bounds.height)).map { y in
            let line = bytes + y * scale * bitmap.bytesPerRow
            return (0..<8).map { index in
                var sum = 0
                for x in stride(from: left + index * band, to: left + (index + 1) * band, by: 3) { sum += Int(line[x * step + 1]) }
                return sum * 3 / band
            }
        }
        let textPixels = (0..<bitmap.pixelsHigh).map { y in
            let line = bytes + y * bitmap.bytesPerRow
            return (5..<8).map { index in
                stride(from: left + index * band, to: left + (index + 1) * band, by: 3).reduce(0) { $0 + Int(line[$1 * step + 1]) } * 3 / band
            }
        }
        return Picture(rows: rows, textPixels: textPixels, bitmap: bitmap)
    }

    private var state: String {
        // A wait may hang because there is no transcript.
        (transcript.map { "offset \($0.contentView.bounds.minY) of \($0.documentView?.frame.height ?? 0), " } ?? "no transcript, ")
            + "\(model.openChat?.messages.count ?? 0) messages, reading older: \(model.openChat?.isReadingOlder ?? false)"
    }

    /// How many points the content moved down between two pictures; nil when nothing matches.
    private func shift(from old: Picture, to new: Picture, within range: ClosedRange<Int> = -130...260) -> Int? {
        let old = old.rows, new = new.rows
        let height = old.count - 90 // the composer covers the rest
        var best = (shift: 0, difference: Double.infinity)
        for shift in range {
            var sum = 0, count = 0
            for y in stride(from: max(0, -shift), to: min(height, height - shift), by: 2) {
                let a = old[y], b = new[y + shift]
                for band in 0..<8 { sum += abs(a[band] - b[band]) }
                count += 8
            }
            let difference = Double(sum) / Double(max(count, 1))
            if count > 400, difference < best.difference { best = (shift, difference) }
        }
        return best.difference < 1.5 ? best.shift : nil
    }

    private func scroll(by points: Int32) {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: points, wheel2: 0, wheel3: 0)!
        scrollView.scrollWheel(with: NSEvent(cgEvent: event)!)
    }

    private func arrive(_ id: String, from sender: String = "other") throws {
        model.handle(try JSONDecoder().decode(Event.self, from: Data(#"""
            {"type":"message","message":{"id":"\#(id)","thread_id":"a","sender_id":"\#(sender)","text":"A new message",
            "timestamp_ms":1766900000000,"encrypted":false}}
            """#.utf8)))
    }

    private var distanceFromBottom: CGFloat {
        guard let scrollView = transcript else { return .infinity }
        let clip = scrollView.contentView
        return scrollView.documentView!.frame.height + clip.contentInsets.bottom - clip.bounds.maxY
    }

    // MARK: Tests

    @Test func olderPagesComeInWithoutMovingTheText() async throws {
        #expect(model.openChat?.messages.count == 50) // opening a chat reads one page
        let commits = Commits(of: scrollView)
        defer { commits.stop() }
        var old = picture(), pages = 0
        while scrollView.contentView.bounds.minY > 0 {
            let loaded = model.openChat?.messages.count, before = scrollView.contentView.bounds.minY, oldState = state
            await scrolled(by: 160)
            let new = picture()
            let grew = model.openChat?.messages.count != loaded
            if grew { pages += 1 }
            if before >= 160 {
                let moved = shift(from: old, to: new)
                if abs((moved ?? .max) - 160) > 2 {
                    Issue.record("moved \(moved.map(String.init) ?? "elsewhere"), page came in: \(grew); before: \(oldState); after: \(state)")
                    for (name, picture) in [("before", old), ("after", new)] {
                        if let png = picture.bitmap.representation(using: .png, properties: [:]) {
                            Attachment.record(png, named: "\(name).png")
                        }
                    }
                    return
                }
            }
            old = new
        }
        // Not for a single frame either: when the content grows by a page, the offset grows with it.
        #expect(commits.pages.count == 3)
        #expect(commits.pages.allSatisfy { $0.isInPlace }, "\(commits.pages)")
        #expect(pages == 3)
        #expect(model.openChat?.messages.map(\.id) == (1...170).map(String.init))
        #expect(scrollView.contentView.bounds.minY <= 0)
    }

    /// No row is in view as a whole then, which leaves the long one to hold on to.
    @Test func aMessageThatFillsTheViewStaysInPlaceToo() async throws {
        let text = (1...700).map(String.init).joined(separator: " ")
        for number in 121...124 {
            model.handle(try JSONDecoder().decode(Event.self, from: Data(#"""
                {"type":"message","message":{"id":"\#(number)","thread_id":"a","sender_id":"other","text":"\#(text)",
                "timestamp_ms":\#((1_766_000_000 + number * 400) * 1000),"encrypted":false}}
                """#.utf8)))
        }
        await model.store?.settle()
        await open()
        while model.openChat?.messages.count == 50, scrollView.contentView.bounds.minY > 0 {
            let old = picture()
            await scrolled(by: 100)
            guard model.openChat?.messages.count != 50 else { continue }
            let moved = try #require(shift(from: old, to: picture()))
            #expect(abs(moved - 100) <= 2)
        }
        #expect(model.openChat?.messages.count == 100)
    }

    /// Scroll events every few milliseconds, as from a trackpad, so that some of them come at the
    /// moment a page does.
    @Test func aPageThatComesInDuringAScrollLandsInPlace() async throws {
        for round in 0..<8 {
            await open()
            let commits = Commits(of: scrollView)
            for step in 0..<400 where scrollView.contentView.bounds.minY > 0 {
                scroll(by: Int32(40 + round * 7))
                try await Task.sleep(for: .milliseconds(4 + (round + step) % 5)) // the rhythm of the events
            }
            await drawn()
            commits.stop()
            #expect(commits.pages.count == 3, """
                round \(round), \(state), same view: \(commits.view === scrollView), \(commits.seen.count) commits
                from \(commits.seen.prefix(3)) to \(commits.seen.suffix(3))
                """)
            #expect(commits.pages.allSatisfy { $0.isInPlace }, "\(commits.pages)")
        }
    }

    @Test func aMessageMovesTheTextOnlyForAPersonAtTheBottom() async throws {
        try arrive("one")
        await drawnAtBottom()

        await scrolled(by: 900)
        try await expectNoMove(when: "two")
        // The same after an older page has been put in place.
        while model.openChat?.messages.count ?? 0 < 100 { await scrolled(by: 200) }
        try await expectNoMove(when: "three")

        try arrive("own", from: "me")
        await drawnAtBottom()
    }

    // MARK: Photos

    private func openPhotos() async {
        chat = "b"
        await open()
        await drawnWithPhotos()
    }

    /// Waits until the pictures of the photos on screen are there too.
    private func drawnWithPhotos() async {
        await drawn()
        await model.photos.settle()
        await drawn()
    }

    /// How much the text differs between two pictures once the first is moved down by `pixels`.
    private func textDifference(from old: Picture, to new: Picture, movedBy pixels: Int) -> Double {
        let height = old.textPixels.count * (old.rows.count - 90) / old.rows.count // the composer covers the rest
        var sum = 0, count = 0
        for y in max(0, -pixels)..<min(height, height - pixels) {
            for (a, b) in zip(old.textPixels[y], new.textPixels[y + pixels]) { sum += abs(a - b) }
            count += 3
        }
        return Double(sum) / Double(max(count, 1))
    }

    /// Pictures that had text to compare. A photo can fill the window, and then there is none.
    private var compared = 0

    /// Records an issue when the text has not moved by `points`, give or take 2.
    private func expectTextFollows(_ points: Int, _ note: String = "", from old: Picture, before: String) -> Picture {
        let new = picture()
        let scale = old.textPixels.count / old.rows.count
        func difference(_ offsets: some Sequence<Int>) -> Double {
            offsets.map { textDifference(from: old, to: new, movedBy: points * scale + $0) }.min() ?? .infinity
        }
        // Where another place fits as well there is nothing to tell them apart by.
        let isThere = difference(-2 * scale...2 * scale) < 1.5
        let isElsewhere = difference([-40, -24, -12, 12, 24, 40].map { $0 * scale }) < 1.5
        if isThere, !isElsewhere { compared += 1 }
        if !isThere {
            Issue.record("the text did not move by \(points) \(note); before: \(before); after: \(state)")
            for (name, picture) in [("before", old), ("after", new)] {
                if let png = picture.bitmap.representation(using: .png, properties: [:]) { Attachment.record(png, named: "\(name).png") }
            }
        }
        return new
    }

    @Test func pagesWithPhotosComeInWithoutMovingTheText() async throws {
        await openPhotos()
        let commits = Commits(of: scrollView)
        defer { commits.stop() }
        var old = picture(), steps = 0
        while scrollView.contentView.bounds.minY > 0, steps < 300 {
            let before = scrollView.contentView.bounds.minY, oldState = state
            await scrolled(by: 160)
            await drawnWithPhotos()
            if before >= 160 {
                old = expectTextFollows(160, from: old, before: oldState)
            } else {
                old = picture()
            }
            steps += 1
        }
        #expect(model.openChat?.messages.count == 170)
        #expect(compared > steps / 2, "\(compared) of \(steps)")
        #expect(commits.pages.count == 3)
        #expect(commits.pages.allSatisfy { $0.isInPlace }, "\(commits.pages)")
    }

    @Test func picturesThatFinishLoadingMoveNothing() async throws {
        await openPhotos()
        for _ in 0..<6 { await scrolled(by: 150) }
        await drawnWithPhotos()
        // From here on no picture comes until it is let go. The store has none for the next ones.
        downloader.hold()
        for _ in 0..<8 { await scrolled(by: 150) }
        #expect(downloader.heldCount > 0)
        let old = picture(), oldState = state, heights = scrollView.documentView?.frame.height
        let commits = Commits(of: scrollView)
        while downloader.heldCount > 0 {
            downloader.releaseOne()
            await drawn()
        }
        downloader.release()
        await drawnWithPhotos()
        commits.stop()
        _ = expectTextFollows(0, from: old, before: oldState)
        #expect(compared == 1)
        #expect(commits.seen.allSatisfy { $0.height == heights && $0.offset == commits.seen.first?.offset })
        #expect(shift(from: old, to: picture()) != 0) // the pictures are there now, on the left
    }

    @Test func picturesThatFinishLoadingDuringAScrollMoveNothing() async throws {
        await openPhotos()
        downloader.hold()
        var old = picture()
        for step in 0..<30 {
            let before = state
            if step % 2 == 1 { downloader.releaseOne() }
            await scrolled(by: 60)
            old = expectTextFollows(60, "at step \(step)", from: old, before: before)
        }
        #expect(downloader.calls.count > 5)
        #expect(compared > 15)
        // Down again, past pictures that are there and some that still load.
        for step in 0..<20 {
            let before = state
            downloader.releaseOne()
            await scrolled(by: -60)
            old = expectTextFollows(-60, "on the way down at step \(step)", from: old, before: before)
        }
    }

    /// The person scrolls on after the message, so a jump that comes late counts as well.
    private func expectNoMove(when id: String) async throws {
        let old = picture()
        try arrive(id)
        await drawn()
        #expect(model.openChat?.messages.last?.id == id)
        #expect(shift(from: old, to: picture()) == 0)
        await scrolled(by: 100)
        #expect(shift(from: old, to: picture()) == 100)
    }
}

/// The height and the offset of a scroll view each time the run loop has sent what it drew to
/// the screen: what a person can see, without the layout steps in between.
@MainActor
private final class Commits {
    private(set) var seen: [(height: CGFloat, offset: CGFloat)] = []
    private var observer: CFRunLoopObserver?
    let view: NSScrollView

    init(of view: NSScrollView) {
        self.view = view
        // Core Animation commits in an observer of the same moment, with a lower order.
        observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, .max) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.seen.append((view.documentView?.frame.height ?? 0, view.contentView.bounds.minY))
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    /// How much the height and the offset grew when an older page appeared.
    struct Page {
        var height: CGFloat
        var offset: CGFloat
        /// The offset grows with the content, but for what the person scrolls in one frame and
        /// for what the estimated height of lazy rows is off by.
        var isInPlace: Bool { abs(height - offset) < 500 }
    }

    var pages: [Page] {
        zip(seen, seen.dropFirst()).map { Page(height: $1.height - $0.height, offset: $1.offset - $0.offset) }
            .filter { $0.height > 1000 }
    }

    /// Waits for the next commit.
    static func next() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, .max) { _, _ in
                done.resume()
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
    }

    func stop() {
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
    }
}
