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

    /// The brightness of the transcript in eight bands, for each point of height.
    private func picture() -> [[Int]] {
        let view = scrollView
        view.window?.displayIfNeeded()
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = bitmap.pixelsHigh / Int(view.bounds.height)
        let bytes = bitmap.bitmapData!, step = bitmap.bitsPerPixel / 8
        let left = 20 * scale, band = (bitmap.pixelsWide - 50 * scale) / 8 // without the scroller
        return (0..<Int(view.bounds.height)).map { y in
            let line = bytes + y * scale * bitmap.bytesPerRow
            return (0..<8).map { index in
                var sum = 0
                for x in stride(from: left + index * band, to: left + (index + 1) * band, by: 3) { sum += Int(line[x * step + 1]) }
                return sum * 3 / band
            }
        }
    }

    /// How many points the content moved down between two pictures; nil when nothing matches.
    private func shift(from old: [[Int]], to new: [[Int]], within range: ClosedRange<Int> = -130...260) -> Int? {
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
        var old = picture()
        var pages = 0
        for _ in 0..<100 where scrollView.contentView.bounds.minY > 0 {
            let loaded = model.openChat?.messages.count, before = scrollView.contentView.bounds.minY
            scroll(by: 160)
            try await settle(30)
            let new = picture()
            let grew = model.openChat?.messages.count != loaded
            if grew { pages += 1 }
            if before >= 160 {
                let moved = try #require(shift(from: old, to: new), "the text is somewhere else")
                #expect(abs(moved - 160) <= 2, "page came in: \(grew)")
            }
            old = new
        }
        #expect(pages == 3)
        #expect(model.openChat?.messages.map(\.id) == (1...170).map(String.init))
        #expect(scrollView.contentView.bounds.minY <= 0)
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
