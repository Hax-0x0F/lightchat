import AppKit
import LightStore
import SwiftUI

/// A chat's messages in a scroll view that follows the newest message.
///
/// `.defaultScrollAnchor(.bottom)` is not used: with it the view jumped to the
/// bottom when a message arrived while the view was scrolled up, also with the
/// `.initialOffset` role (checked in the running app). Instead the view scrolls to
/// the bottom when it appears, and follows the bottom itself: when it was at the
/// bottom and its content or its height changes (a new message, rows settling
/// to their real height, a resized window), it scrolls back to the bottom. A
/// user who scrolled up is left where they are. The owner of this view gives it
/// `.id(chat.id)`, so each chat gets a fresh scroll view at the bottom.
///
/// Near the top it asks for the next older page. SwiftUI keeps the offset when rows come
/// in above, which would move the text. The height of lazy rows is only an estimate, so
/// adding the growth to the offset missed by up to 70 pt. A `ScrollPosition` that names a
/// row kept moving the view when messages arrived later. So a row that is in view is
/// scrolled, once, to the place it already has. SwiftUI puts such a scroll off to the next
/// layout, and scrolling by the person in between cancels it, which left the text a page
/// away. So older messages stay hidden until `showOlder` shows them, scrolls and lays out
/// in one go, with no event in between (`TranscriptTests`).
struct Transcript: View {
    @Environment(AppModel.self) private var model
    let chat: Chat
    let messages: [Message]
    @State private var position = ScrollPosition()
    @State private var layout = Layout()
    /// The first message on show. What comes before it has just come in.
    @State private var firstShown: Message.ID?

    var body: some View {
        ScrollViewReader { proxy in
            transcript
                .onChange(of: messages.first?.id, initial: true) { old, new in
                    if firstShown == nil || old == new {
                        firstShown = new
                    } else {
                        Task { showOlder(proxy) } // a layout cannot be asked for during an update
                    }
                }
        }
    }

