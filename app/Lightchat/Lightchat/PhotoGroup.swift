import LightStore
import SwiftUI

/// A photo and its place among the attachments of its message.
struct PhotoPlace: Identifiable {
    let position: Int
    let attachment: StoredAttachment
    var id: Int { position }
}

/// The photos of one message: a single one at its own proportions, several as rows of cells that
/// show the middle of each. All of it is laid out from the sizes in the store, before any picture
/// is there, so a picture that arrives moves nothing.
struct PhotoGroup: View {
    let message: Message
    let photos: [PhotoPlace]
    let own: Bool
    let senderName: String?

    /// The width of a group, and the longest side of a single photo.
    static let side: CGFloat = 320
    private static let gap: CGFloat = 2

    var body: some View {
        Group {
            if photos.count == 1 {
                let size = Self.size(of: photos[0].attachment)
                cell(0)
                    .aspectRatio(size, contentMode: .fit)
                    .frame(maxWidth: size.width)
            } else {
                VStack(spacing: Self.gap) {
                    ForEach(rows, id: \.lowerBound) { row in
                        HStack(spacing: Self.gap) {
                            ForEach(row, id: \.self) { cell($0) }
                        }
                        .aspectRatio(CGFloat(columns), contentMode: .fit)
                    }
                }
                .frame(maxWidth: Self.side)
            }
        }
        .clipShape(.rect(cornerRadius: 14))
    }

    private var columns: Int { photos.count <= 4 ? 2 : 3 }

    private var rows: [Range<Int>] {
        stride(from: 0, to: photos.count, by: columns).map { $0..<min($0 + columns, photos.count) }
    }

    private func cell(_ index: Int) -> some View {
        PhotoCell(id: PhotoID(chatID: message.chatID, messageID: message.id, position: photos[index].position),
                  message: message, name: photos[index].attachment.name, label: label(index))
    }

    /// What VoiceOver says: that it is a photo, from whom, and its caption.
    private func label(_ index: Int) -> String {
        let number = index + 1, count = photos.count
        let photo = switch (own, senderName) {
        case (true, _): count == 1 ? String(localized: "Your photo") : String(localized: "Your photo \(number) of \(count)")
        case (false, let name?):
            count == 1 ? String(localized: "Photo from \(name)") : String(localized: "Photo \(number) of \(count) from \(name)")
        case (false, nil): count == 1 ? String(localized: "Photo") : String(localized: "Photo \(number) of \(count)")
        }
        return index == 0 && !message.text.isEmpty ? String(localized: "\(photo): \(message.text)") : photo
    }

    /// The size of a single photo on screen: its own proportions, within `side` and not much
    /// larger than its pixels. A very long or wide one shows its middle.
    static func size(of attachment: StoredAttachment) -> CGSize {
        guard let width = attachment.width, let height = attachment.height, width > 0, height > 0 else {
            return CGSize(width: side, height: side * 3 / 4)
        }
        let ratio = min(max(CGFloat(width) / CGFloat(height), 1 / 3), 3)
        let long = min(max(CGFloat(max(width, height)), 160), side)
        return ratio >= 1 ? CGSize(width: long, height: (long / ratio).rounded()) : CGSize(width: (long * ratio).rounded(), height: long)
    }
}

/// One photo of the transcript, or what is in its place while there is none. It takes the space it
/// is given. A click opens the full photo, or tries again when it failed.
private struct PhotoCell: View {
    @Environment(AppModel.self) private var model
    let id: PhotoID
    let message: Message
    let name: String?
    let label: String
    /// Held only on screen: a lazy stack keeps the state of rows that have left it.
    @State private var photo: Photo?

    var body: some View {
        Button(action: act) {
            Rectangle()
                .fill(.fill.tertiary)
                .overlay { content }
                .clipped()
                .contentShape(.rect)
        }
        .buttonStyle(PhotoButtonStyle())
        .disabled(!canAct)
        .onAppear { if photo == nil { photo = model.photos.show(id) } }
        .onDisappear {
            if let photo { model.photos.hide(photo) }
            photo = nil
        }
        .accessibilityLabel(Text(label))
        .accessibilityValue(status.map { Text($0) } ?? Text(""))
    }

    @ViewBuilder private var content: some View {
        switch photo?.phase {
        case .shown(let picture):
            Image(decorative: picture, scale: 1)
                .resizable()
                .interpolation(.medium)
                .scaledToFill()
        case .downloading:
            ProgressView().controlSize(.small)
        case .problem(let problem):
            PhotoProblemLabel(problem: problem)
        case .waiting, nil:
            EmptyView()
        }
    }

    private var canAct: Bool {
        switch photo?.phase {
        case .shown, .problem(.failed), .problem(.tooLarge): true
        case .waiting, .downloading, .problem(.gone), nil: false
        }
    }

    private var status: LocalizedStringResource? {
        switch photo?.phase {
        case .downloading: "Loading…"
        case .problem(let problem): problem.message
        case .shown, .waiting, nil: nil
        }
    }

    private func act() {
        guard let photo else { return }
        switch photo.phase {
        case .shown: model.open(photo, of: message, name: name)
        case .problem: model.photos.retry(photo)
        case .waiting, .downloading: break
        }
    }
}

/// The plain style would dim what a disabled button says, such as that a photo is gone.
private struct PhotoButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.8 : 1)
    }
}

/// Why there is no picture. In a cell too small for the words only the icon shows; the words are
/// then in the tooltip and in what VoiceOver says.
struct PhotoProblemLabel: View {
    let problem: PhotoProblem

    var body: some View {
        ViewThatFits {
            VStack(spacing: 4) {
                Image(systemName: problem.symbol).font(.title2)
                Text(problem.message)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .frame(minWidth: 90)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Image(systemName: problem.symbol).font(.title2)
        }
        .foregroundStyle(.secondary)
        .padding(8)
        .help(Text(problem.message))
    }
}

extension PhotoProblem {
    var message: LocalizedStringResource {
        switch self {
        case .gone: "Photo no longer available"
        case .tooLarge: "Photo too large to show"
        case .failed: "Not loaded. Click to try again."
        }
    }

    var symbol: String {
        switch self {
        case .gone, .tooLarge: "photo.badge.exclamationmark"
        case .failed: "arrow.clockwise"
        }
    }
}
