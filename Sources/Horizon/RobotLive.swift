import AppKit
import HorizonCore
import HorizonGlasses
import HorizonRender
import HorizonSystem

/// The robot of docs/robot.md in the real app, with real virtual monitors, on simulated or real glasses. Only scripts/robot-live.sh starts it: that waits
/// until nobody uses the Mac, starts the app again after a step has ended it, and puts everything back.
///
/// Exit codes: 0 all done, 5 out of time, 3 someone uses the Mac, 4 start me again.
@MainActor
final class RobotLive: RobotWorld {
    /// Survives the app, so that a sequence goes on after "quit" and "kill".
    private struct Notes: Codable {
        var seed: UInt64 = 1, step = 0
        /// The wearer's own settings, and the displays, before Horizon did anything.
        var theirs: [String: Float] = [:], displays: [String] = []
        /// Seeds that are over, and those that failed.
        var done = 0, failed: [UInt64] = []
    }

    let model: AppModel
    private let folder: URL, deadline: Double, last: UInt64, given: [RobotStep]?
    private let simulator = ProcessInfo.processInfo.environment["HORIZON_SIMULATOR"]
    private var notes = Notes()
    private var isMute = false, isUnnamed = false, isOut = false, isMission = false, isLeaving = false, told = 0
    private var file: URL { folder.appending(path: "notes.json") }

    /// Settings by HORIZON_ROBOT="folder=... from=1 to=50 seconds=200", and HORIZON_ROBOT_STEPS for given ones.
    init(_ model: AppModel) {
        self.model = model
        let e = ProcessInfo.processInfo.environment
        var o: [String: String] = [:]
        for p in (e["HORIZON_ROBOT"] ?? "").split(separator: " ") { let w = p.split(separator: "=", maxSplits: 1).map(String.init); if w.count == 2 { o[w[0]] = w[1] } }
        folder = URL(fileURLWithPath: o["folder"] ?? "build/robot-live", isDirectory: true)
        deadline = CACurrentMediaTime() + (Double(o["seconds"] ?? "") ?? 200)
        given = e["HORIZON_ROBOT_STEPS"].flatMap(RobotStep.read)
        notes.seed = UInt64(o["from"] ?? "") ?? 1
        last = given == nil ? UInt64(o["to"] ?? "") ?? 50 : notes.seed
        if let d = try? Data(contentsOf: file), let n = try? JSONDecoder().decode(Notes.self, from: d) {
            notes = n
            // Another simulator, so the sequence that was cut off begins anew.
            if o["fresh"] != nil { notes.step = 0 }
        }
    }

    /// What nobody can do by program, or what would lock the Mac, is left out: lid, sleep, another main display, permissions, a refusal of macOS.
    /// On real glasses also everything the wearer does in their menu or with the cable.
    private var can: Set<RobotStep.Kind> {
        let hands: Set<RobotStep.Kind> = [.start, .stop, .escape, .pause, .quit, .kill, .layout, .add, .remove, .shape, .resolution, .curve, .lean, .height, .size, .drag, .drop, .tidy, .undo, .redo,
                                          .focus, .next, .recenter, .level, .cool, .keepsLight, .takesButtons, .movesPointer, .brightness, .tint, .bar, .wake, .pointer, .mission, .full, .wait, .settle]
        let glasses: Set<RobotStep.Kind> = [.look, .mode, .ultrawide, .screen, .press, .unplug, .plug, .dropLink, .silent, .refuse, .slow, .answers, .unnamed, .beside]
        return simulator == nil ? hands : hands.union(glasses)
    }

    // MARK: The run

