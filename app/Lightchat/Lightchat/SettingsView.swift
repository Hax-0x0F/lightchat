import SwiftUI

/// The Settings window (Command-Comma; HIG: settings).
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmingSignOut = false

    var body: some View {
        Form {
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
}
