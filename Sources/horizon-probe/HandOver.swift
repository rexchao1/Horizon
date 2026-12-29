import AppKit
import HorizonCore
import HorizonRender
import HorizonSystem
import QuartzCore
import ScreenCaptureKit
import simd

/// Whether macOS puts pictures where they belong with the app's own `PlacedOutput`: on the glasses' display, without the app.
///
///     horizon-probe hand-over --uses-my-displays [--out FILE]
///     horizon-probe hand-over ready       only looks whether Horizon is closed and the glasses are at 120 Hz
///     horizon-probe hand-over check       whether the test picture is read back rightly; offscreen
///
/// A bar hangs in space while a made-up head swings by 12° each way every second, so where the bar is says for which moment macOS placed the
/// picture. In the first half the glasses' display is recorded and read back; in the second only the Mac's screen is, as in the app, to
/// see what recording itself does. In each half first nothing moves on the Mac's screen, then something does. 50 s, then it ends by itself.
/// Nothing is changed that would have to be put back. It draws only with the app's own output, which never writes into a surface it has handed over.
@MainActor enum HandOver {
    nonisolated static let optics = Optics.xreal1S, swing = 12.0 * .pi / 180

    /// The made-up head: yaw to the right, and how fast, in radians.
    nonisolated static func yaw(_ t: Double) -> Double { swing * sin(2 * .pi * t) }
    nonisolated static func pace(_ t: Double) -> Double { swing * 2 * .pi * cos(2 * .pi * t) }
    nonisolated static func head(_ t: Double) -> simd_quatd { simd_quatd(angle: -yaw(t), axis: SIMD3(0, 1, 0)) }

    nonisolated static func input(_ t: Double) -> FrameInput {
        var i = FrameInput(panels: [panel], head: head(t), optics: optics, highlighted: nil, animating: true)
        i.headAt = head
        return i
    }
    nonisolated static let panel = SpatialScene(layout: MonitorLayout(name: "", placements: [Placement(slot: 0, yaw: 0, pitch: 0)]), optics: optics).panels(at: 0)[0]

