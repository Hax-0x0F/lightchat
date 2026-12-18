import SwiftUI
import WebKit

/// Signing in through Facebook's own page in a private web view (ADR 0005).
/// The web view keeps nothing after it closes; Lightchat reads the session
/// cookies once they exist and keeps them in the Keychain.
struct SignInView: View {
    @Environment(AppModel.self) private var model
    @State private var started = false

    var body: some View {
        VStack(spacing: 0) {
            if started {
                FacebookWebView { cookies in model.signIn(cookies: cookies) }
                    .frame(width: 480, height: 640)
            } else {
                VStack(spacing: 16) {
                    Image(systemName: "bubble.left.and.bubble.right.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text("Messenger, Lightly")
                        .font(.title2.bold())
                    Text("Lightchat shows your Messenger chats. Sign in with your Facebook account to continue; your password goes only to Facebook.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 340)
                    Button("Sign In with Facebook") { started = true }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                }
                .padding(32)
            }
        }
    }
}

struct FacebookWebView: NSViewRepresentable {
    static let requiredCookies: Set<String> = ["c_user", "xs", "datr"]
    let onSignedIn: ([String: String]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSignedIn: onSignedIn)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        // Facebook serves a reduced page to WebKit's default user agent.
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0 Safari/605.1.15"
        configuration.websiteDataStore.httpCookieStore.add(context.coordinator)
        webView.load(URLRequest(url: URL(string: "https://www.facebook.com/login.php")!))
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKHTTPCookieStoreObserver {
        private let onSignedIn: ([String: String]) -> Void
        private var done = false

        init(onSignedIn: @escaping ([String: String]) -> Void) {
            self.onSignedIn = onSignedIn
        }

        nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            Task { @MainActor in
                let cookies = await cookieStore.allCookies()
                let values = Dictionary(cookies.filter { $0.domain.hasSuffix("facebook.com") }.map { ($0.name, $0.value) },
                                        uniquingKeysWith: { first, _ in first })
                guard !self.done, FacebookWebView.requiredCookies.isSubset(of: values.keys) else { return }
                self.done = true
                self.onSignedIn(values)
            }
        }
    }
}
