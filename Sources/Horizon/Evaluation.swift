import AppKit
import HorizonCore
import HorizonRender
import HorizonSystem
import QuartzCore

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
        session.start(layout: layout, mode: .around)
        guard await until(20, { session.phase == .running }), await until(15, { session.scene.drawsWithHead }) else {
            print("FAIL did not start: \(session.phase) \(session.advice ?? "") \(session.motionAdvice ?? "")")
            await session.stopAndWait()
            exit(1)
        }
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
            worst = max(worst, p.stillShake); n += 1
        }
        await session.stopAndWait()
        _ = await until(5) { Displays.snapshot() == before }
        print(Displays.snapshot() == before ? "PASS displays exactly as before" : "FAIL displays differ:\n\(before)\n\(Displays.snapshot())")
        exit(0)
    }

    private func until(_ seconds: Double, _ done: () -> Bool) async -> Bool {
        let end = CACurrentMediaTime() + seconds
        while CACurrentMediaTime() < end { if done() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
        return done()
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
