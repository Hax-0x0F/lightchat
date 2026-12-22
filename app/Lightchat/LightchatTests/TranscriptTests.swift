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
    private let chat = Chat(id: "a", name: "Chat", kind: .direct, encrypted: false, lastActivity: .distantPast)

    init() async throws {
        var location = StoreLocation.temporary()
        location.fill = { store throws(StoreError) in
            try await store.save((1...170).map { number in
                Message(id: "\(number)", chatID: "a", senderID: number % 4 == 0 ? "me" : "other",
                        text: "\(number). " + String(repeating: "invented words ", count: 1 + number * 7 % 23),
                        timestamp: Date(timeIntervalSince1970: 1_766_000_000 + Double(number) * 400))
            })
        }
        self.location = location
        model = AppModel(storeLocation: location)
        model.handle(try JSONDecoder().decode(Event.self, from: Data(
            #"{"type":"account","account":{"id":"me","name":"Test User"}}"#.utf8)))
        window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 680, height: 532), styleMask: [.titled],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ChatView(chat: chat).environment(model))
        window.orderBack(nil)
        await open()
    }

    isolated deinit {
        window.close()
        location.remove()
    }

    /// Opens the chat again and waits until its transcript stands at the bottom.
    private func open() async {
        model.selection = nil
        // The old transcript may outlive the selection for a moment, and it may stand at the bottom.
        repeat { await drawn() } while transcript != nil
        model.selection = "a"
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
        return Picture(rows: rows, bitmap: bitmap)
    }

    private var state: String {
        "offset \(scrollView.contentView.bounds.minY) of \(scrollView.documentView?.frame.height ?? 0), "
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
