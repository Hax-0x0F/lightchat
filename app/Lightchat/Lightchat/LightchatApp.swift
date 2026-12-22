import AppKit
import SwiftUI

@main
struct LightchatApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some Scene {
        Window("Lightchat", id: AppModel.mainWindowID) {
            MainView()
                .environment(model)
                .frame(minWidth: 640, minHeight: 420)
                .onAppear { appDelegate.model = model }
        }
        .defaultSize(width: 960, height: 640)

        // One window for the full photo: another click shows the next photo in it (HIG, Windows:
        // do not open windows excessively).
        Window("Photo", id: AppModel.photoWindowID) {
            PhotoView { dismissWindow(id: AppModel.photoWindowID) }
                .environment(model)
        }
        .defaultSize(width: 900, height: 700)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

/// Keeps Lightchat running when its window closes (ADR 0003), and brings the
/// window back when the Dock icon is clicked.
final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?

    func applicationDidBecomeActive(_ notification: Notification) {
        model?.readSelection()
    }

    /// Quits once everything that has arrived is saved, or after three seconds: a session that
    /// does not stop or a store that hangs must not keep the app open.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        let saved = Task { await model.prepareToQuit() }
        let timeout = Task { try? await Task.sleep(for: .seconds(3)) }
        Task {
            await saved.value
            timeout.cancel()
        }
        Task {
            await timeout.value
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // The photo window may be the only one left.
        if !hasVisibleWindows || model?.mainWindow?.isVisible != true { model?.showMainWindow() }
        return true
    }
}
