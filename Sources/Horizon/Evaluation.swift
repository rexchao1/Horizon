import AppKit
import HorizonCore
import HorizonRender
import HorizonSystem
import QuartzCore
import ScreenCaptureKit

/// The real app on the real glasses, judged with nobody wearing them. See scripts/eval.sh.
@MainActor
struct Evaluation {
    let model: AppModel
    var session: Session { model.session }
    init(_ model: AppModel) { self.model = model }

    func run(_ arguments: [String]) async {
        setvbuf(stdout, nil, _IOLBF, 0)
        var options: [String: String] = [:]
        for a in arguments { let p = a.split(separator: "=", maxSplits: 1).map(String.init); if p.count == 2 { options[p[0]] = p[1] } }
        let count = Int(options["monitors"] ?? "") ?? 1, seconds = Double(options["seconds"] ?? "") ?? 30
        session.reports = false
        let before = Displays.snapshot()
        var layout = MonitorLayout(name: "Eval", placements: [Placement(slot: 0, yaw: 0, pitch: 0)])
        while layout.placements.count < count, let next = layout.next { layout.placements.append(next) }
        model.selectLayout(model.layouts[0].id)
        if options["look"] != nil { model.start() } else { session.start(layout: layout, mode: .around) }
        guard await until(20, { session.phase == .running }), await until(15, { session.scene.drawsWithHead }) else {
            print("FAIL did not start: \(session.phase) \(session.advice ?? "") \(session.motionAdvice ?? "")")
            await session.stopAndWait()
            exit(1)
        }
        if options["look"] != nil { await look(before); return }
        if let advice = session.advice { print("advice: \(advice)") }
        print("start: \(session.startTimes)")
        if options["busy"] != nil { for id in session.monitorIDs.values { Busy.open(on: id) } }
        try? await Task.sleep(for: .seconds(2))
        _ = session.measure()
        let end = CACurrentMediaTime() + seconds
        var worst = 0.0, n = 0
        while CACurrentMediaTime() < end {
            try? await Task.sleep(for: .seconds(min(10, end - CACurrentMediaTime())))
            let m = session.measure(), p = m.place
            guard let f = m.frames else { print("FAIL no picture"); break }
            func ms(_ v: Double) -> String { String(format: "%.1f", v) }
            print("shake \(String(format: "still %.2f turning %.2f px", p.stillShake, p.turningShake)); off \(ms(p.turningOff)) p99 \(ms(p.turningWorst)) px | "
                + "head to frame \(ms(f.poseToGlass.percentile(0.5))) p99 \(ms(f.poseToGlass.percentile(0.99))) ms | every \(ms(f.interval.percentile(0.5))) p99 \(ms(f.interval.percentile(0.99))), "
                + "\(f.late) late, \(f.missed) missed of \(f.drawn), begun \(ms(f.margin)) before | cpu \(ms(f.cpu.percentile(0.5))) gpu \(ms(f.gpu.percentile(0.5))) p99 \(ms(f.gpu.percentile(0.99)))")
            let s = [0.02, 0.1, 0.25, 0.5, 0.75, 0.9, 0.98].map { ms(f.slip.percentile($0)) }.joined(separator: " ")
            print("     appeared after the refresh, ms: \(s) | began late: \(ms(f.tardy.percentile(0.5))) p99 \(ms(f.tardy.percentile(0.99))) | cpu p99 \(ms(f.cpu.percentile(0.99)))")
            func three(_ v: SIMD3<Double>) -> String { "\(ms(v.x)) + \(ms(v.y)) + \(ms(v.z))" }
            func at(_ p: Double) -> SIMD3<Double> { SIMD3(f.gpuWait.percentile(p), f.gpu.percentile(p), f.flip.percentile(p)) }
            let slow = f.slow.isEmpty ? .zero : f.slow.reduce(.zero, +) / Double(f.slow.count)
            print("     waiting for the GPU + drawing + flipping, ms: \(three(at(0.5))), p95 \(three(at(0.95))); the \(f.slow.count) late ones \(three(slow))")
            worst = max(worst, p.stillShake); n += 1
        }
        await session.stopAndWait()
        _ = await until(5) { Displays.snapshot() == before }
        print(Displays.snapshot() == before ? "PASS displays exactly as before" : "FAIL displays differ:\n\(before)\n\(Displays.snapshot())")
        exit(0)
    }

