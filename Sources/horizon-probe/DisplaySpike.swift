import AppKit
import HorizonCore
import HorizonRender
import HorizonSystem
import QuartzCore

/// Creates real virtual monitors, puts a moving test window on each, captures them, checks
/// each stream shows its own monitor, draws them offscreen, and proves everything is undone.
@MainActor
final class DisplaySpike {
    private final class Shared: @unchecked Sendable {
        let lock = NSLock()
        var colours: [Int: (Int, Int, Int)] = [:]
        var errors: [String] = []
    }

    static let colours: [(CGFloat, CGFloat, CGFloat)] = [(0.8, 0.1, 0.1), (0.1, 0.7, 0.1), (0.1, 0.2, 0.9), (0.8, 0.7, 0.1)]

    func run() async throws {
        let count = min(max(Int(option("count") ?? "1")!, 1), Slots.maximum)
        let hiDPI = flag("hidpi"), seconds = Double(option("seconds") ?? "6")!, cycles = Int(option("cycles") ?? "1")!
        let before = Displays.snapshot()
        print("Before:\n\(before)")
        let compositor = try Compositor()
        for cycle in 1...cycles {
            print("— Cycle \(cycle): \(count) monitor(s)\(hiDPI ? ", HiDPI" : "")")
            try await one(count: count, hiDPI: hiDPI, seconds: seconds, compositor: compositor, before: before)
        }
        try? await Task.sleep(for: .seconds(1))
        let after = Displays.snapshot()
        print("After:\n\(after)")
        print(after == before ? "RESTORED: displays are exactly as before." : "NOT RESTORED: displays differ.")
        if after != before { exit(3) }
    }

    private func one(count: Int, hiDPI: Bool, seconds: Double, compositor: Compositor, before: Displays.Snapshot) async throws {
        let monitors = VirtualMonitors(), tuning = StartTuning.current, keeper = ArrangementKeeper(tuning)
        print("  Settings: \(tuning)")
        var times = Timeline(at: CACurrentMediaTime())
        func mark(_ name: String) { times.mark(name, at: CACurrentMediaTime()) }
        // The same steps as Session.perform, so that what is measured here is what the app does.
        let mayRecord = ScreenRecording.isAllowed
        if mayRecord { Task { _ = try? await SCShareable.content() } }
        try await monitors.create((0..<count).map { .init(slot: $0, resolution: .standard, sharp: hiDPI) }, tuning: tuning, limit: 4.5)
        mark("created")
        let early = mayRecord && tuning.earlyContent > 0 ? Task { try await SCShareable.content() } : nil
        try await Displays.waitUntilQuiet(tuning.listedQuiet, limit: 1000, poll: tuning.poll)

        let layout = MonitorLayout(name: "spike", placements: Array(MonitorLayout.presets[1].placements.prefix(count)))
        let real = before.entries.map(\.bounds)
        let main = CGDisplayBounds(before.main)
        let plan = Arrangement.plan(placements: layout.placements, main: main, others: real.filter { $0 != main })
        var modesChanged = false
        func arrange() throws {
            var change = Displays.Change(), expected = Displays.places(monitors.ids.values)
            for (slot, id) in monitors.ids {
                change.origins[id] = plan.origins[slot]
                if let m = monitors.modeChange(Placement(slot: slot, yaw: 0, pitch: 0), sharp: hiDPI) {
                    change.modes[id] = m
                    modesChanged = true
                    expected[id] = DisplayPlace(bounds: CGRect(x: 0, y: 0, width: m.offer.width, height: m.offer.height), pixelsWide: m.offer.pixelWidth)
                    print("  Monitor \(slot + 1) opened in another mode; changing it")
                }
                expected[id]?.bounds.origin = plan.origins[slot]!
            }
            try Displays.apply(change)
            keeper.arranged(expected)
        }
        try arrange()
        mark("arranged")

        let shared = Shared()
        var captures: [Int: MonitorCapture] = [:]
        func settle() async throws {
            let held = try await keeper.settle {
                mark("macOS overrode it, arranging again")
                try arrange()
            }
            mark(held ? "arrangement holds" : "ARRANGEMENT NOT AS PLANNED")
        }
        func startStreams() async throws {
            var content = modesChanged ? nil : try? await early?.value
            if !Set(content?.displays.map(\.displayID) ?? []).isSuperset(of: monitors.ids.values) {
                content = try await SCShareable.content()
                mark("asked again what can be recorded")
            }
            for (slot, id) in monitors.ids {
                captures[slot] = MonitorCapture(slot: slot, pixels: monitors.pixels(slot: slot)!, onFrame: { slot, buffer, _ in
                    shared.lock.withLock { shared.colours[slot] = centre(buffer) }
                    compositor.update(slot: slot, pixelBuffer: buffer)
                }, onStop: { slot, error in shared.lock.withLock { shared.errors.append("monitor \(slot + 1): \(error.localizedDescription)") } })
                if tuning.streams != .parallel { try await captures[slot]!.start(displayID: id, content: content!) }
            }
            if tuning.streams == .parallel {
                let all = captures, ids = monitors.ids, known = content!
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for (slot, c) in all { group.addTask { try await c.start(displayID: ids[slot]!, content: known) } }
                    try await group.waitForAll()
                }
            }
            mark("streams started")
        }
        // Without permission everything up to here can still be checked, and so can --hang.
        if mayRecord, !flag("hang") {
            let settled = Task { try await settle() }
            try await startStreams()
            try await settled.value
            for (slot, c) in captures { if let p = monitors.pixels(slot: slot) { c.setPixels(p) } }
            let end = CACurrentMediaTime() + tuning.pictureLimit / 1000
            while captures.values.contains(where: { $0.statistics.frames == 0 }), CACurrentMediaTime() < end { try await Task.sleep(for: .milliseconds(5)) }
            mark(captures.values.contains { $0.statistics.frames == 0 } ? "A MONITOR SENT NO PICTURE" : "every first picture")
        } else { try await settle() }
        print("  START \(times)")
        print("  Each monitor, made + set up: \(monitors.answerTimes.sorted { $0.key < $1.key }.map { "\($0.key + 1): \($0.value)" }.joined(separator: ", "))")
        print("  Offers: \(Displays.modes(of: monitors.ids[0]!).joined(separator: ", "))")
        let shown = times.marks.count
        try await keeper.watch(while: { true }) {
            mark("macOS overrode it, arranging again")
            try arrange()
        }
        print("  \(f(tuning.watch / 1000, 1)) s later: arrangement \(keeper.isAsPlanned ? "as planned" : "NOT as planned"), overridden late \(times.marks.count - shown) time(s)\(times.marks.count > shown ? ": \(times)" : "")")
        print("  Arranged:\n\(Displays.snapshot())")
        for (slot, id) in monitors.ids {
            if CGDisplayBounds(id).origin != plan.origins[slot]! { print("  NOTE monitor \(slot + 1): asked \(plan.origins[slot]!), got \(CGDisplayBounds(id).origin)") }
            let m = CGDisplayCopyDisplayMode(id)
            print("  Monitor \(slot + 1): \(m?.width ?? 0)x\(m?.height ?? 0) pt, \(m?.pixelWidth ?? 0)x\(m?.pixelHeight ?? 0) px @\(f(m?.refreshRate ?? 0, 0))")
        }
        for e in before.entries where Displays.snapshot().entries.first(where: { $0.id == e.id }) != e { print("  NOTE existing display \(e.id) changed while running") }
        if CGMainDisplayID() != before.main { print("  NOTE the main display changed") }

