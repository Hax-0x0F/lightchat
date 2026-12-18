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
    let messages: [Message]
    @State private var position = ScrollPosition()

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(messages) { message in
                    Bubble(message: message, own: model.isOwn(message))
                }
            }
            .padding()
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