    static func compositor() throws -> Compositor {
        let c = try Compositor(), s = CGContext(data: nil, width: 1920, height: 1200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
        s.setFillColor(.black); s.fill(CGRect(x: 0, y: 0, width: 1920, height: 1200))
        s.setFillColor(.white); s.fill(CGRect(x: 948, y: 0, width: 24, height: 1200))
        c.update(slot: 0, image: s.makeImage()!)
        return c
    }

    /// How much later than `shown` the picture was placed for, ms. Nil near the turning points, where the bar hardly moves.
    nonisolated static func aim(_ x: Double, _ shown: Double) -> Double? {
        let v = pace(shown)
        return abs(v) < 0.5 * swing * 2 * .pi ? nil : (atan((960 - x) / optics.focal.x) - yaw(shown)) / v * 1000
    }

    static func main() throws {
        let what = arguments.count > 1 ? arguments[1] : ""
        if what == "mover" { return mover() }
        if what == "check" { return try check() }
        if what == "ready" { _ = ready(); return print("Ready: Horizon is closed, the glasses are at 120 Hz.") }
        guard flag("uses-my-displays") else {
            print("horizon-probe hand-over --uses-my-displays    Covers the glasses for 50 s. Horizon must be closed.")
            exit(2)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 58) { print("Ended by its own time limit."); exit(3) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        let screen = ready()
        guard CGPreflightScreenCaptureAccess() else { print("Not allowed to record the screen."); exit(1) }
        let c = try compositor(), log = Log()
        let surface = SurfaceView(compositor: c, maximumRate: 120, to: screen, .placed, onShown: { log.add($0, $1) }, provide: input)
        surface.fixedDrawableSize = CGSize(width: 1920, height: 1200)
        let w = window(screen.frame, NSWindow.Level(rawValue: Int(CGShieldingWindowLevel())))
        w.contentView = surface
        w.orderFrontRegardless()
        Task { @MainActor in
            var lines = ["part,kind,time_s,bar_px,placed_minus_shown_ms"]
            do {
                for (half, id) in [("glasses recorded", id(screen)), ("only the Mac's screen recorded", CGMainDisplayID())] {
                    let reader = Reader(reads: half == "glasses recorded")
                    try await reader.start(id)
                    for moves in [false, true] {
                        let other = moves ? try startMover() : nil, name = "\(half), Mac's screen \(moves ? "moving" : "still")"
                        try? await Task.sleep(for: .seconds(1.2))
                        reader.reset()
                        log.reset()
                        surface.resetStatistics()
                        try? await Task.sleep(for: .seconds(10))
                        let f = surface.statistics, seen = reader.take()
                        say(name, seen, f)
                        for x in seen { lines.append("\(name),read,\(x.shown),\(x.bar ?? -1),\(x.bar.flatMap { aim($0, x.shown) } ?? .nan)") }
                        for (head, t) in log.take() { let y = Angles.yawPitch(of: head).yaw * .pi / 180; lines.append("\(name),metal,\(t),\(960 - optics.focal.x * tan(y)),\((y - yaw(t)) / pace(t) * 1000)") }
                        other?.terminate()
                    }
                    await reader.stop()
                }
            } catch { print("FAILED: \(error.localizedDescription)") }
            surface.stop()
            w.orderOut(nil)
            if let out = option("out") { try? lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8) }
            exit(0)
        }
        app.run()
    }

    /// Looks only; ends the program when something is not as it should be.
    private static func ready() -> NSScreen {
        func no(_ why: String) -> Never { print("NOT READY: \(why)"); exit(1) }
        if NSWorkspace.shared.runningApplications.contains(where: { $0.executableURL?.lastPathComponent == "Horizon" }) { no("Horizon is open. Quit it first.") }
        guard let s = NSScreen.screens.first(where: { $0.localizedName.contains("XREAL") }) else { no("no glasses.") }
        guard s.maximumFramesPerSecond == 120, s.frame.size == CGSize(width: 1920, height: 1200) else { no("the glasses are at \(s.frame.size), \(s.maximumFramesPerSecond) Hz, not 1920 x 1200 at 120.") }
        return s
    }

    private static func say(_ name: String, _ seen: [Reader.Seen], _ s: FrameStatistics) {
        print("\(name):")
        func share(_ n: Int, _ of: Int) -> String { "\(f(100 * Double(n) / Double(max(of, 1)), 2))%" }
        func p(_ t: Timings, _ q: Double) -> String { f(t.percentile(q), 1) }
        print("    macOS says: \(s.drawn) pictures, LATE \(share(s.missed, s.drawn)); \(s.repeated) refreshes with the one before; SEAMS \(share(s.seams.steps.count, s.seams.moved)); "
            + "head to picture p5 \(p(s.poseToGlass, 0.05)) middle \(p(s.poseToGlass, 0.5)) p99 \(p(s.poseToGlass, 0.99)) ms; after its refresh p1 \(p(s.slip, 0.01)) middle \(p(s.slip, 0.5)) p99 \(p(s.slip, 0.99)); "
            + "hand-over p99 \(p(s.handed, 0.99)); waited for a drawable p99 \(p(s.drawableWait, 0.99))")
        let v = seen.compactMap { x in x.bar.flatMap { aim($0, x.shown) } }.sorted()
        guard !v.isEmpty else { return }
        let mid = v[v.count / 2], gaps = zip(seen, seen.dropFirst()).reduce(0) { $0 + max(0, Int((($1.1.shown - $1.0.shown) * 120).rounded()) - 1) }
        func q(_ x: Double) -> String { f(v[Int(Double(v.count - 1) * x)], 1) }
        print("    read back: placed for, against shown, ms: p1 \(q(0.01)) p5 \(q(0.05)) middle \(q(0.5)) p95 \(q(0.95)) p99 \(q(0.99)); WRONG PLACE (over 2 ms from the middle) \(share(v.filter { abs($0 - mid) > 2 }.count, v.count)) of \(v.count); "
            + "\(seen.count) pictures, \(gaps) refreshes without one")
    }

    /// Offscreen: the app's drawing, macOS's own renderer, and the reading.
    private static func check() throws {
        let c = try compositor()
        guard let placed = PlacedPicture(c, optics: optics) else { throw CocoaError(.featureUnsupported) }
        for late in [0, 1, 2] {
            var worst = 0.0, n = 0
            for i in 0..<20 {
                let t = Double(i) / 20 + 0.013, path = PicturePath(drawnFor: head(t), optics: optics) { head(t + $0 / 120) }
                let bytes = placed.bytes(panels: [panel], drawnFor: head(t), path: path, at: Double(late))
                let x = bytes.withUnsafeBufferPointer { Reader.middle($0.baseAddress! + 500 * 1920 * 4) }
                guard let x else { print("no bar at \(t)"); continue }
                if let a = aim(x, t + Double(late) / 120) { worst = max(worst, abs(a)); n += 1 }
            }
            print("\(late) refreshes late: placed for the right moment within \(f(worst, 3)) ms, \(n) pictures")
        }
    }

    private static func startMover() throws -> Process {
        let p = Process()
        p.executableURL = Bundle.main.executableURL
        p.arguments = ["hand-over", "mover"]
        try p.run()
        return p
    }
    /// Something moving on the Mac's own screen, in a process of its own, as another app would be.
    private static func mover() {
        let parent = getppid(), app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        guard let home = NSScreen.screens.first(where: { CGDisplayIsBuiltin(id($0)) != 0 }) else { exit(1) }
        let w = window(NSRect(x: home.frame.minX + 200, y: home.frame.minY + 200, width: 1000, height: 600), .floating), box = NSView()
        box.wantsLayer = true
        w.contentView = box
        w.orderFrontRegardless()
        let m = CALayer(), a = CABasicAnimation(keyPath: "position.x")
        m.frame = CGRect(x: 0, y: 50, width: 400, height: 500)
        m.backgroundColor = NSColor.gray.cgColor
        box.layer!.addSublayer(m)
        a.fromValue = 200; a.toValue = 800; a.duration = 1; a.autoreverses = true; a.repeatCount = .infinity
        m.add(a, forKey: "m")
        // Gone when the one who started it is.
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in if getppid() != parent { exit(0) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { exit(0) }
        app.run()
    }

    private static func id(_ s: NSScreen) -> CGDirectDisplayID { s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 ?? 0 }
    private static func window(_ frame: NSRect, _ level: NSWindow.Level) -> NSWindow {
        let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.level = level
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        w.isOpaque = true
        w.backgroundColor = .black
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.setFrame(frame, display: true)
        return w
    }
}

private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [(simd_quatd, Double)] = []
    func add(_ head: simd_quatd, _ t: Double) { lock.withLock { all.append((head, t)) } }
    func reset() { lock.withLock { all = [] } }
    func take() -> [(simd_quatd, Double)] { lock.withLock { all } }
}

/// Records a display and finds the bar.
private final class Reader: NSObject, SCStreamOutput, @unchecked Sendable {
    struct Seen { var shown: Double, bar: Double? }
    private let lock = NSLock(), reads: Bool
    private var seen: [Seen] = [], stream: SCStream?

