#if DEBUG
import AppKit
import LightCore
import LightStore
import os
import QuartzCore

/// Stands in for the session in the demo: draws each photo instead of downloading it. One name
/// never finishes, one is gone and one fails.
nonisolated final class DemoPhotos: PhotoDownloader {
    func download(_ attachment: LightCore.Attachment, _ part: LightCore.Attachment.Part) async throws(DownloadError) -> Data {
        let name = attachment.id ?? ""
        do {
            // Long enough to see that a photo loads.
            try await Task.sleep(for: name == "demo-loading" ? .seconds(86400) : .milliseconds(700))
        } catch { throw .cancelled }
        switch name {
        case "demo-gone": throw .gone
        case "demo-failed": throw .offline
        default: break
        }
        guard let data = await Self.drawn(name, width: attachment.width ?? 1600, height: attachment.height ?? 1200) else { throw .damaged }
        return data
    }

    @concurrent
    private static func drawn(_ name: String, width: Int, height: Int) async -> Data? {
        draw(name, width: width, height: height, side: max(width, height))
    }

    /// An invented landscape as a JPEG: sky, sun, hills and many specks, so that the file is about
    /// as large as that of a real photo. The same name gives the same picture.
    static func draw(_ name: String, width: Int, height: Int, side: Int) -> Data? {
        let scale = CGFloat(side) / CGFloat(max(width, height))
        let size = CGSize(width: (CGFloat(width) * scale).rounded(), height: (CGFloat(height) * scale).rounded())
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        var seed = name.utf8.reduce(UInt64(5381)) { $0 &* 33 &+ UInt64($1) }
        func random() -> CGFloat {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return CGFloat(seed >> 40) / CGFloat(1 << 24)
        }
        func color(_ hue: CGFloat, _ saturation: CGFloat, _ brightness: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
            NSColor(hue: hue.truncatingRemainder(dividingBy: 1), saturation: saturation, brightness: brightness, alpha: alpha).cgColor
        }
        let hue = random()
        let sky = CGGradient(colorsSpace: nil, colors: [color(hue, 0.35, 0.95), color(hue + 0.1, 0.6, 0.65)] as CFArray, locations: nil)!
        context.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        let sun = min(size.width, size.height) * (0.12 + 0.1 * random())
        context.setFillColor(color(0.13, 0.4, 1))
        context.fillEllipse(in: CGRect(x: size.width * (0.2 + 0.5 * random()), y: size.height * 0.65, width: sun, height: sun))
        for hill in 0..<3 {
            let base = size.height * (0.5 - 0.15 * CGFloat(hill))
            context.setFillColor(color(hue + 0.3 + 0.08 * random(), 0.45, 0.6 - 0.14 * CGFloat(hill)))
            context.move(to: .zero)
            context.addLine(to: CGPoint(x: 0, y: base))
            context.addCurve(to: CGPoint(x: size.width, y: base * (0.7 + 0.5 * random())),
                             control1: CGPoint(x: size.width * 0.3, y: base * (1 + 0.6 * random())),
                             control2: CGPoint(x: size.width * 0.7, y: base * 0.5 * random()))
            context.addLine(to: CGPoint(x: size.width, y: 0))
            context.fillPath()
        }
        for _ in 0..<6000 {
            let speck = 1 + size.width / 250 * random()
            context.setFillColor(color(hue + random() * 0.4, 0.5, random(), 0.25))
            context.fill(CGRect(x: size.width * random(), y: size.height * 0.55 * random(), width: speck, height: speck))
        }
        return context.makeImage().flatMap { PhotoScaler.jpeg($0, quality: 0.8) }
    }
}

/// Measures scrolling (docs/findings/baseline-memory.md): waits for a chat, then sends its
/// transcript scroll events, one in each frame, up to the top and down again. A frame is late when
/// the main thread did not get to it in time. The numbers go to the log, category "demo".
final class DemoScroll: NSObject {
    private static var running: DemoScroll?
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "lightchat", category: "demo")

    private let speed: CGFloat
    private weak var view: NSScrollView?
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var direction: CGFloat = 1
    private var still = 0
    private var offset: CGFloat = 0
    private var frames = 0, late = 0, longest: Double = 0, travelled: CGFloat = 0, highest: Double = 0

    static func start(speed: CGFloat) {
        let scroll = DemoScroll(speed: speed)
        running = scroll
        Task { await scroll.run() }
    }

    private init(speed: CGFloat) {
        self.speed = speed
    }

    private func run() async {
        while view == nil {
            try? await Task.sleep(for: .seconds(1))
            view = NSApplication.shared.windows.lazy.compactMap { $0.contentView.flatMap(Self.transcript) }.first
        }
        try? await Task.sleep(for: .seconds(3))
        guard let view else { return }
        log("before")
        offset = view.contentView.bounds.minY
        link = view.displayLink(target: self, selector: #selector(step))
        link?.add(to: .main, forMode: .common)
    }

    private static func transcript(in view: NSView) -> NSScrollView? {
        // The chat list is a scroll view too, around a table.
        if let scroll = view as? NSScrollView, scroll.frame.width > 300, scroll.frame.height > 200, !(scroll.documentView is NSTableView) {
            return scroll
        }
        return view.subviews.lazy.compactMap(transcript).first
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let view else { return finish() }
        let elapsed = last == 0 ? link.duration : link.timestamp - last
        last = link.timestamp
        frames += 1
        late += max(0, Int((elapsed / link.duration).rounded()) - 1)
        longest = max(longest, elapsed)
        if frames % 30 == 0 { highest = max(highest, Self.footprint) }

        let now = view.contentView.bounds.minY
        still = abs(now - offset) < 1 ? still + 1 : 0
        travelled += abs(now - offset)
        offset = now
        // Half a second without moving: an end is reached, and no page is on its way.
        if still > Int(0.5 / link.duration) {
            log(direction > 0 ? "at the top" : "back at the bottom")
            guard direction > 0 else { return finish() }
            direction = -1
            (still, frames, late, longest, travelled) = (0, 0, 0, 0, 0)
        }
        let points = Int32((direction * speed * link.duration).rounded())
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: points, wheel2: 0, wheel3: 0),
              let scroll = NSEvent(cgEvent: event) else { return }
        view.scrollWheel(with: scroll)
    }

    private func finish() {
        link?.invalidate()
        Self.running = nil
    }

    private func log(_ place: String) {
        let line = String(format: "%@: %.1f MB, highest %.1f MB, %d frames, %d late, longest %.1f ms, %.0f points", place, Self.footprint, highest,
                          frames, late, longest * 1000, travelled)
        Self.logger.notice("scroll \(line, privacy: .public)")
    }

    private static var footprint: Double {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? Double(info.ri_phys_footprint) / 1_048_576 : -1
    }
}
#endif
