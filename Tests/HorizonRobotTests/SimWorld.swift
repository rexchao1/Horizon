import AppKit
import HorizonCore
@testable import HorizonGlasses
import HorizonGlassesSimulator
@testable import HorizonRender
import HorizonSystem
import XCTest
@testable import Horizon

/// Settings that are gone with the test.
private final class Notes: UserDefaults {
    private var kept: [String: Any] = [:]
    override func object(forKey k: String) -> Any? { kept[k] }
    override func set(_ v: Any?, forKey k: String) { kept[k] = v }
    override func set(_ v: Bool, forKey k: String) { kept[k] = v }
    override func set(_ v: Int, forKey k: String) { kept[k] = v }
    override func set(_ v: Double, forKey k: String) { kept[k] = v }
    override func removeObject(forKey k: String) { kept[k] = nil }
    override func bool(forKey k: String) -> Bool { kept[k] as? Bool ?? false }
    override func double(forKey k: String) -> Double { kept[k] as? Double ?? 0 }
    override func string(forKey k: String) -> String? { kept[k] as? String }
    override func dictionary(forKey k: String) -> [String: Any]? { kept[k] as? [String: Any] }
}

/// In place of Horizon's window on the glasses.
@MainActor
private final class SimWindow: PictureWindow {
    static var all: [SimWindow] = []
    let displayID: CGDirectDisplayID
    var alphaValue: CGFloat = 1, rests = false
    let statistics = FrameStatistics()
    private let mac: SimMac, clock: SimClock, draw: (Double) -> FrameInput, onShown: (Double) -> Void
    private(set) var covered: CGRect, isUp = false, last: FrameInput?, frames = 0

    init(_ id: CGDirectDisplayID, _ mac: SimMac, _ draw: @escaping (Double) -> FrameInput, _ onShown: @escaping (Double) -> Void) {
        (displayID, self.mac, clock, self.draw, self.onShown) = (id, mac, mac.clock, draw, onShown)
        covered = mac.facts(id)?.bounds ?? .zero
    }
    func resetStatistics() {}
    func bringUp() { isUp = true; Self.all.append(self); picture() }
    func takeDown() { isUp = false; Self.all.removeAll { $0 === self } }
    func cover(_ b: CGRect) { covered = b }
    func cover(_ s: NSScreen) { covered = mac.facts(displayID)?.bounds ?? covered }
    func fade(to alpha: CGFloat, over seconds: Double) { clock.after(seconds) { [weak self] in self?.alphaValue = alpha } }
    func appear(over seconds: Double) async {
        do { try await Clock.sleep(for: .milliseconds(60 + seconds * 1000)) } catch { return }
        alphaValue = 1
    }
    private func picture() {
        clock.after(0.05) { [weak self] in
            guard let self, isUp else { return }
            if mac.online.contains(displayID) {
                last = draw(clock.now + 0.012)
                frames += 1
                if frames > 1 { onShown(clock.now) }
            }
            picture()
        }
    }
    var state: String { "on \(displayID) covering \(covered) alpha \(alphaValue)" }
    var handOver: String { "nowhere" }
}

/// Horizon as it is, on a Mac and glasses that are not there.
@MainActor
final class SimWorld: RobotWorld {
    let clock = SimClock(), glasses = FakeGlasses(byHand: ())
    private(set) var mac: SimMac
    private(set) var model: AppModel
    private let notes = Notes(suiteName: "app.horizon.robot")!, folder = FileManager.default.temporaryDirectory.appending(path: "horizon-robot-\(UUID().uuidString)")
    private var isUnnamed = false, isUncertain = false, isSilent = false, isRefusing = false
    /// The way to the glasses, asked for on another thread while the main one waits.
    private final class Line { var isLinked = true, isDying = false, isRefusing = false, wasUnnamed = false; var mac: SimMac?; let glasses: FakeGlasses; init(_ g: FakeGlasses) { glasses = g } }
    private let line: Line
    private var isLinked: Bool { get { line.isLinked } set { line.isLinked = newValue } }
    /// What the wearer has chosen in the glasses' menu or in Horizon, by the number that sets it.
    private var theirs: [Int: Float] = [:]
    private static let mode = 10284, ultrawide = 10278, stereo = 10274, size = 0x289E, brightness = 10012, tint = 10023
    /// All that may be sent, written out once more so that a mistake in `ControlWire` shows.
    private static let allowed: Set<Int> = [10000, 0x271D, 0x271F, 10273, 10277, 10404, 10421, 10011, 10022, 10271, 0x28A6, 10246, 10008, 10121, 10218, 0x289C, 0x289D, 0x289F, 0x28A0,
                                            0x2829, 10284, 10279, 10012, 10023, 10272, 10278, 0x28A7, 10247, 10009, 10274, 0x289E, 0x28A1]
    private static let compositor = try! Compositor()

