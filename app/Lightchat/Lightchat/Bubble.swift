import LightStore
import SwiftUI

/// One message. Your own messages trail in the accent colour, those of others
/// lead in a neutral fill (HIG, Color: use the system accent, and do not rely on
/// colour alone, so VoiceOver also hears who sent it). The time is not shown
/// here: `Transcript` puts a time row between messages that are far apart, and
/// the full time is a tooltip.
struct Bubble: View {
    let message: Message
    let own: Bool
    /// The sender's name above the bubble in a group chat. The core delivers
    /// participant names with #19; until then it stays nil and nothing shows.
    var sender: String?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: own ? .trailing : .leading, spacing: 2) {
            if let sender, !own {
                Text(sender)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
            }
            Text(text)
                .textSelection(.enabled)
                .italic(message.undecryptable || message.text.isEmpty)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(fill, in: .rect(cornerRadius: 16))
                .foregroundStyle(own ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .help(Text(message.timestamp, format: .dateTime))
        }
        .frame(maxWidth: 480, alignment: own ? .trailing : .leading)
        // A gap on the far side keeps long messages from reaching it, so the side
        // alone tells own from other (HIG, Accessibility: not by colour alone).
        .padding(own ? .leading : .trailing, 60)
        .frame(maxWidth: .infinity, alignment: own ? .trailing : .leading)
        .accessibilityElement(children: .combine)
        .accessibilityValue(own ? Text("Sent by you") : Text(""))
    }

    private var fill: AnyShapeStyle {
        // The system accent is lighter in dark mode; a little black keeps white text
        // above 4.5:1 (HIG, Accessibility). Still the user's accent, not a custom colour.
        own ? AnyShapeStyle(Color.accentColor.mix(with: .black, by: scheme == .dark ? 0.2 : 0))
            : AnyShapeStyle(.fill.secondary)
    }

    private var text: String {
        if message.undecryptable { return String(localized: "This message could not be decrypted.") }
        if message.text.isEmpty { return String(localized: "Attachment or other content") }
        return message.text
    }
}
