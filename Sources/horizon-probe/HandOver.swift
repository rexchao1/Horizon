import AppKit
import Metal
import QuartzCore
import ScreenCaptureKit

/// When macOS takes a picture for the glasses, and how surely, for ways of handing it over without tearing. Uses the glasses' display, not the app.
///
///     horizon-probe hand-over path|latch|sync|look --uses-my-displays [--on NAME]
///     horizon-probe hand-over check       whether the test pictures are read back rightly; offscreen
///
/// `path` and `latch` cover the glasses with a test picture and read back what macOS made of it by recording that display, as Horizon itself records
/// others; so the recording dot is there, as in the app. `sync` records the Mac's screen for the same reason. In the second half something moves there.
/// `look` is for a wearer: nothing is recorded and every part shows the same moving bar, which is broken where the output tears.
/// Windows only, nothing to put back, and it ends by itself within a minute.
@MainActor enum HandOver {
    nonisolated static let wide = 1920, high = 1200

    static func main() {
        let what = arguments.count > 1 ? arguments[1] : ""
        // The moving window, in a process of its own, as another app would be.
        if what == "mover" { return mover() }
        if what == "check" { return check() }
        guard ["path", "latch", "sync", "look"].contains(what), flag("uses-my-displays") else {
            print("horizon-probe hand-over path|latch|sync|look --uses-my-displays    Covers the glasses for up to a minute.")
            exit(2)
        }
        // Whatever happens below.
        DispatchQueue.global().asyncAfter(deadline: .now() + 58) { print("Ended by its own time limit."); exit(3) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        let name = option("on") ?? "XREAL"
        guard let screen = NSScreen.screens.first(where: { $0.localizedName.contains(name) }) else { print("No display called \(name)."); exit(1) }
        if what != "look", !CGPreflightScreenCaptureAccess() { print("Not allowed to record the screen: run it from where Horizon's checks run."); exit(1) }
        print("\(screen.localizedName), \(screen.maximumFramesPerSecond) refreshes a second\(screen.maximumFramesPerSecond == 120 ? "" : ": NOT 120, so this says little about the app")")
        let stage = Stage(screen)
        Task { @MainActor in
            do {
                switch what {
                case "path": try await path(stage)
                case "latch": try await latch(stage)
                case "sync": try await sync(stage)
                default: await look(stage)
                }
            } catch { print("FAILED: \(error.localizedDescription)") }
            stage.end()
            exit(0)
        }
        app.run()
    }

    private static func check() {
        let device = MTLCreateSystemDefaultDevice()!, d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: wide, height: high, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        let target = device.makeTexture(descriptor: d)!, layer = CAMetalLayer(), queue = device.makeCommandQueue()!
        layer.device = device
        var bytes = [UInt8](repeating: 0, count: wide * high * 4), wrong = 0
        /// Core Animation draws offscreen upside down.
        func read(turned: Bool = false) -> Reader.Seen {
            target.getBytes(&bytes, bytesPerRow: wide * 4, from: MTLRegionMake2D(0, 0, wide, high), mipmapLevel: 0)
            return bytes.withUnsafeBufferPointer { p in turned ? Reader.read(p.baseAddress! + (high - 1) * wide * 4, -wide * 4, at: 0) : Reader.read(p.baseAddress!, wide * 4, at: 0) }
        }
        let writer = try! Writer(layer)
        for n in 1...300 {
            let b = queue.makeCommandBuffer()!
            writer.stamp([target], b)
            b.commit()
            b.waitUntilCompleted()
            let x = read()
            if x.code != n || x.codeBelow != n || writer.time(of: n) == nil { wrong += 1 }
        }
        print("numbers read wrongly: \(wrong) of 300")
        let root = CALayer(), (bar, tag) = bars(on: root), r = CARenderer(mtlTexture: target, options: [kCARendererMetalCommandQueue: queue])
        root.frame = CGRect(x: 0, y: 0, width: wide, height: high)
        root.backgroundColor = .black
        r.layer = root
        r.bounds = root.bounds
        let began = CACurrentMediaTime()
        var worst = 0.0, tags = 0
        for k in 0..<120 {
            let now = CACurrentMediaTime(), later = Double(k % 11) * 0.005
            send(bar, from: Code.place(now - began), speed: Code.speed, at: now) { tag.position.x = 100 + Double(k % 200) * 8 }
            r.beginFrame(atTime: now + later, timeStamp: nil)
            r.addUpdate(r.bounds)
            r.render()
            r.endFrame()
            let b = queue.makeCommandBuffer()!
            b.commit()
            b.waitUntilCompleted()
            let x = read(turned: true)
            guard let at = x.bar, let t = x.tag else { print("no bar at \(k)"); continue }
            worst = max(worst, abs(aim(at, now + later, since: began)))
            if Int(((t - 100) / 8).rounded()) != k { tags += 1 }
        }
        print("time read from the path: off by \(f(worst, 3)) ms at most; hand-overs read wrongly: \(tags) of 120")
    }

    /// How much later than `shown` macOS placed the bar for, ms.
    private static func aim(_ x: Double, _ shown: Double, since began: Double) -> Double {
        let shift = Code.time(x) - (shown - began), whole = Code.span / Code.speed
        return (shift - (shift / whole).rounded() * whole) * 1000
    }
    private static func bars(on root: CALayer) -> (CALayer, CALayer) {
        let made = [700.0, 300.0].map { y in
            let l = CALayer()
            l.backgroundColor = .white
            l.bounds = CGRect(x: 0, y: 0, width: 24, height: 200)
            l.position = CGPoint(x: 100, y: y)
            root.addSublayer(l)
            return l
        }
        return (made[0], made[1])
    }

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
        DispatchQueue.main.asyncAfter(deadline: .now() + 40) { exit(0) }
        app.run()
    }