    private var transcript: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(entries) { entry in
                    VStack(spacing: 0) {
                        if let header = entry.header {
                            TimeHeader(date: entry.message.timestamp, withDay: header == .dayAndTime)
                        }
                        Bubble(message: entry.message, own: entry.own, senderName: senderName(entry.message),
                               showsSender: entry.showsSender && chat.kind == .group)
                            .padding(.top, entry.startsRun ? 8 : 2)
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { layout.rows[entry.id] = $0 }
                    .onDisappear { layout.rows[entry.id] = nil }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .background(ViewReader { layout.view = $0 })
        .scrollPosition($position)
        .onAppear { position.scrollTo(edge: .bottom) }
        .onScrollGeometryChange(for: Extent.self) { geometry in
            Extent(content: geometry.contentSize.height,
                   viewport: geometry.containerSize.height,
                   top: geometry.visibleRect.minY,
                   gap: geometry.contentSize.height + geometry.contentInsets.bottom - geometry.visibleRect.maxY)
        } action: { old, new in
            let resized = old.content != new.content || old.viewport != new.viewport
            if resized, old.atBottom, !new.atBottom {
                position.scrollTo(edge: .bottom)
            }
            layout.viewport = new.viewport
            layout.top = new.top
            if new.atBottom { layout.placed = messages.first?.id }
            readOlderNearTop()
        }
        // Your own message always comes into view, also after you scrolled up.
        .onChange(of: messages.last?.id) {
            if let last = messages.last, model.isOwn(last) {
                Task { // in one go, as in `showOlder`: a scroll event on its way would cancel it
                    position.scrollTo(edge: .bottom)
                    layout.layOut()
                }
            }
        }
    }

    /// Asks for the next older page a screen ahead, so that it is there before the person
    /// gets to it.
    private func readOlderNearTop() {
        if let first = messages.first?.id, layout.placed == first, layout.top < layout.viewport { model.readOlder() }
    }

    /// Shows the messages that came in above and keeps the row nearest to the middle of the
    /// view where it is. Nothing here suspends, so no scroll event gets in between.
    private func showOlder(_ proxy: ScrollViewProxy) {
        let height = layout.viewport
        func distance(_ frame: CGRect) -> CGFloat { abs(frame.midY - height / 2) }
        // A row that is in view as a whole, or a long message that fills the view.
        let anchor = layout.rows.filter { row, frame in
            frame.height < height ? frame.minY >= 0 && frame.maxY <= height : frame.minY < 0 && frame.maxY > height
        }.min { distance($0.value) < distance($1.value) }
        firstShown = messages.first?.id
        layout.layOut() // the scroll needs the new rows to be there
        if let (id, frame) = anchor {
            // An anchor names a share of the row that comes to the same share of the view.
            proxy.scrollTo(id, anchor: UnitPoint(x: 0, y: frame.minY / (height - frame.height)))
        }
        layout.layOut()
        layout.placed = messages.first?.id
        readOlderNearTop() // a short page may not fill the screen above
    }

    /// Where things are on screen. A class, so that scrolling does not redraw the view.
    private final class Layout {
        /// The frames of the built rows, from the top of the visible area.
        var rows: [Message.ID: CGRect] = [:]
        /// A view of the transcript, to reach its window.
        weak var view: NSView?
        var viewport: CGFloat = 0
        var top: CGFloat = 0
        /// The first message at the time the view last was where the person sees it. It is not
        /// there yet when it appears and when an older page has just come in: then it reports the
        /// new rows as visible, which must not read another page.
        var placed: Message.ID?

        /// Carries out now what SwiftUI would do at the next layout.
        func layOut() {
            view?.window?.contentView?.layoutSubtreeIfNeeded()
        }
    }

    /// More than this between two messages starts a new time row.
    private static let timeGap: TimeInterval = 15 * 60

    /// The sender's name, which stands above the first bubble of a run in a group chat (HIG,
    /// Messaging: show who wrote it when more than two people talk). Nil when the
    /// core knows no name.
    private func senderName(_ message: Message) -> String? {
        let name = chat.participants.first { $0.id == message.senderID }?.name
        return name?.isEmpty == false ? name : nil
    }

    /// The messages without those that have come in above and are not shown yet.
    private var shown: ArraySlice<Message> {
        messages[(messages.firstIndex { $0.id == firstShown } ?? 0)...]
    }

    private var entries: [Entry] {
        let calendar = Calendar.current
        var previous: Message?
        return shown.map { message in
            defer { previous = message }
            let own = model.isOwn(message)
            guard let previous else { return Entry(message: message, own: own, header: .dayAndTime, sameSender: false) }
            let header: Entry.Header? =
                !calendar.isDate(previous.timestamp, inSameDayAs: message.timestamp) ? .dayAndTime
                : message.timestamp.timeIntervalSince(previous.timestamp) > Self.timeGap ? .time
                : nil
            return Entry(message: message, own: own, header: header, sameSender: previous.senderID == message.senderID)
        }
    }

    /// A message with what the transcript puts before it.
    private struct Entry: Identifiable {
        enum Header { case time, dayAndTime }
        let message: Message
        let own: Bool
        let header: Header?
        let sameSender: Bool
        /// The first message of a run: after a time row or from another sender.
        var startsRun: Bool { header != nil || !sameSender }
        var showsSender: Bool { startsRun && !own }
        var id: String { message.id }
    }

    /// What the scroll view reports: the content height, the viewport height, the offset
    /// of the visible area from the top and the distance from the bottom of the visible area to the end of the content.
    /// The visible area runs under the bars, so the bottom inset (composer) is
    /// part of the content here.
    private struct Extent: Equatable {
        var content: CGFloat
        var viewport: CGFloat
        var top: CGFloat
        var gap: CGFloat

        /// Within a point or two of the end, so rounding does not count as scrolled up.
        var atBottom: Bool { gap <= 2 }
    }
}

/// Hands over an AppKit view that lies behind the view it is the background of.
private struct ViewReader: NSViewRepresentable {
    let found: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        found(view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
