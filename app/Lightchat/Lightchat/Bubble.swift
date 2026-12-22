import LightCore
import LightStore
import SwiftUI

/// One message: its photos, and its text in a bubble. Your own messages trail in the accent
/// colour, those of others lead in a neutral fill (HIG, Color: use the system accent, and do not
/// rely on colour alone, so VoiceOver also hears who sent it). The time is not shown
/// here: `Transcript` puts a time row between messages that are far apart, and
/// the full time is a tooltip.
struct Bubble: View {
    let message: Message
    let own: Bool
    /// Nil when the core knows no name.
    var senderName: String?
    /// Whether the name stands above the bubble.
    var showsSender = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let photos = message.attachments.enumerated().filter { $0.element.isPhoto }.map {
            PhotoPlace(position: $0.offset, attachment: $0.element)
        }
        VStack(alignment: own ? .trailing : .leading, spacing: 2) {
            if let senderName, showsSender {
                Text(senderName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
            }
            if !photos.isEmpty {
                PhotoGroup(message: message, photos: photos, own: own, senderName: senderName)
            }
            if photos.isEmpty || !message.text.isEmpty || !labels.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(labels, id: \.offset) { label in
                        Label { Text(label.element.label) } icon: { Image(systemName: label.element.symbol) }
                    }
                    if !text.isEmpty {
                        Text(text)
                            .textSelection(.enabled)
                            .italic(message.undecryptable || message.text.isEmpty)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(fill, in: .rect(cornerRadius: 16))
                .foregroundStyle(own ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .accessibilityElement(children: .combine)
                .accessibilityValue(own ? Text("Sent by you") : Text(""))
                // The photo says it, so that the two are read together (HIG, VoiceOver).
                .accessibilityHidden(!photos.isEmpty && labels.isEmpty)
            }
        }
        .help(Text(message.timestamp, format: .dateTime))
        .frame(maxWidth: 480, alignment: own ? .trailing : .leading)
        // A gap on the far side keeps long messages from reaching it, so the side
        // alone tells own from other (HIG, Accessibility: not by colour alone).
        .padding(own ? .leading : .trailing, 60)
        .frame(maxWidth: .infinity, alignment: own ? .trailing : .leading)
        .accessibilityElement(children: .contain)
    }

    /// Everything that is not a picture shows as its icon and name. A link without a title says
    /// nothing that the text does not.
    private var labels: [(offset: Int, element: StoredAttachment)] {
        message.attachments.enumerated().filter { _, attachment in
            !attachment.isPhoto && !(attachment.type == .link && attachment.name == nil && !message.text.isEmpty)
        }
    }

    private var fill: AnyShapeStyle {
        // The system accent is lighter in dark mode; a little black keeps white text
        // above 4.5:1 (HIG, Accessibility). Still the user's accent, not a custom colour.
        own ? AnyShapeStyle(Color.accentColor.mix(with: .black, by: scheme == .dark ? 0.2 : 0))
            : AnyShapeStyle(.fill.secondary)
    }

    private var text: String {
        if message.undecryptable { return String(localized: "This message could not be decrypted.") }
        if message.text.isEmpty, message.attachments.isEmpty { return String(localized: "Attachment or other content") }
        return message.text
    }
}

extension StoredAttachment {
    /// A file and a link by their own name, everything else by its kind.
    var label: String {
        if isViewOnce { return type == .video ? String(localized: "View-once video") : String(localized: "View-once photo") }
        if let name, !name.isEmpty, type == .file || type == .link { return name }
        return String(localized: type.name)
    }

    var symbol: String { isViewOnce ? "1.circle" : type.symbol }
}

extension AttachmentKind {
    var name: LocalizedStringResource {
        switch self {
        case .photo: "Photo"
        case .video: "Video"
        case .sticker: "Sticker"
        case .gif: "GIF"
        case .voice: "Voice Message"
        case .file: "File"
        case .link: "Link"
        case .other: "Attachment"
        }
    }

    var symbol: String {
        switch self {
        case .photo: "photo"
        case .video: "video"
        case .sticker: "face.smiling"
        case .gif: "photo.stack"
        case .voice: "waveform"
        case .file: "doc"
        case .link: "link"
        case .other: "paperclip"
        }
    }
}