    static func id(_ s: NSScreen) -> CGDirectDisplayID { s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 ?? 0 }
    static func window(_ frame: NSRect, _ level: NSWindow.Level) -> NSWindow {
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
    private static func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    /// Moves a layer from here on for 60 ms, whether or not the next hand-over comes.
    nonisolated private static func send(_ layer: CALayer, from: Double, speed: Double, at now: Double, also: () -> Void = {}) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let a = CABasicAnimation(keyPath: "position.x")
        a.fromValue = from; a.toValue = from + 0.06 * speed; a.duration = 0.06; a.beginTime = now; a.fillMode = .both; a.isRemovedOnCompletion = false
        layer.add(a, forKey: "path")
        also()
        CATransaction.commit()
        CATransaction.flush()
    }

    // MARK: - Parts

    /// A bar on a path, and a second one that says which hand-over it came with. Read back: the time macOS placed the first one for, against
    /// the time the picture was shown; how old the hand-over was; and how many refreshes went without a new picture.
    private static func path(_ stage: Stage) async throws {
        let reader = Reader(), sent = Log(), began = CACurrentMediaTime()
        nonisolated(unsafe) let (bar, tag) = bars(on: stage.view.layer!)
        stage.pace.each = { _, _ in
            let now = CACurrentMediaTime(), k = sent.add(now)
            send(bar, from: Code.place(now - began), speed: Code.speed, at: now) { tag.position.x = 100 + Double(k % 200) * 8 }
        }
        try await reader.start(stage.id)
        var tries: [(early: Double, age: Double)] = []
        func run(_ name: String, _ seconds: Double, _ early: Double) async {
            stage.pace.early = early
            await pause(0.6)
            reader.reset()
            await pause(seconds)
            let seen = reader.take()
            var aims: [Double] = [], age: [Double] = []
            for s in seen {
                guard let x = s.bar, let t = s.tag else { continue }
                aims.append(aim(x, s.shown, since: began))
                if let at = sent.time(last: Int(((t - 100) / 8).rounded()), of: 200, before: s.shown) { age.append((s.shown - at) * 1000) }
            }
            say(name, seen, stage.period, [("placed for, against shown", aims), ("age of the hand-over", age)])
            tries.append((early, age.isEmpty ? .infinity : age.sorted()[age.count * 9 / 10]))
        }
        for early in [0.002, 0.004, 0.006, 0.008] { await run("path, sent \(f(early * 1000, 0)) ms before a refresh", 2, early) }
        let best = tries.min { $0.age < $1.age }?.early ?? 0.004
        await run("path, \(f(best * 1000, 0)) ms, Mac still", 10, best)
        let other = try stage.startMover()
        await pause(1)
        await run("path, \(f(best * 1000, 0)) ms, Mac's screen moving", 10, best)
        other.terminate()
        await reader.stop()
    }

