import SwiftUI

/// The sheet that asks for the encrypted chats PIN (HIG, Sheets: a task that
/// needs a decision before the person goes on, with a default button and a way
/// out; Text fields: a secure field for a secret, so the digits never show).
///
/// The PIN lives only in this view's `pin` state. It goes to the model once on
/// Restore and the field is cleared in the same step. Core sends it to Meta and
/// never retries it, so after a wrong PIN the field is empty and the person
/// types the next one on purpose.
struct HistoryPINSheet: View {
    @Environment(AppModel.self) private var model
    @State private var pin = ""
    @FocusState private var focused: Bool

    static let length = 6

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.shield")
                .font(.system(size: 40))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            switch model.history {
            case nil, .needsPIN, .wrongPIN:
                form
            case .restoring, .restored:
                progress
            case .pinLimit, .unavailable, .failed:
                outcome(model.history ?? .failed)
            }
        }
        .padding(28)
        .frame(width: 380)
        .onDisappear { pin = "" }
    }

    // MARK: Asking

    private var form: some View {
        VStack(spacing: 16) {
            Text("Encrypted chats PIN")
                .font(.title2.bold())
            Text("Enter the six-digit PIN you set in Messenger for encrypted chats. Lightchat can then show messages sent before it was added to your account. It sends the PIN to Meta once and does not keep it.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("PIN", text: $pin)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.center)
                .frame(width: 140)
                .focused($focused)
                .onSubmit(restore)
                .onChange(of: pin) { _, new in
                    // Digits only, at most six: a paste of "123 456" works.
                    let digits = String(new.filter { ("0"..."9").contains($0) }.prefix(Self.length))
                    if digits != new { pin = digits }
                }
                .accessibilityLabel("Encrypted chats PIN")
                .onAppear { focused = true }
            if case .wrongPIN(let attempts) = model.history {
                wrongPINText(attempts)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Not Now") { model.skipPIN() }
                    .keyboardShortcut(.cancelAction)
                Button("Restore", action: restore)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(pin.count != Self.length)
            }
            .controlSize(.large)
        }
    }

    private func wrongPINText(_ attempts: Int?) -> Text {
        if let attempts {
            Text("Wrong PIN. \(attempts) attempts left.")
        } else {
            Text("Wrong PIN. Meta limits the number of attempts.")
        }
    }

    private func restore() {
        guard pin.count == Self.length else { return }
        let entered = pin
        pin = ""
        model.restoreHistory(pin: entered)
    }

    // MARK: Waiting and outcomes

    private var progress: some View {
        VStack(spacing: 16) {
            Text("Encrypted chats PIN")
                .font(.title2.bold())
            ProgressView("Restoring messages…")
            Button("Close") { model.closePINSheet() }
                .keyboardShortcut(.cancelAction)
                .controlSize(.large)
        }
    }

    private func outcome(_ history: HistoryRestore) -> some View {
        VStack(spacing: 16) {
            Text(title(history))
                .font(.title2.bold())
            Text(detail(history))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("OK") { model.closePINSheet() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
    }

    private func title(_ history: HistoryRestore) -> LocalizedStringKey {
        switch history {
        case .pinLimit: "No attempts left"
        case .unavailable: "Older messages are not available"
        default: "Restoring failed"
        }
    }

    private func detail(_ history: HistoryRestore) -> LocalizedStringKey {
        switch history {
        case .pinLimit:
            "Meta accepts no more attempts, so Lightchat cannot restore older encrypted messages now."
        case .unavailable:
            "This account has no PIN backup for encrypted chats, or Meta does not offer it to Lightchat. Messages sent before Lightchat was added stay hidden."
        default:
            "Something went wrong while restoring older messages. Lightchat does not try the PIN again on its own."
        }
    }
}