    init(reads: Bool) { self.reads = reads }

    func start(_ id: CGDirectDisplayID) async throws {
        let all = try await SCShareableContent.current
        guard let d = all.displays.first(where: { $0.displayID == id }) else { throw CocoaError(.featureUnsupported) }
        let c = SCStreamConfiguration()
        c.width = 1920; c.height = 1200; c.pixelFormat = kCVPixelFormatType_32BGRA; c.showsCursor = false; c.queueDepth = 8
        c.minimumFrameInterval = CMTime(value: 1, timescale: 240)
        let s = SCStream(filter: SCContentFilter(display: d, excludingWindows: []), configuration: c, delegate: nil)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "read", qos: .userInteractive))
        try await s.startCapture()
        stream = s
    }
    func stop() async { try? await stream?.stopCapture() }
    func reset() { lock.withLock { seen = [] } }
    func take() -> [Seen] { lock.withLock { seen.sorted { $0.shown < $1.shown } } }

    /// The middle of what is white in one row.
    static func middle(_ row: UnsafePointer<UInt8>) -> Double? {
        var sum = 0.0, at = 0.0
        for x in 0..<1920 { let v = Double(row[x * 4 + 1]); if v > 20 { sum += v; at += v * (Double(x) + 0.5) } }
        return sum > 1000 ? at / sum : nil
    }

    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of t: SCStreamOutputType) {
        guard reads, let info = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              info[.status] as? Int == SCFrameStatus.complete.rawValue, let ticks = info[.displayTime] as? UInt64, let p = CMSampleBufferGetImageBuffer(b) else { return }
        CVPixelBufferLockBaseAddress(p, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(p, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(p)?.assumingMemoryBound(to: UInt8.self) else { return }
        let x = Seen(shown: CMTimeGetSeconds(CMClockMakeHostTimeFromSystemUnits(ticks)), bar: Self.middle(base + 500 * CVPixelBufferGetBytesPerRow(p)))
        lock.withLock { seen.append(x) }
    }
}