        if flag("hang") {
            print("  Hanging with monitors up; kill -9 \(getpid()) to test crash cleanup.")
            try await Task.sleep(for: .seconds(120))
        }

        guard mayRecord else { throw SystemError("Screen recording is not allowed for this process.") }
        var windows: [NSWindow] = []
        for (slot, id) in monitors.ids {
            guard let screen = Displays.screen(for: id) else { throw SystemError("No screen for monitor \(slot + 1).") }
            windows.append(testWindow(slot: slot, screen: screen))
        }
        try? await Task.sleep(for: .seconds(1))

        // All streams at full rate, drawing at 120 Hz.
        captures.values.forEach { $0.resetStatistics() }
        try await measure("All at 60", seconds, layout, compositor, captures)
        for (slot, c) in shared.lock.withLock({ shared.colours }).sorted(by: { $0.key < $1.key }) {
            let want = Self.colours[slot]
            let ok = abs(Double(c.0) - want.0 * 255) < 40 && abs(Double(c.1) - want.1 * 255) < 40 && abs(Double(c.2) - want.2 * 255) < 40
            print("  Monitor \(slot + 1) stream shows its own monitor: \(ok ? "yes" : "NO, got \(c)")")
        }
        // Only the first in view; the rest at the trickle rate.
        if count > 1 {
            for (slot, c) in captures where slot != 0 { c.setRate(1) }
            try? await Task.sleep(for: .milliseconds(500))
            captures.values.forEach { $0.resetStatistics() }
            try await measure("One in view", seconds, layout, compositor, captures)
            let t = CACurrentMediaTime()
            let version = captures[1]!.statistics.frames
            captures[1]!.setRate(60)
            while captures[1]!.statistics.frames < version + 2, CACurrentMediaTime() - t < 3 { try? await Task.sleep(for: .milliseconds(2)) }
            print("  Raising a hidden monitor back to 60: \(f((CACurrentMediaTime() - t) * 1000, 0)) ms to its second fresh frame")
        }
        // Nothing moving anywhere.
        windows.forEach { ($0.contentView as? TestPattern)?.stop() }
        try? await Task.sleep(for: .milliseconds(500))
        captures.values.forEach { $0.resetStatistics() }
        try await measure("Static content", min(seconds, 4), layout, compositor, captures)
        shared.lock.withLock { shared.errors.forEach { print("  STREAM ERROR \($0)") } }

