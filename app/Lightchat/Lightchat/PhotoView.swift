import AppKit
import LightStore
import SwiftUI
import UniformTypeIdentifiers

/// The full photo in the photo window. It is downloaded when the window opens and only ever held
/// here, so it is gone from memory with the window and never on disk, unless the person saves it.
@Observable
final class OpenPhoto {
    enum Phase {
        case loading
        case shown(CGImage)
        case problem(PhotoProblem)
    }

    let id: PhotoID
    let timestamp: Date
    private(set) var phase = Phase.loading
    /// The thumbnail, shown until the photo is there.
    let small: CGImage?
    /// The file as Meta sent it: what Copy and Save As hand over.
    private(set) var file: (data: Data, type: UTType)?
    private let name: String?
    private let photos: Photos

    init(_ id: PhotoID, timestamp: Date, name: String?, photos: Photos) {
        self.id = id
        self.timestamp = timestamp
        self.name = name
        self.photos = photos
        small = photos.cachedPicture(id)
    }

    /// Decodes no more pixels than the screen has.
    func load(side: Int) async {
        phase = .loading
        do throws(PhotoProblem) {
            let data = try await photos.full(id)
            guard !Task.isCancelled else { return }
            guard let picture = await PhotoScaler.picture(data, side: side), let type = PhotoScaler.type(of: data) else { throw .failed }
            file = (data, type)
            phase = .shown(picture)
        } catch {
            guard !Task.isCancelled else { return }
            phase = .problem(error)
        }
    }

    /// The name for Save As: the one Meta gave, or the day and time of the message.
    var fileName: String {
        if let name, !name.isEmpty { return (name as NSString).deletingPathExtension }
        let time = timestamp.formatted(.verbatim(
            "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits)",
            timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        return String(localized: "Photo \(time)")
    }

    func copy(to pasteboard: NSPasteboard = .general) {
        guard let file else { return }
        pasteboard.clearContents()
        pasteboard.setData(file.data, forType: NSPasteboard.PasteboardType(file.type.identifier))
    }

    /// Asks where to save the file. The panel is also what gives the sandboxed app the right to
    /// write there (ENABLE_USER_SELECTED_FILES = readwrite in the project).
    func save(from window: NSWindow?) async throws {
        guard let file else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileName
        panel.allowedContentTypes = [file.type]
        let answer = if let window { await panel.beginSheetModal(for: window) } else { await panel.begin() }
        guard answer == .OK, let url = panel.url else { return }
        try file.data.write(to: url)
    }
}

/// The photo window: the photo, Copy and Save As. Escape closes it.
struct PhotoView: View {
    @Environment(AppModel.self) private var model
    /// Closes the window.
    let close: () -> Void
    @State private var window: NSWindow?
    @State private var saveFailed = false

    var body: some View {
        let photo = model.openPhoto
        ZStack {
            // Escape is the shortcut of a button that nobody sees.
            Button("Close") { close() }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
            if let photo { content(photo) }
        }
        .frame(minWidth: 360, maxWidth: .infinity, minHeight: 280, maxHeight: .infinity)
        .navigationSubtitle(photo.map { Text($0.timestamp, format: .dateTime) } ?? Text(""))
        .toolbar {
            Button("Copy", systemImage: "document.on.document") { photo?.copy() }
                .keyboardShortcut("c")
                .disabled(photo?.file == nil)
            Button("Save As…", systemImage: "square.and.arrow.down") { save() }
                .keyboardShortcut("s")
                .disabled(photo?.file == nil)
        }
        .background(WindowReader { window = $0 })
        .task(id: photo.map { ObjectIdentifier($0) }) {
            guard let photo else { return close() } // signed out
            await photo.load(side: Self.screenSide)
        }
        .onDisappear { model.closePhoto() }
        .alert("The photo was not saved.", isPresented: $saveFailed) {}
    }

    @ViewBuilder private func content(_ photo: OpenPhoto) -> some View {
        switch photo.phase {
        case .shown(let picture):
            image(picture)
                .contextMenu {
                    Button("Copy") { photo.copy() }
                    Button("Save As…") { save() }
                }
        case .loading:
            if let small = photo.small { image(small) }
            ProgressView()
        case .problem(let problem):
            VStack(spacing: 12) {
                Image(systemName: "photo.badge.exclamationmark").font(.largeTitle)
                Text(problem == .failed ? LocalizedStringResource("The photo could not be loaded.") : problem.message)
                if problem == .failed {
                    Button("Try Again") { Task { await photo.load(side: Self.screenSide) } }
                }
            }
            .foregroundStyle(.secondary)
        }
    }

    private func image(_ picture: CGImage) -> some View {
        Image(picture, scale: 1, label: Text("Photo"))
            .resizable()
            .interpolation(.high)
            .scaledToFit()
    }

    private func save() {
        Task {
            do { try await model.openPhoto?.save(from: window) } catch { saveFailed = true }
        }
    }

    /// The long side of the screen in pixels.
    private static var screenSide: Int {
        guard let screen = NSScreen.main else { return 2560 }
        return Int(max(screen.frame.width, screen.frame.height) * screen.backingScaleFactor)
    }
}