    init(seed: UInt64, calm: Bool = false) {
        _ = SimClock.install
        SimWindow.all = []
        line = Line(glasses)
        mac = SimMac(clock, seed: seed)
        mac.isCalm = calm
        Clock.standIn = clock
        Displays.standIn = mac
        glasses.now = { [unowned clock] in clock.now }
        glasses.use(FakeGlasses.settings1S)
        glasses.busyFor = 4
        clock.glasses = [glasses]
        model = Self.launch(folder, notes)
        connect()
        for s in [Self.mode, Self.ultrawide, Self.stereo, Self.size, Self.brightness, Self.tint] { theirs[s] = glasses.value(s) }
        glasses.turn(Self.mode, to: seed % 3 == 0 ? 1 : 0)
        theirs[Self.mode] = glasses.value(Self.mode)
        if seed % 7 != 0 { mac.plug(wide: false, mirrored: seed % 5 == 0) }
        model.connectGlasses()
    }

    private static func launch(_ folder: URL, _ notes: UserDefaults) -> AppModel {
        Session.sharedCompositor = compositor
        let m = try! AppModel(directory: folder, defaults: notes)
        m.session.reports = false
        return m
    }
    private func connect() {
        let mac = mac
        mac.onChange = { NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil) }
        StandInWindow.make = { id, draw, shown in SimWindow(id, mac, draw, shown) }
        Marker.standIn = { id, colours in MainActor.assumeIsolated { mac.mark(id, colours?.fields) } }
        line.mac = mac
        ControlSocket.standIn = { [line] in
            guard line.mac?.glasses != nil, line.isLinked, !line.isDying else { throw ControlError(message: "not there", noNetwork: true) }
            // Refusing from the first word on, they are glasses that do not name their mode.
            if line.isRefusing { line.wasUnnamed = true }
            return line.glasses.connect()
        }
    }

    func pause(_ seconds: Double) async { try? await Clock.sleep(for: .milliseconds(seconds * 1000)) }

    // MARK: Steps

    /// In the glasses' own menu.
    private func turn(_ s: Int, _ v: Float) {
        guard glasses.value(s) != v else { return }
        glasses.turn(s, to: v)
        theirs[s] = v
    }
    private func turnMode(_ n: Int) {
        // Away from Horizon's Follow and back to it before Horizon has looked: nobody can tell.
        if n == 1, model.glassesState.borrowed[.spaceMode] != nil { isUncertain = true }
        // The guardian is just putting back what it was told.
        if clock.now - killed < 5 { isUncertain = true }
        turn(Self.mode, Float(n))
    }
    private func again(wide: Bool) {
        mac.unplug()
        clock.after(1.5) { [self] in mac.plug(wide: wide, mirrored: false) }
    }
    private var isWide: Bool { glasses.value(Self.ultrawide) == 1 || glasses.value(Self.stereo) == 1 }

    /// What was chosen in Horizon a moment before the glasses stopped listening may or may not have reached them.
    private var flatSize: Float = 1, killed = -100.0
    private var justSet: [Int: Double] = [:]
    private static let interrupts: Set<RobotStep.Kind> = [.unplug, .dropLink, .silent, .refuse, .quit, .kill, .ultrawide, .stereo, .sleep, .unnamed]
    /// Cables and lids take their time, however fast someone is.
    private static let slow: Set<RobotStep.Kind> = [.unplug, .plug, .plugMirrored, .lid, .beside]

    func perform(_ s: RobotStep) async {
        if Self.interrupts.contains(s.kind) { for (id, at) in justSet where clock.now - at < 5 { theirs[id] = nil } }
        if Self.slow.contains(s.kind) { await pause(0.3) }
        await act(s)
    }
    private func act(_ s: RobotStep) async {
        let n = s.n
        switch s.kind {
        case .brightness, .tint:
            let id = s.kind == .tint ? Self.tint : Self.brightness
            guard model.panel.values[s.kind == .tint ? .tint : .brightness] != nil, !isSilent, !isRefusing, mac.glasses != nil, isLinked else { return }
            _ = RobotHands.perform(s, model)
            theirs[id] = Float(n)
            justSet[id] = clock.now
        case .quit:
            await model.quit()
            await replace()
        case .kill: await kill()
        case .menu: model.menu.pretends = n == 1
        case .mode:
            guard mac.glasses != nil else { return }
            turnMode(n)
        case .ultrawide:
            guard mac.glasses != nil, glasses.value(Self.ultrawide) != Float(n) else { return }
            turn(Self.ultrawide, Float(n))
            if n == 1 { flatSize = theirs[Self.size] ?? 1; theirs[Self.size] = glasses.value(Self.size) } else { theirs[Self.size] = flatSize }
            // Turning it off leaves them in Anchor (decisions.md 4a).
            if n == 0 { turn(Self.mode, 0) }
            again(wide: isWide)
        case .stereo:
            guard mac.glasses != nil, glasses.value(Self.stereo) != Float(n) else { return }
            turn(Self.stereo, Float(n))
            again(wide: isWide)
        case .screen: if mac.glasses != nil { turn(Self.size, min(Float(n) / 100, glasses.value(Self.ultrawide) == 1 ? 1.2 : 1.3)) }
        case .press:
            guard mac.glasses != nil else { return }
            glasses.press(UInt8(n), down: true)
            await pause(0.1)
            glasses.press(UInt8(n), down: false)
            // One of theirs switches between Follow and Anchor, as long as they handle it themselves.
            if n == 1, glasses.sceneModes.last ?? 0 == 0 { turnMode(glasses.value(Self.mode) == 1 ? 0 : 1) }
        case .unplug: mac.unplug(); glasses.drop()
        case .plug, .plugMirrored: mac.plug(wide: isWide, mirrored: s.kind == .plugMirrored)
        case .dropLink:
            isLinked = false
            glasses.drop()
            clock.after(2) { [self] in isLinked = true }
        case .silent: isSilent = true; glasses.hush(.silent)
        case .refuse:
            if model.glassesState.settings[.spaceMode] == nil { line.wasUnnamed = true }
            isRefusing = true; line.isRefusing = true; glasses.hush(.refuse)
        case .slow: glasses.delay = Double(n) / 1000
        case .answers: (isSilent, isRefusing, line.isRefusing) = (false, false, false); glasses.hush(nil); glasses.delay = 0.002
        case .noMotion: mac.hasMotion = false
        case .motion: mac.hasMotion = true
        case .look: mac.goal = [(0, 0), (0, -38), (100, 0), (0, 35)][n % 4]
        case .lid: mac.lid(closed: n == 1)
        case .beside: mac.beside(n == 1)
        case .besideMode:
            let isNew = mac.hasBeside && mac.besideIsLarge != (n == 1)
            mac.besideIsLarge = n == 1
            if isNew { mac.userChanges() }
        case .main:
            let isNew = mac.hasBeside && mac.mainIsBeside != (n == 1)
            mac.mainIsBeside = n == 1
            if isNew { mac.userChanges() }
        case .sleep:
            // What the glasses do then is not known: like a lost link, and every recording ends.
            for _ in 0..<mac.recording { mac.endStream(0) }
            glasses.drop()
            mac.rearrange(after: 0.5, always: true)
            clock.after(1) { NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil) }
        case .wake: NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        case .rearrange: mac.rearrange()
        case .takeMonitor: let all = mac.monitors.sorted(); if n < all.count { mac.take(all[n], byItself: true) }
        case .endStream: mac.endStream(n)
        case .refuseChange: mac.refusals = n
        case .refuseMonitor: mac.monitorRefusals = n
        case .lateMonitor: mac.lateness = Double(n)
        case .mirrorMonitor: mac.mirrorsNext = true
        case .answerMac: mac.answer()
        case .unnamed:
            // Other glasses, so not in the middle of a session.
            if model.session.isActive { return }
            isUnnamed = true; glasses.on(10421, .refuse); glasses.drop()
        case .pointer:
            let all = mac.monitors.subtracting(mac.waiting).sorted()
            if n == 0 { mac.move(to: mac.main) } else if n == 5 { if let g = mac.glasses { mac.move(to: g.id) } } else if n <= all.count { mac.move(to: all[n - 1]) }
        case .recording: mac.mayRecord = n == 0
        // What macOS does then is not known well enough to be stood in for: only live.
        case .mission, .space, .full: break
        default: if !RobotHands.perform(s, model) { XCTFail("nobody does \(s)") }
        }
    }

    /// Nothing of the process goes on, except the guardian.
    private func kill() async {
        line.isDying = true
        killed = clock.now
        glasses.drop()
        mac.processEnded()
        for w in SimWindow.all { w.takeDown() }
        // The old one ends on another Mac, where it can do no harm.
        let real = mac
        mac = SimMac(clock, seed: 1)
        Displays.standIn = mac
        connect()
        await model.quit()
        mac = real
        line.isDying = false
        await replace()
    }
    private func replace() async {
        Displays.standIn = mac
        connect()
        model = Self.launch(folder, notes)
        model.connectGlasses()
    }

    /// Everything as it should be for the end: all there, answering, and nobody in the way.
    func makeWhole() async {
        for s in ["answers", "ultrawide 0", "stereo 0", "motion", "recording 0", "menu 0", "look 0", "answerMac", "plug"] { await perform(RobotStep(s)!) }
        (mac.refusals, mac.monitorRefusals, mac.lateness, mac.mirrorsNext) = (0, 0, nil, false)
        isLinked = true
    }

    // MARK: What is seen

    var outside: RobotOutside {
        var o = RobotOutside()
        o.broken = mac.broken
        o.hasGlasses = mac.glasses.map { mac.online.contains($0.id) } ?? false
        o.monitors = mac.monitors
        o.waiting = mac.waiting
        o.requests = mac.requests
        o.changed = mac.changed
        o.pointerIsFree = mac.isFree
        o.hasMotion = mac.hasMotion
        o.looksAway = mac.goal.pitch < -20
        o.isMute = isSilent || isRefusing || !isLinked || mac.glasses == nil
        o.glassesTurn = glasses.value(Self.ultrawide) == 1 || glasses.value(Self.mode) == 0
        o.screenSize = glasses.value(Self.size).map { Int(($0 * 100).rounded()) }
        o.isSideView = glasses.value(Self.mode) == 2 && !isUnnamed
        if SimWindow.all.count > 1 { o.broken.append("\(SimWindow.all.count) windows on the glasses") }
        if let w = SimWindow.all.last {
            if w.alphaValue == 1, let g = mac.glasses, w.displayID == g.id, g.mirrors == 0, w.covered == g.bounds, w.frames > 1 { o.pictureOn = w.displayID }
            if let f = w.last {
                let lit = f.panels.filter { $0.opacity > 0.9 }
                (o.isLit, o.shown) = (!lit.isEmpty, lit.count)
            }
        }
        for (s, v) in theirs where !((isUnnamed || isUncertain || line.wasUnnamed) && s == Self.mode) && !(s == Self.size && glasses.value(Self.stereo) == 1 && model.glassesState.owedSize != nil) { if let is_ = glasses.value(s), abs(is_ - v) > 0.004 { o.notGivenBack.append("\(s) is \(is_), was \(v)") } }
        if glasses.sceneModes.last == 1, model.glassesState.buttons == .glasses { o.notGivenBack.append("buttons") }
        for c in glasses.calls where !Self.allowed.contains(c.type) { o.broken.append("sent \(c.type)") }
        if glasses.calls.contains(where: { [10278, 10274, 0x28A1].contains($0.type) }) { o.broken.append("changed what only the wearer may change") }
        if mac.recording > mac.monitors.count + 1 { o.broken.append("\(mac.recording) recordings of \(mac.monitors.count) monitors") }
        if model.session.isSettled, model.session.phase == .running {
            for (slot, id) in model.session.monitorIDs {
                let is_ = model.session.brightness(of: slot) ?? -1, grey = mac.displays.first { $0.id == id }?.grey ?? -1
                if abs(is_ - grey) > 0.01 { o.broken.append("monitor \(slot + 1) shows something else, \(is_) not \(grey)") }
            }
        }
        return o
    }

    func end() async {
        await model.quit()
    }
    func cleanUp() {
        Clock.standIn = nil
        Displays.standIn = nil
        StandInWindow.make = nil
        Marker.standIn = nil
        ControlSocket.standIn = nil
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: A whole run

    /// The steps, and then always the same end: stops within ten seconds, all is as before, and it starts and stops once more.
    /// Seconds that passed in there.
    static var lived = 0.0
    static func run(_ steps: [RobotStep], seed: UInt64, calm: Bool = false, log: ((String) -> Void)? = nil) -> RobotRun.Failure? {
        let world = SimWorld(seed: seed, calm: calm)
        defer { world.cleanUp() }
        var failure: RobotRun.Failure?, isOver = false
        let began = world.clock.now
        Task { @MainActor in
            var run = RobotRun(world: world)
            run.log = log.map { l in { l(String(format: "%7.2f  ", world.clock.now - began) + $0 + "   " + world.model.session.state) } }
            if let log { world.glasses.onWrite = { id, v in log(String(format: "%7.2f      glasses: \(id) set to \(v)", world.clock.now - began)) } }
            if let log { world.mac.log = { log(String(format: "%7.2f      macOS ", world.clock.now - began) + $0) } }
            await world.pause(3)
            run.log?("displays \(Displays.facts().map { "\($0.id) \($0.name) \($0.pixelsWide)" }) of \(world.mac.displays.count)")
            failure = await run(steps)
            if failure == nil {
                run.log?("end")
                let wasActive = world.model.session.isActive
                switch seed % 4 {
                case 0 where wasActive: world.model.hotKeys.action(.init(code: 53))?()
                case 1: await world.perform(.init(.quit))
                default: world.model.stop()
                }
                await world.pause(10)
                if world.model.session.isActive { failure = .init(step: steps.count, what: ["stop does not work, \(world.model.session.phase)"]) }
                await world.makeWhole()
                for part in ["", "layout 3; start", "stop"] where failure == nil {
                    for s in RobotStep.read(part)! { await world.perform(s) }
                    failure = await run.settle(steps.count)
                    if failure == nil, part.hasSuffix("start"), world.model.session.phase != .running { failure = .init(step: steps.count, what: ["does not start again: \(world.model.session.state)"]) }
                }
            }
            run.log?("\(world.model.session.startTimes)\n\(world.mac.displays.map { "\($0.id) \($0.name) \($0.bounds) mirrors \($0.mirrors)" })")
            await world.end()
            isOver = true
        }
        world.clock.run(until: { isOver }, limit: 4000)
        lived += world.clock.now - began
        if !isOver { return .init(step: steps.count, what: ["the run never ended"]) }
        world.clock.run(until: { world.clock.threads == 0 }, limit: 700)
        if failure == nil, world.clock.threads > 0 { failure = .init(step: steps.count, what: ["\(world.clock.threads) threads left"]) }
        if failure == nil, world.mac.recording > 0 { failure = .init(step: steps.count, what: ["recordings left"]) }
        return failure
    }
}
