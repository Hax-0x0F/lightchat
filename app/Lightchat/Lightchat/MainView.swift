import LightStore
import SwiftUI

/// The main window: the chat list in a sidebar and the selected chat beside it
/// (HIG: sidebars, split views).
struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            ChatList(selection: $model.selection)
                .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 400)
        } detail: {
            if let chat = model.chat(model.selection) {
                ChatView(chat: chat)
            } else if model.needsSignIn {
                // Nothing to choose yet; the sign-in sheet covers the window.
                Color.clear
            } else {
                ContentUnavailableView("No Chat Selected", systemImage: "bubble.left.and.bubble.right",
                                       description: Text("Choose a chat in the sidebar."))
            }
        }
        .navigationSubtitle(subtitle)
        .sheet(isPresented: .constant(model.needsSignIn)) {
            SignInView()
                .interactiveDismissDisabled()
        }
        // The encrypted chats PIN sheet. Settings and the history events set the
        // flag; the sheet sits on the main window, which Settings brings forward.
        .sheet(isPresented: $model.isPINSheetPresented) {
            HistoryPINSheet()
        }
        .onAppear { model.remember(openWindow) }
        .onDisappear { model.photos.emptyCache() }
        .background(WindowReader { model.mainWindow = $0 })
        // A window opened again or brought back from the Dock shows the
        // selected chat without the app becoming active.
        .onChange(of: appearsActive) {
            if appearsActive { model.readSelection() }
        }
    }

    /// The connection status wins over the participant count: a problem must stay visible.
    private var subtitle: String {
        statusText.isEmpty ? model.chat(model.selection)?.participantSubtitle ?? "" : statusText
    }

    private var statusText: String {
        switch model.phase {
        case .signedOut: ""
        case .connecting: String(localized: "Connecting…")
        case .online: ""
        case .offline(let reason): reason
        }
    }
}

/// Hands over the window its view is in; SwiftUI does not name it.
struct WindowReader: NSViewRepresentable {
    let found: (NSWindow) -> Void

    final class Probe: NSView {
        var found: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { found?(window) }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.found = found
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {}
}
