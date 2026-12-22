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
@Suite(.serialized)
final class TranscriptTests {
    private let location: StoreLocation
    private let model: AppModel
    private let window: NSWindow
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
        model.selection = "a"
        await model.store?.settle()
        try await settle()
    }

    isolated deinit {
        window.close()
        location.remove()
    }

    private func settle(_ milliseconds: Int = 150) async throws {
        try await Task.sleep(for: .milliseconds(milliseconds))
    }

    private var scrollView: NSScrollView {
        func find(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.frame.height > 200 { return scroll }
            return view.subviews.lazy.compactMap(find).first
        }
        return find(window.contentView!)!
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
        let clip = scrollView.contentView
        return scrollView.documentView!.frame.height + clip.contentInsets.bottom - clip.bounds.maxY
    }

    // MARK: Tests

    @Test func olderPagesComeInWithoutMovingTheText() async throws {
        #expect(model.openChat?.messages.count == 50) // opening a chat reads one page
        #expect(distanceFromBottom < 2)
        let commits = Commits(of: scrollView)
        defer { commits.stop() }
        var old = picture(), pages = 0
        for _ in 0..<100 where scrollView.contentView.bounds.minY > 0 {
            let loaded = model.openChat?.messages.count, before = scrollView.contentView.bounds.minY, oldState = state
            scroll(by: 160)
            try await settle(30)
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
        model.selection = nil
        await model.store?.settle()
        model.selection = "a"
        await model.store?.settle()
        try await settle()
        for _ in 0..<150 where model.openChat?.messages.count == 50 {
            let old = picture()
            scroll(by: 100)
            try await settle(30)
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
            model.selection = nil
            try await settle(20)
            model.selection = "a"
            await model.store?.settle()
            try await settle(60)
            let commits = Commits(of: scrollView)
            for step in 0..<400 where scrollView.contentView.bounds.minY > 0 {
                scroll(by: Int32(40 + round * 7))
                try await settle(4 + (round + step) % 5)
            }
            commits.stop()
            #expect(commits.pages.count == 3)
            #expect(commits.pages.allSatisfy { $0.isInPlace }, "\(commits.pages)")
        }
    }

    @Test func aMessageMovesTheTextOnlyForAPersonAtTheBottom() async throws {
        try arrive("one")
        try await settle()
        #expect(distanceFromBottom < 2)

        scroll(by: 900)
        try await settle()
        var old = picture()
        try arrive("two")
        try await settle()
        #expect(model.openChat?.messages.last?.id == "two")
        #expect(shift(from: old, to: picture()) == 0)

        // The same after an older page has been put in place.
        while model.openChat?.messages.count ?? 0 < 100 {
            scroll(by: 200)
            try await settle(30)
        }
        try await settle()
        old = picture()
        try arrive("three")
        try await settle()
        #expect(shift(from: old, to: picture()) == 0)

        try arrive("own", from: "me")
        try await settle()
        #expect(distanceFromBottom < 2)
    }
}

/// The height and the offset of a scroll view each time the run loop has sent what it drew to
/// the screen: what a person can see, without the layout steps in between.
@MainActor
private final class Commits {
    private(set) var seen: [(height: CGFloat, offset: CGFloat)] = []
    private var observer: CFRunLoopObserver?

    init(of view: NSScrollView) {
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

    func stop() {
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
    }
}
