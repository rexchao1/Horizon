import AppKit
import HorizonCore
import HorizonGlasses
import HorizonRender
import HorizonSystem
import QuartzCore
import ScreenCaptureKit

/// The real app on the real glasses, judged with nobody wearing them. See scripts/eval.sh.
///
/// Everything rests on the times macOS says pictures appeared. So it cannot see: tearing itself, only pictures that appeared between two
/// refreshes; whether the glasses begin to read at the refresh; what the glasses do afterwards; and with HORIZON_OUTPUT=placed, where macOS
/// really put a picture. Late ones count there as placed for the refresh they missed, which is the worst case; `horizon-probe hand-over` looks.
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
        model.selectLayout(MonitorLayout.one.id)
        if let n = options["start"].flatMap(Int.init) { return await starts(n, before) }
        if let l = options["look"] { return await look(before, l) }
        session.start(layout: layout, mode: .around)
        guard await until(20, { session.phase == .running }), await until(15, { session.scene.drawsWithHead }) else {
            print("FAIL did not start: \(session.phase) \(session.advice ?? "") \(session.motionAdvice ?? "")")
            await session.stopAndWait()
            exit(1)
        }
        if let advice = session.advice { print("advice: \(advice)") }
        print("start: \(session.startTimes)")
        let tried = ProcessInfo.processInfo.environment.filter { ["HORIZON_DIRECT", "HORIZON_REALTIME", "HORIZON_WARM", "HORIZON_TIMED", "HORIZON_MARGIN", "HORIZON_OUTPUT"].contains($0.key) }
        print("pacing: \(tried.isEmpty ? "as always" : tried.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " "))")
        if options["busy"] != nil { for id in session.monitorIDs.values { Busy.open(on: id) } }
        try? await Task.sleep(for: .seconds(2))
        _ = session.measure()
        let end = CACurrentMediaTime() + seconds
        var worst = 0.0, n = 0
        while CACurrentMediaTime() < end {
            let part = min(CACurrentMediaTime() + 10, end)
            var ways: [String: Int] = [:]
            while CACurrentMediaTime() < part {
                ways[session.handOver, default: 0] += 1
                try? await Task.sleep(for: .seconds(max(0.01, min(1, part - CACurrentMediaTime()))))
            }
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
            let share = f.drawn == 0 ? 0 : 100 * Double(f.missed) / Double(f.drawn)
            print("     LATE \(String(format: "%.2f", share))%, \(f.missedAgain) of \(f.missed) right after another, \(f.held) left out | passed on after \(ms(f.handed.percentile(0.5))) p99 \(ms(f.handed.percentile(0.99))) | "
                + "waited for a free picture \(ms(f.drawableWait.percentile(0.5))) p99 \(ms(f.drawableWait.percentile(0.99))) ms")
            let placed = ProcessInfo.processInfo.environment["HORIZON_OUTPUT"] == "placed"
            print("     SEAMS \(String(format: "%.1f", 100 * f.seams.share))% of \(f.seams.moved) pictures that moved over a pixel appeared while the glasses were reading, middle step \(ms(f.seams.middleStep)) px"
                + (placed ? " | \(f.repeated) refreshes showed the picture before, placed anew" : ""))
            print("     handed over: \(ways.sorted { $0.value > $1.value }.map { "\($0.value) x \($0.key)" }.joined(separator: "; "))")
            worst = max(worst, p.stillShake); n += 1
        }
        await session.stopAndWait()
        _ = await until(5) { Displays.snapshot() == before }
        print(Displays.snapshot() == before ? "PASS displays exactly as before" : "FAIL displays differ:\n\(before)\n\(Displays.snapshot())")
        exit(0)
    }

    /// Starts and stops with four monitors, for each setting of `HORIZON_TRY="listedQuiet=0;fade=0"` and for none.
    private func starts(_ n: Int, _ before: Displays.Snapshot) async {
        model.selectLayout(MonitorLayout.threeAndTop.id)
        let settings = [""] + (ProcessInfo.processInfo.environment["HORIZON_TRY"]?.split(separator: ";").map(String.init) ?? [])
        for _ in 0..<n {
            for s in settings {
                guard let t = s.isEmpty ? .current : StartTuning(s) else { print("FAIL not a setting: \(s)"); exit(2) }
                session.tuning = t
                model.start()
                let ok = await until(12) { session.isSettled && session.monitorIDs.count == 4 }
                print("\(ok ? "PASS" : "FAIL") start \(s): \(session.startTimes) | made in \(session.monitorAnswerTimes) | all \(Int(session.startTimes.milliseconds(at: CACurrentMediaTime())))")
                await session.stopAndWait()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        _ = await until(5) { Displays.snapshot() == before }
        print(Displays.snapshot() == before ? "PASS displays exactly as before" : "FAIL displays differ:\n\(before)\n\(Displays.snapshot())")
        exit(0)
    }

    /// Does what a user would do while filming the glasses' picture, and says where it blinked or jumped.
    /// Stills go to build/look. Needs the simulated glasses: filming real ones changes how macOS drives them.
    /// Steps where the picture as a whole moves or fades are judged by its pace, the others place by place.
    /// 1: everything the user does. 2: what happens to the glasses: other refresh rate, unplugged, a screen beside them, Anchor.
    /// 3: only from unplugged on.
    private func look(_ before: Displays.Snapshot, _ kind: String) async {
        let folder = URL(fileURLWithPath: "build/look", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let film = Film()
        var camera: MonitorCapture?, filmed: CGDirectDisplayID?, failed = 0
        // The glasses' display is another one after they were unplugged.
        func point() async -> Bool {
            session.refreshGlasses()
            guard let id = session.glasses?.id else { return false }
            if id == filmed, camera?.hasEnded == false { return true }
            await camera?.stop()
            let c = MonitorCapture(slot: 0, pixels: (960, 600), onFrame: { film.add($1, at: $2) })
            guard let content = try? await SCShareableContent.current, (try? await c.start(displayID: id, content: content)) != nil else { return false }
            (camera, filmed) = (c, id)
            return true
        }
        guard await point() else { print("FAIL cannot film"); exit(1) }
        let firstFilmed = filmed
        func say(_ ok: Bool, _ what: String) {
            print("\(ok ? "PASS" : "FAIL") \(what)")
            if !ok { failed += 1; print("     \(session.state)\n\(Displays.snapshot())") }
        }
        func step(_ name: String, _ seconds: Double = 1.5, black: Bool? = false, moving: Bool = false, _ act: () -> Void, _ done: () -> Bool = { true }) async {
            film.startOver(moving: moving)
            let load = ProcessLoad()
            act()
            let arrived = await until(12, done)
            try? await Task.sleep(for: .seconds(seconds))
            var l = load
            let (events, frames) = film.result, cpu = l.percentSinceLast()
            let blinks = events.filter(\.blink), jumps = events.filter { !$0.blink }
            // Unplugging ends the film, and what it shows first afterwards is another display.
            let light = film.light
            let ok = events.isEmpty && arrived && (black == nil || black == (light < 0.004))
            say(ok, "\(name): \(blinks.count) blinks, \(jumps.count) jumps"
                + (events.first.map { " (first after \(Int(($0.time - film.began) * 1000)) ms, \($0.cells) of 160 places)" } ?? "")
                + (arrived ? "" : ", NEVER GOT THERE") + ", light \(String(format: "%.3f", light)), \(frames) new pictures, cpu \(Int(cpu))%")
            if let e = events.first {
                print("     " + film.pace(around: e.time))
                film.saveStrip(around: e.time, folder.appendingPathComponent(kind + "-" + name.replacingOccurrences(of: " ", with: "-") + "-event.png"))
            }
            film.save(folder.appendingPathComponent(kind + "-" + name.replacingOccurrences(of: " ", with: "-") + ".png"))
        }
        func change(_ slot: Int, _ edit: (inout Placement) -> Void) { var p = model.layout.placements.first { $0.slot == slot }!; edit(&p); model.update(p) }
        func all() -> Bool { session.isSettled && session.monitorIDs.count == model.layout.placements.count }

        if kind != "1" { model.selectLayout(MonitorLayout.threeAndTop.id) }
        await step("start", 3, moving: true) { model.start() } _: { session.phase == .running && !session.scene.isPlacing && all() }
        guard session.phase == .running else { print("FAIL did not start: \(session.phase) \(session.advice ?? "")"); await session.stopAndWait(); exit(1) }
        print("     \(session.startTimes) | made in \(session.monitorAnswerTimes)")
        await step("nothing", 1) {}
        if kind == "1" {
            await step("add a monitor") { model.addMonitor() } _: { all() }
            await step("add another") { model.addMonitor() } _: { all() }
            await step("remove one") { model.removeMonitor(model.layout.placements.last!.slot) } _: { all() }
            await step("remove and add at once", 2) { model.addMonitor(); model.removeMonitor(1); model.addMonitor() } _: { all() }
            await monitorsShowTheirOwn(say)
            await step("bigger", 1, moving: true) { change(0) { $0.width *= 1.2 } }
            await step("other resolution") { change(0) { $0.resolution = .comfortable } } _: { all() }
            await step("ultrawide", moving: true) { change(0) { $0.reshape(.ultrawide) } } _: { all() }
            await step("ultrawide other resolution") { change(0) { $0.resolution = .standard } } _: { all() }
            await step("normal again", moving: true) { change(0) { $0.reshape(.normal) } } _: { all() }
            await step("focus another", 1, moving: true) { session.focus(1) }
            await step("focus the first", 1, moving: true) { session.focus(0) }
            await step("focus off", 1, moving: true) { session.scene.clearFocus() }
            await step("other layout", 2, moving: true) { model.selectLayout(MonitorLayout.threeAndTop.id) } _: { all() }
            for v in [0.5, 1] { await step("curve \(Int(v * 100))", 1, moving: true) { model.choose(nil); model.set(.curve, to: v); model.settle(.curve) } _: { session.scene.layout == model.shown } }
            await step("focus while curved", 1, moving: true) { session.focus(0) }
            await step("focus off while curved", 1, moving: true) { session.scene.clearFocus() }
            await step("most transparent", 1, moving: true) { model.set(.transparency, to: 1); model.settle(.transparency) }
            await step("not transparent", 1, moving: true) { model.set(.transparency, to: 0); model.settle(.transparency) }
            // The bar is a window on the monitor, so its coming is a change in one place and no blink.
            await step("bar opens", 1, moving: true) { model.bar.show(on: 0) } _: { model.bar.isOpen }
            await step("height from the bar", 1, moving: true) { model.choose(0); model.bar.open = .height; model.set(.height, to: 6); model.settle(.height) } _: { model.bar.isOpen }
            await step("bar goes by itself", 1, moving: true) {} _: { !model.bar.isOpen }
            await step("flat again", 1, moving: true) { model.choose(0); model.set(.height, to: 0); model.settle(.height); model.choose(nil); model.set(.curve, to: 0); model.settle(.curve) } _: { all() }
            await step("two layouts at once", 2, moving: true) { model.selectLayout(MonitorLayout.four.id); model.selectLayout(MonitorLayout.two.id) } _: { all() }
            await step("one above the other", 2, moving: true) { model.selectLayout(MonitorLayout.oneAbove.id) } _: { all() }
            if let a = session.monitorIDs[0], let b = session.monitorIDs[1] {
                let (p, q) = (CGDisplayBounds(a), CGDisplayBounds(b))
                say(p.minY >= q.maxY || q.minY >= p.maxY, "and so for the pointer")
            }
            await step("back to desk", 2, moving: true) { model.selectLayout(MonitorLayout.threeAndTop.id) } _: { all() }
            session.link.nod(to: 8)
            try? await Task.sleep(for: .seconds(1))
            await step("recentre", 1, moving: true) { session.recenter() }
            await step("recentre level", 1, moving: true) { session.recenter(level: true) }
            session.link.nod(to: 0)
            try? await Task.sleep(for: .seconds(1))
            await step("pause", 3, black: true) { model.isPaused = true }
            await step("paused", 3, black: true) {}
            print("     pictures while paused: \(session.captureStatistics.mapValues(\.frames))")
            await step("go on", 1) { model.isPaused = false }
            session.link.nod(to: -32)
            try? await Task.sleep(for: .milliseconds(450))
            await step("a glance down", 1, moving: true) { session.link.nod(to: 0) }
            say(!session.isAway, "a glance changes nothing")
            await step("look at the Mac", 1.5, black: true, moving: true) { session.link.nod(to: -32) } _: { session.isAway }
            await step("look up again", 1, moving: true) { session.link.nod(to: 0) } _: { !session.isAway }
            model.clearsWhenLookingAway = false
            await step("look down with that off", 1, black: nil, moving: true) { session.link.nod(to: -32) }
            say(!session.isAway, "stays when that is off")
            session.link.nod(to: 0)
            try? await Task.sleep(for: .seconds(1))
        } else {
          if kind == "2" {
            // What the simulated glasses say of themselves, not what the interface shows.
            func inGlasses(_ s: ControlWire.Setting) -> Int? { model.glassesState.settings[s] }
            _ = await until(5) { inGlasses(.brightness) != nil && inGlasses(.tint) != nil }
            model.panel.set(.brightness, to: 6)
            model.panel.set(.tint, to: 2)
            say(await until(5) { inGlasses(.brightness) == 6 && inGlasses(.tint) == 2 }, "brightness and tint set")
            session.link.nod(to: -32)
            say(await until(4) { inGlasses(.tint) == 0 }, "tint clears while looking at the Mac")
            session.link.nod(to: 0)
            say(await until(4) { inGlasses(.tint) == 2 }, "and comes back")
            session.link.nod(to: -32)
            try? await Task.sleep(for: .milliseconds(450))
            session.link.nod(to: 0)
            say(!(await until(2) { inGlasses(.tint) != 2 }), "a glance leaves the tint alone")
            for (cool, name) in [(true, "cool"), (false, "not cool")] {
                await step(name, 2, moving: true) { model.runsCool = cool } _: { session.isSettled && session.glasses.map { Displays.refreshRate($0.id) == (cool ? 60 : 120) } ?? false }
                say(await until(4) { inGlasses(.brightness) == (cool ? 4 : 6) }, "brightness \(cool ? "4" : "6 again")")
            }
            await step("a screen beside them comes and goes", 2) { Simulator.say("screen 4") } _: { true }
            _ = await until(8) { all() && Displays.online().count == before.entries.count + session.monitorIDs.count }
          }
            await step("glasses unplugged", 0.2, black: nil) { Simulator.say("unplug 3") } _: { if case .waitingForGlasses = session.phase { true } else { false } }
            let kept = session.monitorIDs
            say(await until(15) { session.phase == .running && session.isShowing }, "and back, with a picture")
            say(session.monitorIDs == kept, "the monitors stayed meanwhile")
            // A film begun at once shows the desktop under Horizon's window for good, unlike a screenshot by another process.
            try? await Task.sleep(for: .seconds(1.5))
            say(await point(), "filming the new display")
            for p in model.layout.placements {
                let size = session.monitorIDs[p.slot].map { CGDisplayBounds($0).size }
                say(size == CGSize(width: p.pointsWide, height: p.pointsHigh), "monitor \(p.slot + 1) has its size again")
            }
            await monitorsShowTheirOwn(say)
            for id in session.monitorIDs.values { Busy.open(on: id) }
            try? await Task.sleep(for: .seconds(0.5))
            let had = session.captureStatistics.mapValues(\.frames)
            try? await Task.sleep(for: .seconds(1))
            let has = session.captureStatistics.mapValues(\.frames)
            print("     pictures of each monitor in a second: \(has.map { "\($0.key + 1): \($0.value - (had[$0.key] ?? 0))" }.sorted())")
            await step("after that", 1.5) {}
            await step("anchor on in the glasses", 1.5) { Simulator.say("set 10284 0") } _: { session.scene.trackingMode == .steady && session.isSettled }
            await step("next monitor held", 1) { session.focus(1) }
            await step("anchor off", 1.5) { Simulator.say("set 10284 1") } _: { session.scene.trackingMode == .around && session.isSettled }
            await step("remove one after that") { model.removeMonitor(3) } _: { all() }
            await step("add one after that") { model.addMonitor() } _: { all() }
            print("     \(session.startTimes)")
            await monitorsShowTheirOwn(say)
            print("     again, as after unplugging and starting once more")
            await session.stopAndWait()
            model.start()
            say(await until(15, all), "starts again: \(session.startTimes)")
            await monitorsShowTheirOwn(say)
        }
        await step("stop", 0, black: nil, moving: true) { model.stop() } _: { !session.isActive }
        await camera?.stop()
        // Simulated glasses that were unplugged come back as another display to macOS.
        func same() -> Bool {
            var now = Displays.snapshot()
            for i in now.entries.indices where now.entries[i].id == filmed { now.entries[i].id = firstFilmed ?? 0 }
            return now == before
        }
        say(await until(5, same), "displays exactly as before")
        exit(failed == 0 ? 0 : 1)
    }

    /// Whether what the session shows for each monitor is that monitor: each gets another grey.
    private func monitorsShowTheirOwn(_ say: (Bool, String) -> Void) async {
        let ids = session.monitorIDs.sorted { $0.key < $1.key }
        var windows: [NSWindow] = []
        func grey(_ slot: Int) -> Double { 0.2 + 0.2 * Double(slot) }
        for (slot, id) in ids {
            let b = CGDisplayBounds(id), g = grey(slot)
            let w = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
            w.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
            w.isReleasedWhenClosed = false
            w.backgroundColor = NSColor(srgbRed: g, green: g, blue: g, alpha: 1)
            w.setFrame(NSRect(x: b.minX, y: CGDisplayBounds(CGMainDisplayID()).height - b.maxY, width: b.width, height: b.height), display: true)
            w.orderFrontRegardless()
            windows.append(w)
        }
        try? await Task.sleep(for: .milliseconds(700))
        for (slot, id) in ids {
            let seen = session.brightness(of: slot)
            say(seen.map { abs($0 - grey(slot)) < 0.05 } ?? false, "monitor \(slot + 1) shows itself (\(id)): \(seen.map { String(format: "%.2f", $0) } ?? "nothing"), is \(String(format: "%.2f", grey(slot)))")
        }
        for w in windows { w.orderOut(nil) }
        try? await Task.sleep(for: .milliseconds(300))
    }

    private func until(_ seconds: Double, _ done: () -> Bool) async -> Bool {
        let end = CACurrentMediaTime() + seconds
        while CACurrentMediaTime() < end { if done() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return done()
    }
}

/// `horizon-probe simulate-glasses`, which scripts/eval.sh runs beside the app.
private enum Simulator {
    static func say(_ line: String) {
        guard let path = ProcessInfo.processInfo.environment["HORIZON_SIMULATOR"], let f = FileHandle(forWritingAtPath: path) else { return print("FAIL no simulator to tell") }
        f.write(Data((line + "\n").utf8))
        try? f.close()
    }
}

/// Keeps the last picture and what `BlinkFinder` sees in all of them.
private final class Film: @unchecked Sendable {
    private let lock = NSLock()
    private var finder = BlinkFinder(), frames = 0, last: CVPixelBuffer?
    private(set) var began = 0.0
    var result: ([BlinkFinder.Event], Int) { lock.withLock { (finder.events, frames) } }
    /// How bright the last picture is on the whole.
    var light: Double { lock.withLock { brightness } }
    /// Every picture, small, so that a fault can be looked at.
    private var small: [(time: Double, picture: [UInt8])] = []
    private static let smallSize = (240, 150)
    private var brightness = 0.0, means: [(time: Double, light: Float)] = []
    /// When each picture near that time was shown and how bright it was, to see what kind of fault it is.
    func pace(around time: Double) -> String {
        lock.withLock { means.filter { abs($0.time - time) < 0.12 }.map { String(format: "%.0f:%.3f", ($0.time - began) * 1000, $0.light) }.joined(separator: " ") }
    }
    func startOver(moving: Bool) { lock.withLock { finder = BlinkFinder(moving: moving); means = []; small = []; frames = 0; began = CACurrentMediaTime() } }

    func add(_ b: CVPixelBuffer, at time: Double) {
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
        let mean = cells.reduce(0, +) / 160
        let (sw, sh) = Self.smallSize
        var tiny = [UInt8](repeating: 0, count: sw * sh)
        for y in 0..<sh { for x in 0..<sw { tiny[y * sw + x] = p[y * h / sh * row + x * w / sw * 4 + 1] } }
        lock.withLock { brightness = Double(mean); finder.add(cells, at: time); means.append((time, mean)); small.append((time, tiny)); frames += 1; last = b }
    }

    /// The two pictures before that time and the six from it on, below each other in two columns.
    func saveStrip(around time: Double, _ url: URL) {
        let all = lock.withLock { small }
        guard let i = all.firstIndex(where: { $0.time >= time }) else { return }
        let some = Array(all[max(0, i - 2)..<min(all.count, i + 6)]), (w, h) = Self.smallSize
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w * 2, pixelsHigh: h * 4, bitsPerSample: 8, samplesPerPixel: 1, hasAlpha: false,
                                         isPlanar: false, colorSpaceName: .deviceWhite, bytesPerRow: w * 2, bitsPerPixel: 8), let to = rep.bitmapData else { return }
        memset(to, 90, w * 2 * h * 4)
        for (k, s) in some.enumerated() { for y in 0..<h { for x in 0..<w { to[(k / 2 * h + y) * w * 2 + k % 2 * w + x] = s.picture[y * w + x] } } }
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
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