    /// Does what a user would do while filming the glasses' picture, and says where it blinked or jumped.
    /// Stills go to build/look. Needs the simulated glasses: filming real ones changes how macOS drives them.
    private func look(_ before: Displays.Snapshot) async {
        guard let id = session.glasses?.id, let content = try? await SCShareableContent.current else { print("FAIL cannot film"); exit(1) }
        let folder = URL(fileURLWithPath: "build/look", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let film = Film(), camera = MonitorCapture(slot: 0, pixels: (960, 600), onFrame: { film.add($1) })
        do { try await camera.start(displayID: id, content: content) } catch { print("FAIL cannot film: \(error)"); exit(1) }
        // The note about where to look has gone by then.
        try? await Task.sleep(for: .seconds(5))
        func step(_ name: String, _ seconds: Double = 4, _ act: () -> Void) async {
            film.startOver()
            act()
            try? await Task.sleep(for: .seconds(seconds))
            let (events, frames) = film.result
            let blinks = events.filter(\.blink), jumps = events.filter { !$0.blink }
            print("\(events.isEmpty ? "PASS" : "FAIL") \(name): \(blinks.count) blinks, \(jumps.count) jumps"
                + (events.first.map { " (first after \(Int(($0.time - film.began) * 1000)) ms, \($0.cells) of 160 places)" } ?? "") + ", \(frames) new pictures")
            film.save(folder.appendingPathComponent(name.replacingOccurrences(of: " ", with: "-") + ".png"))
        }
        await step("nothing", 2) {}
        await step("add a monitor", 6) { model.addMonitor() }
        await step("add another", 6) { model.addMonitor() }
        await step("remove one") { model.removeMonitor(model.layout.placements.last!.slot) }
        await step("bigger") { var p = model.layout.placements[0]; p.width *= 1.2; model.update(p) }
        await step("other resolution") { var p = model.layout.placements[0]; p.resolution = .comfortable; model.update(p) }
        await step("other layout", 7) { model.selectLayout(model.layouts[1].id) }
        await step("pause") { model.isPaused = true }
        await step("go on") { model.isPaused = false }
        await camera.stop()
        await session.stopAndWait()
        _ = await until(5) { Displays.snapshot() == before }
        print(Displays.snapshot() == before ? "PASS displays exactly as before" : "FAIL displays differ")
        exit(0)
    }

    private func until(_ seconds: Double, _ done: () -> Bool) async -> Bool {
        let end = CACurrentMediaTime() + seconds
        while CACurrentMediaTime() < end { if done() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return done()
    }
}

/// Keeps the last picture and what `BlinkFinder` sees in all of them.
private final class Film: @unchecked Sendable {
    private let lock = NSLock()
    private var finder = BlinkFinder(), frames = 0, last: CVPixelBuffer?
    private(set) var began = 0.0
    var result: ([BlinkFinder.Event], Int) { lock.withLock { (finder.events, frames) } }
    func startOver() { lock.withLock { finder = BlinkFinder(); frames = 0; began = CACurrentMediaTime() } }

    func add(_ b: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b)
        let p = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self)
        var cells = [Float](repeating: 0, count: 160)
        for cy in 0..<10 {
            for cx in 0..<16 {
                var sum = 0, n = 0
                for y in stride(from: cy * h / 10, to: (cy + 1) * h / 10, by: 4) {
                    for x in stride(from: cx * w / 16, to: (cx + 1) * w / 16, by: 4) { sum += Int(p[y * row + x * 4 + 1]); n += 1 }
                }
                cells[cy * 16 + cx] = Float(sum) / Float(n) / 255
            }
        }
        lock.withLock { finder.add(cells, at: CACurrentMediaTime()); frames += 1; last = b }
    }

    func save(_ url: URL) {
        guard let b = lock.withLock({ last }) else { return }
        let i = CIImage(cvPixelBuffer: b)
        guard let c = CIContext().createCGImage(i, from: i.extent) else { return }
        try? NSBitmapImageRep(cgImage: c).representation(using: .png, properties: [:])?.write(to: url)
    }
}

/// A window whose text scrolls without end, so a monitor has something new in every picture.
private enum Busy {
    @MainActor static var windows: [NSWindow] = []
    @MainActor static func open(on id: CGDirectDisplayID) {
        guard let screen = Displays.screen(for: id) else { return }
        let w = NSWindow(contentRect: screen.frame.insetBy(dx: 200, dy: 120), styleMask: .borderless, backing: .buffered, defer: false)
        let text = CATextLayer()
        text.string = (0..<200).map { "\($0)  The quick brown fox jumps over the lazy dog. 0123456789" }.joined(separator: "\n")
        text.fontSize = 14
        text.contentsScale = 2
        text.foregroundColor = NSColor.black.cgColor
        text.frame = CGRect(x: 20, y: -2400, width: w.frame.width - 40, height: 3400)
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.white.cgColor
        v.layer?.masksToBounds = true
        v.layer?.addSublayer(text)
        w.contentView = v
        w.isReleasedWhenClosed = false
        w.orderFrontRegardless()
        let a = CABasicAnimation(keyPath: "position.y")
        a.byValue = 1500
        a.duration = 12
        a.autoreverses = true
        a.repeatCount = .infinity
        text.add(a, forKey: "scroll")
        windows.append(w)
    }
}