    /// Pictures queued with display sync, and written into again and again until long after. Read back: the last write that still counted.
    private static func latch(_ stage: Stage) async throws {
        let reader = Reader(), writer = try Writer(stage.metal(sync: true))
        stage.pace.each = { refresh, _ in writer.present(refresh) }
        writer.keepWriting()
        try await reader.start(stage.id)
        for (i, name) in ["Mac still", "Mac's screen moving"].enumerated() {
            let other = i == 1 ? try stage.startMover() : nil
            await pause(1.5)
            reader.reset()
            writer.reset()
            await pause(12)
            let seen = reader.take()
            var age: [Double] = [], split = 0
            for s in seen {
                // Two codes, at the top and the bottom, written together: apart, the picture was read while being written.
                if s.code != s.codeBelow { split += 1 }
                if let at = writer.time(of: s.code) { age.append((s.shown - at) * 1000) }
            }
            say("late writing, \(name)", seen, stage.period, [("last write that counted, before shown", age), ("shown, after the refresh it was sent before", writer.offs)])
            print("    top and bottom from different writes: \(split) of \(seen.count)")
            other?.terminate()
        }
        writer.stop()
        await reader.stop()
    }

    /// Display sync, handed over a fixed time before a refresh; no reading back, only when Metal says pictures appeared.
    private static func sync(_ stage: Stage) async throws {
        let writer = try Writer(stage.metal(sync: true)), other = Reader()
        stage.pace.each = { refresh, _ in writer.present(refresh) }
        try await other.start(CGMainDisplayID())
        for (i, name) in ["Mac still", "Mac's screen moving"].enumerated() {
            let mover = i == 1 ? try stage.startMover() : nil
            if i == 1 { await pause(1) }
            for early in [0.002, 0.004, 0.006] {
                stage.pace.early = early
                await pause(0.7)
                writer.reset()
                await pause(7)
                let o = writer.offs.map { $0 / 1000 / stage.period }
                var by: [Int: Int] = [:]
                for x in o { by[Int(x.rounded()), default: 0] += 1 }
                let most = by.max { $0.value < $1.value }?.value ?? 0
                print("sync, sent \(f(early * 1000, 0)) ms early, \(name): \(o.count) pictures, by refreshes after their own: "
                    + by.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", ")
                    + " | not at the usual one: \(f(100 * Double(o.count - most) / Double(max(o.count, 1)), 2))%")
            }
            mover?.terminate()
        }
        await other.stop()
        writer.stop()
    }

    /// Four ways, eight seconds each, a number in the corner. The bar crosses the picture in two seconds.
    private static func look(_ stage: Stage) async {
        for (n, way) in ["as the app does now", "display sync", "one surface, never handed over again", "path"].enumerated() {
            print("\(n + 1): \(way)")
            stage.pace.each = nil
            await pause(0.1)
            stage.clear()
            let began = CACurrentMediaTime()
            @Sendable func place(_ t: Double) -> Double { 60 + 1800 * ((t - began) / 2).truncatingRemainder(dividingBy: 1) }
            stage.pace.early = 0.004
            var writer: Writer?
            if n == 3 {
                nonisolated(unsafe) let bar = CALayer()
                bar.backgroundColor = .white
                bar.bounds = CGRect(x: 0, y: 0, width: 30, height: high)
                bar.position = CGPoint(x: 60, y: high / 2)
                stage.view.layer!.addSublayer(bar)
                stage.pace.each = { _, _ in let now = CACurrentMediaTime(); send(bar, from: place(now), speed: 900, at: now) }
            } else if let w = try? Writer(stage.metal(sync: n == 1)) {
                writer = w
                stage.pace.each = { refresh, _ in if n == 2 { w.rewrite(bar: place(refresh)) } else { w.present(refresh, bar: place(refresh)) } }
            }
            let number = CATextLayer()
            number.frame = CGRect(x: 60, y: 60, width: 200, height: 160)
            number.fontSize = 120
            number.foregroundColor = .white
            number.string = "\(n + 1)"
            number.zPosition = 1
            stage.view.layer!.addSublayer(number)
            await pause(8)
            writer?.stop()
        }
    }

    private static func say(_ name: String, _ seen: [Reader.Seen], _ period: Double, _ values: [(String, [Double])]) {
        var gaps = 0
        for (a, b) in zip(seen, seen.dropFirst()) where b.shown - a.shown > 1.5 * period { gaps += Int(((b.shown - a.shown) / period).rounded()) - 1 }
        print("\(name): \(seen.count) pictures read, \(gaps) refreshes without one")
        for (what, v) in values where !v.isEmpty {
            let s = v.sorted(), mid = s[s.count / 2], out = v.filter { abs($0 - mid) > 2 }.count
            func p(_ q: Double) -> String { f(s[Int(Double(s.count - 1) * q)], 1) }
            print("    \(what), ms: p1 \(p(0.01)) p5 \(p(0.05)) middle \(p(0.5)) p95 \(p(0.95)) p99 \(p(0.99)) | over 2 ms from the middle: \(f(100 * Double(out) / Double(s.count), 2))% of \(s.count)")
        }
    }
}