        let stopping = CACurrentMediaTime()
        await withTaskGroup(of: Void.self) { group in for c in captures.values { group.addTask { await c.stop() } } }
        print("  Streams stopped in \(f((CACurrentMediaTime() - stopping) * 1000, 0)) ms")
        windows.forEach { $0.close() }
        let t = CACurrentMediaTime()
        await monitors.removeAll(tuning: tuning)
        compositor.removeAllPictures()
        print("  Removed in \(f((CACurrentMediaTime() - t) * 1000, 0)) ms")
        try? await Task.sleep(for: .seconds(1))
    }

    private func measure(_ name: String, _ seconds: Double, _ layout: MonitorLayout, _ compositor: Compositor, _ captures: [Int: MonitorCapture]) async throws {
        let scene = SpatialScene(layout: layout, optics: .xreal1S)
        let target = compositor.makeOffscreenTarget(optics: .xreal1S)!
        var load = ProcessLoad(), gpu = Timings()
        let uploads = compositor.uploadCount, began = CACurrentMediaTime()
        while CACurrentMediaTime() - began < seconds {
            let t = CACurrentMediaTime()
            let b = compositor.queue.makeCommandBuffer()!
            compositor.encode(into: target, buffer: b, panels: scene.panels(at: t), head: glance(t), optics: .xreal1S)
            b.commit()
            await b.completed()
            gpu.add((b.gpuEndTime - b.gpuStartTime) * 1000)
            let left = 1.0 / 120 - (CACurrentMediaTime() - t)
            if left > 0 { try await Task.sleep(for: .seconds(left)) }
        }
        let took = CACurrentMediaTime() - began
        print("  [\(name)] CPU \(f(load.percentSinceLast(), 1))% of a core, \(f(ProcessLoad.residentMegabytes(), 0)) MB, \(f(Double(compositor.uploadCount - uploads) / took, 1)) pictures/s")
        line("GPU draw", gpu)
        for (slot, c) in captures.sorted(by: { $0.key < $1.key }) {
            let s = c.statistics
            print("  Monitor \(slot + 1): \(f(Double(s.frames) / took, 1)) frames/s")
            if s.frames > 5 { line("  capture delay", s.delay); line("  shown apart", s.shownInterval); line("  arrived apart", s.interval); line("  our handling", s.handling) }
        }
    }

    private func testWindow(slot: Int, screen: NSScreen) -> NSWindow {
        let size = NSSize(width: 900, height: 600)
        let frame = NSRect(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2, width: size.width, height: size.height)
        let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.ignoresMouseEvents = true
        w.colorSpace = .sRGB
        let c = Self.colours[slot]
        w.contentView = TestPattern(colour: NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1))
        w.setFrame(frame, display: true)
        w.orderFrontRegardless()
        return w
    }
}

private final class TestPattern: NSView {
    private let bar = CALayer()
    private var timer: Timer?
    private var step: CGFloat = 0

    init(colour: NSColor) {
        super.init(frame: .zero)
        wantsLayer = true
        layer!.backgroundColor = colour.cgColor
        bar.backgroundColor = .white
        layer!.addSublayer(bar)
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.step = (self.step + 7).truncatingRemainder(dividingBy: 860)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.bar.frame = CGRect(x: self.step, y: 40, width: 40, height: 120)
                CATransaction.commit()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }
    func stop() { timer?.invalidate() }
}

/// Average-free centre pixel as RGB.
private func centre(_ b: CVPixelBuffer) -> (Int, Int, Int) {
    CVPixelBufferLockBaseAddress(b, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
    let p = CVPixelBufferGetBaseAddress(b)! + CVPixelBufferGetHeight(b) / 2 * CVPixelBufferGetBytesPerRow(b) + CVPixelBufferGetWidth(b) / 2 * 4
    let v = p.assumingMemoryBound(to: UInt8.self)
    return (Int(v[2]), Int(v[1]), Int(v[0]))
}
