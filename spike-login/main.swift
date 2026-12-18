// spike-login opens Facebook's login page in a window, waits until the session
// cookies exist, and writes them to cookies.json for the Go spike. The web
// view uses a private, non-persistent store: nothing is shared with Safari or
// kept by WebKit after the window closes. Cookie values are never printed.

import AppKit
import WebKit

let required: Set<String> = ["c_user", "xs", "datr"]
let directory = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("lightchat-spike", isDirectory: true)

final class Controller: NSObject, NSWindowDelegate {
    let window: NSWindow
    let webView: WKWebView
    var timer: Timer?

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: config)
        // Facebook serves a reduced page to WebKit's default user agent.
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0 Safari/605.1.15"
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 680),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Log in to Facebook (lightchat spike)"
        window.contentView = webView
        window.delegate = self
        window.center()
    }

    func start() {
        webView.load(URLRequest(url: URL(string: "https://www.facebook.com/login.php")!))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.check() }
    }

    func check() {
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
            let facebook = cookies.filter { $0.domain.hasSuffix("facebook.com") }
            let values = Dictionary(facebook.map { ($0.name, $0.value) }, uniquingKeysWith: { first, _ in first })
            guard required.isSubset(of: values.keys) else { return }
            self.timer?.invalidate()
            do {
                try self.save(values)
                print("Saved session cookies (\(values.count) names) to \(directory.path)/cookies.json")
                exit(0)
            } catch {
                print("Could not save cookies: \(error)")
                exit(1)
            }
        }
    }

    func save(_ values: [String: String]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
        let path = directory.appendingPathComponent("cookies.json").path
        let temp = path + ".tmp"
        // Create the file 0600 before any byte is written to it.
        let fd = open(temp, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let written = data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) }
        close(fd)
        guard written == data.count else { throw POSIXError(.EIO) }
        guard rename(temp, path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    func windowWillClose(_ notification: Notification) {
        print("Window closed before login finished; nothing saved.")
        exit(2)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let controller = Controller()
controller.start()
app.run()
