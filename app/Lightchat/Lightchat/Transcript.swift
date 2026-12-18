import LightCore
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
struct Transcript: View {
    @Environment(AppModel.self) private var model
    let chat: Chat
    let messages: [Message]
    @State private var position = ScrollPosition()

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(entries) { entry in
                    VStack(spacing: 0) {
                        if let header = entry.header {
                            TimeHeader(date: entry.message.timestamp, withDay: header == .dayAndTime)
                        }
                        Bubble(message: entry.message, own: entry.own, sender: entry.showsSender && chat.kind == .group ? senderName(entry.message) : nil)
                            .padding(.top, entry.startsRun ? 8 : 2)
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .scrollPosition($position)
        .onAppear { position.scrollTo(edge: .bottom) }
        .onScrollGeometryChange(for: Extent.self) { geometry in
            Extent(content: geometry.contentSize.height,
                   viewport: geometry.containerSize.height,
                   gap: geometry.contentSize.height + geometry.contentInsets.bottom - geometry.visibleRect.maxY)
        } action: { old, new in
            let resized = old.content != new.content || old.viewport != new.viewport
            if resized, old.atBottom, !new.atBottom {
                position.scrollTo(edge: .bottom)
            }
        }
        // Your own message always comes into view, also after you scrolled up.
        .onChange(of: messages.last?.id) {
            if let last = messages.last, model.isOwn(last) {
                position.scrollTo(edge: .bottom)
            }
        }
    }

    /// More than this between two messages starts a new time row.
    private static let timeGap: TimeInterval = 15 * 60

    /// The sender's name above the first bubble of a run in a group chat (HIG,
    /// Messaging: show who wrote it when more than two people talk). Nil when the
    /// core knows no name.
    private func senderName(_ message: Message) -> String? {
        let name = chat.participants.first { $0.id == message.senderID }?.name
        return name?.isEmpty == false ? name : nil
    }

    private var entries: [Entry] {
        let calendar = Calendar.current
        var previous: Message?
        return messages.map { message in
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

    /// What the scroll view reports: the content height, the viewport height and
    /// the distance from the bottom of the visible area to the end of the content.
    /// The visible area runs under the bars, so the bottom inset (composer) is
    /// part of the content here.
    private struct Extent: Equatable {
        var content: CGFloat
        var viewport: CGFloat
        var gap: CGFloat

        /// Within a point or two of the end, so rounding does not count as scrolled up.
        var atBottom: Bool { gap <= 2 }
    }
}