    func run() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        model.session.reports = false
        await pause(4)
        while notes.seed <= last {
            let steps = given ?? RobotStep.sequence(seed: notes.seed, bursts: 3, only: can)
            if notes.step == 0 {
                await makeWhole()
                notes.theirs = await settings() ?? [:]
                notes.displays = displays()
                print("SEED \(notes.seed): \(RobotStep.write(steps))")
            }
            if let f = await go(steps) {
                print("FAIL seed \(notes.seed) \(f)\n     \(RobotStep.write(Array(steps.prefix(f.step + 1))))\n     \(model.session.state)")
                Events.note("robot found something")
                notes.failed.append(notes.seed)
                // From a clean start, whatever it was.
                await model.session.stopAndWait()
            }
            notes.done += 1
            notes.seed += 1
            notes.step = 0
            save()
            if CACurrentMediaTime() > deadline { break }
        }
        let isOver = notes.seed > last
        await leave(isOver ? "\(notes.done) seeds done, failed: \(notes.failed)" : "time is up, next is seed \(notes.seed)", isOver ? 0 : 5)
    }

    private func go(_ steps: [RobotStep]) async -> RobotRun.Failure? {
        let run = RobotRun(world: self)
        // The last two are the same for all: everything as before.
        let all = steps + [.init(.stop), .init(.settle)]
        while notes.step < all.count {
            let i = notes.step, s = all[i]
            notes.step += 1
            save()
            print(String(format: "  %6.1f %d %@", CACurrentMediaTime(), i, s.description))
            if s.kind == .settle { if let f = await run.settle(i) { return f } } else if s.kind == .wait { await pause(Double(s.n) / 1000) } else if can.contains(s.kind) { await perform(s) }
            if i == steps.count - 1 { await makeWhole() }
        }
        return nil
    }

    private func save() { try? JSONEncoder().encode(notes).write(to: file, options: .atomic) }

    private func leave(_ why: String, _ code: Int32) async -> Never {
        print(why)
        isLeaving = true
        await makeWhole()
        await model.quit()
        exit(code)
    }

    /// Someone uses the Mac: at once, and the sequence begins anew next time. Moving the pointer by program does not count as use.
    private func watchForPeople() async {
        guard !isLeaving, let any = CGEventType(rawValue: ~0), CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: any) < 2 else { return }
        notes.step = 0
        save()
        await leave("STOPPED: someone uses the Mac", 3)
    }

    func pause(_ seconds: Double) async {
        let end = CACurrentMediaTime() + seconds
        repeat {
            await watchForPeople()
            try? await Task.sleep(for: .seconds(max(0.001, min(0.25, end - CACurrentMediaTime()))))
        } while CACurrentMediaTime() < end
    }

    // MARK: Steps

    /// To `horizon-probe simulate-glasses`.
    private func say(_ line: String) {
        guard let simulator, let f = FileHandle(forWritingAtPath: simulator) else { return }
        try? f.write(contentsOf: Data((line + "\n").utf8))
        try? f.close()
    }
    /// In the glasses' own menu.
    private func turn(_ id: Int, _ v: Float) { say("set \(id) \(v)"); notes.theirs["\(id)"] = v; save() }

    func perform(_ s: RobotStep) async {
        await watchForPeople()
        let n = s.n
        switch s.kind {
        case .quit:
            await model.quit()
            exit(4)
        case .kill: kill(getpid(), SIGKILL)
        case .mode: if !isOut { turn(10284, Float(n)) }
        case .ultrawide:
            guard !isOut, notes.theirs["10278"] != Float(n) else { return }
            turn(10278, Float(n))
            if n == 0 { turn(10284, 0) }
        case .screen: if !isOut { turn(0x289E, min(Float(n) / 100, 1.2)) }
        case .press: say("press \(n)")
        case .unplug: isOut = true; say("out")
        case .plug: isOut = false; say("in")
        case .dropLink: say("drop")
        case .silent: isMute = true; say("hush silent")
        case .refuse: isMute = true; say("hush refuse")
        case .answers: isMute = false; say("hush"); say("slow 2")
        case .slow: say("slow \(n)")
        case .unnamed: isUnnamed = true; say("unnamed")
        case .beside: say("beside \(n)")
        case .look: model.session.link.nod(to: n == 1 ? -38 : n == 3 ? 35 : 0)
        case .brightness, .tint:
            let setting: ControlWire.Setting = s.kind == .tint ? .tint : .brightness
            guard model.panel.values[setting] != nil, !isMute, !isOut else { return }
            _ = RobotHands.perform(s, model)
            notes.theirs["\(setting.rawValue)"] = Float(n)
        case .wake: NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        case .pointer:
            let all = model.session.monitorIDs.sorted { $0.key < $1.key }.map(\.value)
            let id = n == 0 ? CGMainDisplayID() : n == 5 ? model.session.glasses?.id : n <= all.count ? all[n - 1] : nil
            if let id { let b = CGDisplayBounds(id); CGWarpMouseCursorPosition(CGPoint(x: b.midX, y: b.midY)); CGAssociateMouseAndMouseCursorPosition(1) }
        case .mission: await mission(n == 1)
        case .full:
            // Horizon's own window stands in for any app.
            guard let w = NSApp.windows.first(where: { $0.styleMask.contains(.titled) && $0.isVisible }), w.styleMask.contains(.fullScreen) != (n == 1) else { return }
            w.toggleFullScreen(nil)
        default: _ = RobotHands.perform(s, model)
        }
    }

    /// The app of that name opens it, and closes it when opened again.
    private func mission(_ on: Bool) async {
        guard on != isMission else { return }
        isMission = on
        _ = try? await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Mission Control.app"), configuration: .init())
    }

    private func makeWhole() async {
        await mission(false)
        for s in ["answers", "ultrawide 0", "beside 0", "look 0", "full 0", "plug"] { if let s = RobotStep(s), can.contains(s.kind) { await perform(s) } }
        await pause(3)
    }

    // MARK: What is seen

    /// What the glasses themselves say, by the number that sets it.
    private func settings() async -> [String: Float]? {
        guard simulator != nil else {
            // Real ones are asked through the link, which reads everything again every five seconds.
            let s = model.glassesState
            guard s.link == .connected else { return nil }
            return Dictionary(uniqueKeysWithValues: s.settings.map { ("\($0.key.rawValue)", $0.key == .screenSize ? Float($0.value) / 100 : Float($0.value)) })
        }
        told += 1
        let answer = folder.appending(path: "glasses.txt")
        say("tell \(answer.path) \(told)")
        for _ in 0..<50 {
            if let lines = try? String(contentsOf: answer, encoding: .utf8).split(separator: "\n"), lines.first == "\(told)" {
                return Dictionary(uniqueKeysWithValues: lines.dropFirst().compactMap { l in let w = l.split(separator: " "); return w.count == 2 ? Float(w[1]).map { (String(w[0]), $0) } : nil })
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }
    private func displays() -> [String] { Displays.snapshot().entries.map { "\($0.id) \($0.bounds) \($0.mode) \($0.mirrors)" } }

    private var seen: [String: Float]?
    func look() async { seen = await settings() }

    var outside: RobotOutside {
        var o = RobotOutside()
        let s = model.session, facts = Displays.facts()
        o.hasGlasses = GlassesMatcher.find(in: facts) != nil
        o.monitors = Set(facts.filter(\.isHorizon).map(\.id))
        o.waiting = o.monitors.isEmpty ? [] : s.keptOff
        o.monitors.formUnion(o.waiting)
        o.requests = Displays.requests
        o.isMute = isMute || isOut || seen == nil
        o.hasMotion = s.pose.isReady && s.pose.age < 0.3
        o.looksAway = s.isAway
        if let v = seen {
            let mode = v["10284"]
            o.glassesTurn = v["10278"] == 1 || mode == 0
            o.isSideView = mode == 2
            o.screenSize = v["\(0x289E)"].map { Int(($0 * 100).rounded()) }
            for (id, was) in notes.theirs where !(isUnnamed && id == "10284") { if let is_ = v[id], abs(is_ - was) > 0.004 { o.notGivenBack.append("\(id) is \(is_), was \(was)") } }
        }
        // As macOS sees the window, not as Horizon believes it to be.
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        if let g = s.glasses {
            let b = Displays.bounds(g.id)
            let covers = windows.contains { w in
                guard w[kCGWindowOwnerPID as String] as? pid_t == getpid(), w[kCGWindowAlpha as String] as? Double == 1, let r = (w[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }) else { return false }
                return r == b
            }
            if covers { o.pictureOn = g.id }
        }
        if s.window != nil {
            let lit = s.scene.frame(at: CACurrentMediaTime() + 0.012).panels.filter { $0.opacity > 0.9 }
            (o.isLit, o.shown) = (!lit.isEmpty, lit.count)
        }
        // Only once the same displays are there: macOS places them anew whenever one comes or goes.
        let now = displays(), ids = { (d: [String]) in Set(d.compactMap { $0.split(separator: " ").first }) }
        if !s.isActive, ids(now) == ids(notes.displays), now != notes.displays { o.changed = now.filter { !notes.displays.contains($0) } }
        return o
    }
}