/// The path's bar: where it is says for which time it was placed there.
private enum Code {
    static let speed = 2000.0, span = 1600.0
    static func place(_ t: Double) -> Double { 100 + (t * speed).truncatingRemainder(dividingBy: span) }
    static func time(_ x: Double) -> Double { (x - 100) / speed }
}

/// The window on the glasses, their refreshes, and the moving window on the Mac's screen.
@MainActor private final class Stage {
    let window: NSWindow, view = NSView(), id: CGDirectDisplayID, pace: Pace
    var period: Double { pace.period }
    private let colours: CGColorSpace?
    private var other: Process?

    init(_ screen: NSScreen) {
        id = HandOver.id(screen)
        colours = screen.colorSpace?.cgColorSpace
        window = HandOver.window(screen.frame, NSWindow.Level(rawValue: Int(CGShieldingWindowLevel())))
        view.wantsLayer = true
        window.contentView = view
        view.layer!.backgroundColor = .black
        pace = Pace(screen)
        window.orderFrontRegardless()
    }

    func clear() { view.layer!.sublayers?.forEach { $0.removeFromSuperlayer() } }

    func metal(sync: Bool) -> CAMetalLayer {
        let l = CAMetalLayer()
        l.device = MTLCreateSystemDefaultDevice()
        l.pixelFormat = .bgra8Unorm
        l.isOpaque = true
        l.framebufferOnly = false
        l.displaySyncEnabled = sync
        l.drawableSize = CGSize(width: HandOver.wide, height: HandOver.high)
        l.frame = view.bounds
        l.colorspace = colours
        view.layer!.addSublayer(l)
        return l
    }

    func startMover() throws -> Process {
        let p = Process()
        p.executableURL = Bundle.main.executableURL
        p.arguments = ["hand-over", "mover"]
        try p.run()
        other = p
        return p
    }
    func end() {
        pace.stop()
        if other?.isRunning == true { other?.terminate() }
        window.orderOut(nil)
    }
}

/// Calls `each` on its own thread `early` before every refresh.
private final class Pace: NSObject, @unchecked Sendable {
    private let lock = NSLock()
    private var last = (at: 0.0, period: 1.0 / 120), ahead = 0.004, call: (@Sendable (Double, Double) -> Void)?, running = true
    private var link: CADisplayLink?

