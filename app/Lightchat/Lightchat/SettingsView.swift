import SwiftUI

/// The Settings window (Command-Comma; HIG: settings).
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmingSignOut = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Encrypted chats PIN", value: historyStatus)
                Button("Enter PIN…") { model.askForPIN() }
                    .disabled(!model.canEnterPIN)
            } header: {
                Text("Encrypted Chats")
            } footer: {
                Text("The PIN you set in Messenger lets Lightchat show encrypted messages sent before it was added to your account.")
            }
            Section("Account") {
                LabeledContent("Signed in as", value: model.accountName ?? String(localized: "Not signed in"))
                Button("Sign Out…", role: .destructive) { confirmingSignOut = true }
                    .disabled(model.needsSignIn)
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize()
        .confirmationDialog("Sign out of Facebook?", isPresented: $confirmingSignOut) {
            Button("Sign Out", role: .destructive) { model.signOut() }
        } message: {
            Text("Lightchat forgets the session on this Mac. Its encryption device stays on your account until you remove it in Facebook’s settings.")
        }
    }

    private var historyStatus: String {
        switch model.history {
        case nil: String(localized: "Not asked yet")
        case .needsPIN: String(localized: "Not entered")
        case .wrongPIN: String(localized: "Wrong PIN")
        case .restoring: String(localized: "Restoring…")
        case .restored: String(localized: "Restored")
        case .pinLimit: String(localized: "No attempts left")
        case .unavailable: String(localized: "Not available")
        case .failed: String(localized: "Restoring failed")
        }
    }
}