    init(_ screen: NSScreen) {
        super.init()
        let l = screen.displayLink(target: self, selector: #selector(tick)), rate = Float(screen.maximumFramesPerSecond)
        l.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        l.add(to: .main, forMode: .common)
        link = l
        let t = Thread { [self] in
            var done = 0.0
            while lock.withLock({ running }) {
                let (at, period, ahead) = lock.withLock { (last.at, last.period, self.ahead) }
                guard at > 0 else { Thread.sleep(forTimeInterval: 0.01); continue }
                var next = at + ((CACurrentMediaTime() + ahead - at) / period).rounded(.up) * period
                if next < done + period / 2 { next += period }
                done = next
                let spare = next - ahead - CACurrentMediaTime()
                if spare > 0 { Thread.sleep(forTimeInterval: spare) }
                autoreleasepool { lock.withLock { call }?(next, period) }
            }
        }
        t.name = "Pace"
        t.qualityOfService = .userInteractive
        t.start()
    }
    @objc private func tick(_ l: CADisplayLink) { lock.withLock { last = (l.timestamp, l.targetTimestamp - l.timestamp) } }
    var period: Double { lock.withLock { last.period } }
    var early: Double { get { lock.withLock { ahead } } set { lock.withLock { ahead = newValue } } }
    var each: (@Sendable (Double, Double) -> Void)? { get { lock.withLock { call } } set { lock.withLock { call = newValue } } }
    func stop() { lock.withLock { running = false; call = nil }; link?.invalidate() }
}

private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var times: [Double] = []
    func add(_ t: Double) -> Int { lock.withLock { times.append(t); return times.count - 1 } }
    /// The newest before a moment whose number ends like this.
    func time(last: Int, of n: Int, before: Double) -> Double? {
        lock.withLock {
            var i = times.count - 1
            while i >= 0 { if times[i] < before, i % n == last { return times[i] }; i -= 1 }
            return nil
        }
    }
}

/// Pictures through Metal, with a number in them, that can still be written after they were handed over.
private final class Writer: @unchecked Sendable {
    /// 16 squares of 40 pixels, one bit each, at the top and again at the bottom.
    static let bits = 16, square = 40, top = 100, bottom = 1060, left = 640
    private static let slots = 256, row = bits * square
    private let layer: CAMetalLayer, queue: MTLCommandQueue, strip: MTLBuffer, white: MTLBuffer, lock = NSLock()
    private var number = 0, ended: [Int: Double] = [:], recent: [MTLTexture] = [], shown: [Double] = [], running = true

    init(_ l: CAMetalLayer) throws {
        layer = l
        guard let q = l.device?.makeCommandQueue(), let s = l.device?.makeBuffer(length: Self.slots * Self.row * Self.square * 4, options: .storageModeShared),
              let w = l.device?.makeBuffer(length: 30 * HandOver.high * 4, options: .storageModeShared) else { throw CocoaError(.featureUnsupported) }
        (queue, strip, white) = (q, s, w)
        memset(w.contents(), 255, w.length)
    }
    var offs: [Double] { lock.withLock { shown } }
    func reset() { lock.withLock { shown = [] } }
    func stop() { lock.withLock { running = false } }
    func time(of n: Int) -> Double? { lock.withLock { ended[n] } }

    func present(_ refresh: Double, bar: Double? = nil) {
        guard let d = layer.nextDrawable(), let b = queue.makeCommandBuffer() else { return }
        clear(d.texture, b, bar)
        if bar == nil { stamp([d.texture], b) }
        d.addPresentedHandler { [weak self] d in if d.presentedTime > 0 { self?.lock.withLock { self?.shown.append((d.presentedTime - refresh) * 1000) } } }
        b.present(d)
        b.commit()
        lock.withLock { recent.append(d.texture); if recent.count > 3 { recent.removeFirst() } }
    }

    /// The surface handed over once, drawn into for good.
    func rewrite(bar: Double) {
        guard let t = lock.withLock({ recent.first }) else { return present(CACurrentMediaTime(), bar: bar) }
        guard let b = queue.makeCommandBuffer() else { return }
        clear(t, b, bar)
        b.commit()
    }

    private func clear(_ t: MTLTexture, _ b: MTLCommandBuffer, _ bar: Double?) {
        let p = MTLRenderPassDescriptor()
        p.colorAttachments[0].texture = t
        p.colorAttachments[0].loadAction = .clear
        p.colorAttachments[0].storeAction = .store
        b.makeRenderCommandEncoder(descriptor: p)?.endEncoding()
        guard let bar, let e = b.makeBlitCommandEncoder() else { return }
        e.copy(from: white, sourceOffset: 0, sourceBytesPerRow: 120, sourceBytesPerImage: white.length, sourceSize: MTLSize(width: 30, height: HandOver.high, depth: 1),
               to: t, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: Int(bar) - 15, y: 0, z: 0))
        e.endEncoding()
    }

    func stamp(_ textures: [MTLTexture], _ b: MTLCommandBuffer) {
        let n = lock.withLock { () -> Int in number += 1; return number % 65536 }, side = Self.square, row = Self.row, offset = (n % Self.slots) * row * side * 4
        let at = strip.contents().advanced(by: offset).assumingMemoryBound(to: UInt32.self)
        for y in 0..<side { for x in 0..<row { at[y * row + x] = n >> (x / side) & 1 == 1 ? 0xffff_ffff : 0xff00_0000 } }
        guard let e = b.makeBlitCommandEncoder() else { return }
        for t in textures { for y in [Self.top, Self.bottom] {
            e.copy(from: strip, sourceOffset: offset, sourceBytesPerRow: row * 4, sourceBytesPerImage: row * side * 4, sourceSize: MTLSize(width: row, height: side, depth: 1),
                   to: t, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: Self.left, y: y, z: 0))
        } }
        e.endEncoding()
        b.addCompletedHandler { [weak self] b in self?.lock.withLock { self?.ended[n] = b.gpuEndTime } }
    }

    /// Every half millisecond a new number into all pictures that may be waiting.
    func keepWriting() {
        let t = Thread { [self] in
            while lock.withLock({ running }) {
                autoreleasepool {
                    let now = lock.withLock { recent }
                    if !now.isEmpty, let b = queue.makeCommandBuffer() { stamp(now, b); b.commit() }
                }
                Thread.sleep(forTimeInterval: 0.0004)
            }
        }
        t.qualityOfService = .userInteractive
        t.start()
    }
}

/// Records a display and reads the test pictures.
private final class Reader: NSObject, SCStreamOutput, @unchecked Sendable {
    struct Seen { var shown: Double, bar: Double?, tag: Double?, code: Int, codeBelow: Int }
    private let lock = NSLock()
    private var seen: [Seen] = [], stream: SCStream?

    func start(_ id: CGDirectDisplayID) async throws {
        let all = try await SCShareableContent.current
        guard let d = all.displays.first(where: { $0.displayID == id }) else { throw CocoaError(.featureUnsupported) }
        let c = SCStreamConfiguration()
        c.width = HandOver.wide; c.height = HandOver.high; c.pixelFormat = kCVPixelFormatType_32BGRA; c.showsCursor = false; c.queueDepth = 8
        c.minimumFrameInterval = CMTime(value: 1, timescale: 240)
        let s = SCStream(filter: SCContentFilter(display: d, excludingWindows: []), configuration: c, delegate: nil)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "read", qos: .userInteractive))
        try await s.startCapture()
        stream = s
    }
    func stop() async { try? await stream?.stopCapture() }
    func reset() { lock.withLock { seen = [] } }
    func take() -> [Seen] { lock.withLock { seen.sorted { $0.shown < $1.shown } } }

    static func read(_ base: UnsafePointer<UInt8>, _ row: Int, at shown: Double) -> Seen {
        func light(_ x: Int, _ y: Int) -> Double { Double(base[y * row + x * 4 + 1]) }
        /// The middle of what is white in one row.
        func middle(_ y: Int) -> Double? {
            var sum = 0.0, at = 0.0
            for x in 0..<HandOver.wide { let v = light(x, y); if v > 20 { sum += v; at += v * (Double(x) + 0.5) } }
            return sum > 1000 ? at / sum : nil
        }
        func code(_ y: Int) -> Int { (0..<Writer.bits).reduce(0) { $0 | (light(Writer.left + $1 * Writer.square + 20, y + 20) > 128 ? 1 << $1 : 0) } }
        return Seen(shown: shown, bar: middle(500), tag: middle(900), code: code(Writer.top), codeBelow: code(Writer.bottom))
    }

    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of t: SCStreamOutputType) {
        guard let info = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              info[.status] as? Int == SCFrameStatus.complete.rawValue, let ticks = info[.displayTime] as? UInt64, let p = CMSampleBufferGetImageBuffer(b) else { return }
        CVPixelBufferLockBaseAddress(p, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(p, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(p)?.assumingMemoryBound(to: UInt8.self) else { return }
        let x = Self.read(base, CVPixelBufferGetBytesPerRow(p), at: CMTimeGetSeconds(CMClockMakeHostTimeFromSystemUnits(ticks)))
        lock.withLock { seen.append(x) }
    }
}
