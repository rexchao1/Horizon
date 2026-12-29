import CoreGraphics
import HorizonCore
import HorizonGlasses
import HorizonSystem

// The robot of docs/robot.md: uses Horizon at random, many things close together, and checks after each burst that all is as it should be.
// Steps, choice, rules and shortening are here, for both kinds of run: without displays (Tests/HorizonRobotTests) and live (`RobotLive`).

/// One thing that happens. Written "name" or "name number", and a sequence as "start; wait 300; unplug; plug".
struct RobotStep: Equatable, CustomStringConvertible {
    enum Kind: String, CaseIterable {
        // What the wearer does in Horizon.
        case start, stop, escape, pause, quit, kill
        case layout, add, remove, shape, resolution, curve, lean, height, size, drag, drop, tidy, undo, redo
        case focus, next, look, recenter, level, cool, keepsLight, takesButtons, movesPointer
        case brightness, tint, bar, menu
        // On the glasses, in their own menu, and to them.
        case mode, ultrawide, stereo, screen, press
        case unplug, plug, plugMirrored, dropLink, silent, refuse, slow, answers, noMotion, motion, unnamed
        // On the Mac.
        case lid, beside, besideMode, main, sleep, wake, rearrange, takeMonitor, endStream, refuseChange, refuseMonitor, lateMonitor, mirrorMonitor, answerMac, pointer, recording
        case mission, space, full
        // Time. `settle` waits until all has come to rest, and then the rules are checked.
        case wait, settle
    }
    var kind: Kind, n: Int
    init(_ kind: Kind, _ n: Int = 0) { (self.kind, self.n) = (kind, n) }
    init?(_ text: some StringProtocol) {
        let w = text.split(separator: " ")
        guard let first = w.first, let k = Kind(rawValue: String(first)), w.count < 3 else { return nil }
        guard w.count == 1 || Int(w[1]) != nil else { return nil }
        self.init(k, w.count > 1 ? Int(w[1])! : 0)
    }
    var description: String { n == 0 ? kind.rawValue : "\(kind.rawValue) \(n)" }

    static func read(_ text: String) -> [RobotStep]? {
        let parts = text.split(whereSeparator: { ";\n".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let steps = parts.compactMap { RobotStep($0) }
        return steps.count == parts.count ? steps : nil
    }
    static func write(_ steps: [RobotStep]) -> String { steps.map(\.description).joined(separator: "; ") }
}

/// The same numbers for the same seed, everywhere.
struct RobotRandom: RandomNumberGenerator {
    private var state: UInt64
    /// Mixed first: `next` adds the same number each time, so seeds that follow each other would otherwise share nearly all their choices.
    init(_ seed: UInt64) { state = Self.mix(Self.mix(seed &+ 0x1234_5678_9ABC_DEF1) ^ 0x5851_F42D_4C95_7F2D) }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        return Self.mix(state)
    }
    private static func mix(_ x: UInt64) -> UInt64 {
        var z = x
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    mutating func chance(_ percent: Int) -> Bool { below(100) < percent }
    mutating func of<T>(_ a: [T]) -> T { a[below(a.count)] }
}

extension RobotStep {
    /// How often each comes, and with which numbers. A sequence has a theme now and then, so that things that belong together meet.
    private static let ordinary: [(Int, Kind, [Int])] = [
        (10, .start, [0]), (5, .stop, [0]), (3, .escape, [0]), (6, .pause, [0]), (1, .quit, [0]), (2, .kill, [0]),
        (7, .layout, Array(0..<8)), (6, .add, [0]), (6, .remove, [0, 1, 2, 3]), (4, .shape, [0, 1, 2, 3]), (4, .resolution, Array(0..<16)),
        (2, .curve, [0, 50, 100]), (2, .lean, [-20, 0, 10, 20]), (2, .height, [-30, 0, 10, 30]), (2, .size, [20, 40, 80]), (2, .drag, [-60, 25, 90]), (2, .drop, [0]),
        (2, .tidy, [0]), (3, .undo, [0]), (1, .redo, [0]),
        (4, .focus, [0, 1, 2, 3]), (2, .next, [0]), (3, .recenter, [0]), (1, .level, [0]), (4, .look, [0, 1, 2, 3]), (3, .cool, [0, 1]), (1, .keepsLight, [0, 1]),
        (1, .takesButtons, [0, 1]), (1, .movesPointer, [0, 1]), (2, .brightness, [2, 7]), (2, .tint, [0, 2]), (3, .bar, [0]), (2, .menu, [0, 1]),
        (8, .mode, [0, 1, 2]), (5, .ultrawide, [0, 1]), (2, .stereo, [0, 1]), (3, .screen, [80, 100, 120]), (2, .press, [1, 2, 3, 4]),
        (6, .unplug, [0]), (8, .plug, [0]), (3, .plugMirrored, [0]), (3, .dropLink, [0]), (2, .silent, [0]), (2, .refuse, [0]), (2, .slow, [300, 1500]), (6, .answers, [0]),
        (3, .noMotion, [0]), (5, .motion, [0]),
        (3, .lid, [0, 1]), (3, .beside, [0, 1]), (1, .besideMode, [0, 1]), (1, .main, [0, 1]), (1, .sleep, [0]), (2, .wake, [0]), (3, .rearrange, [0]), (1, .takeMonitor, [0, 1]),
        (2, .endStream, [0, 1, 2, 3]), (2, .refuseChange, [1, 2]), (1, .refuseMonitor, [1]), (3, .lateMonitor, [2, 4, 9, 40, 600]), (2, .mirrorMonitor, [0]), (3, .answerMac, [0]), (1, .unnamed, [1]), (4, .pointer, [0, 1, 2, 3, 4, 5]), (1, .recording, [0, 1]),
        (2, .mission, [0, 1]), (1, .space, [0]), (1, .full, [0, 1]),
    ]
    private static let themes: [Set<Kind>] = [
        [.mode, .ultrawide, .press, .screen, .stereo, .layout, .pause, .unplug, .plug, .start, .stop, .focus],
        [.unplug, .plug, .plugMirrored, .dropLink, .silent, .answers, .start, .stop, .pause, .add, .remove, .mode],
        [.layout, .add, .remove, .shape, .resolution, .undo, .redo, .tidy, .curve, .drag, .drop, .size, .bar, .menu, .focus],
        [.lid, .beside, .besideMode, .main, .rearrange, .sleep, .wake, .cool, .layout, .pointer, .unplug, .plug, .start, .stop],
        [.mission, .space, .full, .bar, .menu, .mode, .stop, .escape, .unplug, .plug, .pause, .start],
        [.lateMonitor, .mirrorMonitor, .answerMac, .layout, .add, .remove, .shape, .undo, .start, .stop, .escape, .pause, .unplug, .plug, .resolution],
        [.mode, .press, .ultrawide, .unnamed, .screen, .dropLink, .refuse, .answers, .silent, .add, .remove, .layout, .recenter, .stop, .start, .quit, .kill],
        [.noMotion, .motion, .mode, .ultrawide, .look, .recenter, .focus, .next, .pointer, .pause, .layout],
    ]

    /// `only`: the kinds this world can do.
    static func sequence(seed: UInt64, bursts: Int = 6, only: Set<Kind> = Set(Kind.allCases)) -> [RobotStep] {
        var r = RobotRandom(seed)
        let theme = r.chance(60) ? r.of(themes) : Set(Kind.allCases)
        let choice = ordinary.filter { theme.contains($0.1) && only.contains($0.1) }, sum = choice.map(\.0).reduce(0, +)
        func one(_ r: inout RobotRandom) -> RobotStep {
            var k = r.below(sum)
            for (weight, kind, numbers) in choice { if k < weight { return RobotStep(kind, r.of(numbers)) }; k -= weight }
            return RobotStep(.wait, 10)
        }
        var steps: [RobotStep] = []
        // Most have a session from early on, some begin with something odd.
        if r.chance(35) { steps.append(one(&r)) }
        if r.chance(80) { steps += [.init(.layout, r.below(8)), .init(.start)] }
        if r.chance(60) { steps.append(.init(.settle)) }
        for _ in 0..<(1 + r.below(bursts)) {
            for _ in 0..<(1 + r.below(4)) {
                // Some things matter only right before a monitor is made.
                if r.chance(8) {
                    let before = [RobotStep(.lateMonitor, r.of([2, 4, 9, 40, 600])), .init(.mirrorMonitor), .init(.refuseMonitor, 1), .init(.unplug)].filter { only.contains($0.kind) }
                    if !before.isEmpty { steps += [r.of(before), r.of([.init(.add), .init(.layout, r.below(8)), .init(.shape, r.below(4)), .init(.start)])] }
                } else { steps.append(one(&r)) }
                if r.chance(60) { steps.append(.init(.wait, r.of([5, 20, 60, 150, 300, 450, 700, 1000, 1700, 3000]))) }
            }
            steps.append(.init(.settle))
            // The late one is there, or the user has answered.
            if steps.contains(where: { $0.kind == .lateMonitor }), r.chance(40) { steps += [r.chance(50) && only.contains(.answerMac) ? .init(.answerMac) : .init(.wait, 10_000), .init(.settle)] }
        }
        // Horizon gives up waiting for a monitor after a minute at the start.
        if steps.contains(where: { $0.kind == .lateMonitor && $0.n > 60 }), r.chance(30) { steps += [.init(.wait, 65_000), .init(.settle)] }
        if r.chance(6) { steps += [.init(.unplug), .init(.wait, 31_000), .init(.settle)] }
        return steps
    }
}

/// Who can do the steps: stand-ins for everything, or the real app.
@MainActor
protocol RobotWorld: AnyObject {
    var model: AppModel { get }
    /// Runs one step. `settle` is not passed on.
    func perform(_ s: RobotStep) async
    func pause(_ seconds: Double) async
    /// Right before `outside`, for what takes a moment to ask.
    func look() async
    /// What can be seen from outside Horizon.
    var outside: RobotOutside { get }
}

extension RobotWorld { func look() async {} }

struct RobotOutside {
    /// The glasses' display is there and Horizon could use it. Nil in a preview without glasses.
    var hasGlasses = false
    /// The display Horizon's picture covers entirely, at full strength, and whether there is light in it.
    var pictureOn: CGDirectDisplayID?, isLit = false
    /// How many monitors are in it. Nil when that cannot be told.
    var shown: Int?
    /// What the glasses do, as far as anyone can tell.
    var glassesTurn: Bool?
    /// The picture is small in a corner.
    var isSideView = false
    /// How large they show the picture, in percent of the view.
    var screenSize: Int?
    var hasMotion = true
    /// The head was turned away on purpose, or down to the Mac.
    var looksAway = false
    /// The glasses say nothing or refuse everything, so nothing can be asked of them now.
    var isMute = false
    /// Displays that Horizon made and that are there.
    var monitors: Set<CGDirectDisplayID> = []
    /// Of those, the ones macOS keeps off.
    var waiting: Set<CGDirectDisplayID> = []
    /// Everything else about the displays that is not as it would be without Horizon. Asked only when no session runs.
    var changed: [String] = []
    /// Settings of the glasses that are not the wearer's own. The same.
    var notGivenBack: [String] = []
    var pointerIsFree = true
    /// Things that must never happen, whenever they were seen.
    var broken: [String] = []
    /// Changes of the displays Horizon has asked for since the start.
    var requests = 0
}

/// What must hold once all has come to rest: the table in docs/robot.md.
@MainActor
enum RobotRules {
    static func broken(_ m: AppModel, _ o: RobotOutside) -> [String] {
        let s = m.session
        var bad = o.broken
        func must(_ ok: Bool, _ what: @autoclosure () -> String) { if !ok { bad.append(what()) } }
        switch s.phase {
        case .starting where !o.waiting.isEmpty && isToldToWait(s): must(m.hotKeys.action(.init(code: 53)) != nil, "no shortcut to stop")
        case .starting, .stopping: bad.append("stuck in \(s.phase)")
        case .idle, .failed:
            must(o.monitors.isEmpty, "displays left behind: \(o.monitors.count)")
            must(o.pictureOn == nil, "a window left on the glasses")
            must(o.changed.isEmpty, "displays not as before: \(o.changed.joined(separator: ", "))")
            if !o.isMute { must(o.notGivenBack.isEmpty, "glasses not as before: \(o.notGivenBack.joined(separator: ", "))") }
            must(!m.bar.isOpen, "the quick bar stayed open")
            must(!m.isPaused, "still paused without a session")
            must(m.hotKeys.action(.init(code: 53)) == nil, "shortcuts still taken")
        case .waitingForGlasses:
            must(!o.hasGlasses, "waits for glasses that are there")
            must(m.hotKeys.action(.init(code: 53)) != nil, "no shortcut to stop")
        case .running:
            must(m.hotKeys.action(.init(code: 53)) != nil, "no shortcut to stop")
            must(!s.isGlassesSession || o.hasGlasses, "goes on without glasses")
            arrangement(m, o, &bad)
            if s.isGlassesSession { picture(m, o, &bad) }
        }
        must(o.pointerIsFree, "the pointer is held")
        if let p = Displays.pointer, !Displays.online().isEmpty {
            must(Displays.online().contains { Displays.bounds($0).contains(p) }, "the pointer is on no display")
            if let g = s.glasses, s.isGlassesSession, s.phase == .running, Displays.online().contains(where: { $0 != g.id && Displays.mirrors($0) == 0 }) { must(!Displays.bounds(g.id).contains(p) || Displays.mirrors(g.id) != 0, "the pointer is under the picture in the glasses") }
        }
        return bad
    }

    private static func isToldToWait(_ s: Session) -> Bool { s.advice?.hasPrefix("macOS keeps a new monitor off") == true }
    private static func hasTold(_ s: Session) -> Bool { s.advice?.hasPrefix("The monitors could not be changed") == true }

    private static func arrangement(_ m: AppModel, _ o: RobotOutside, _ bad: inout [String]) {
        let s = m.session, isWaiting = !o.waiting.isEmpty
        // One macOS keeps off is waited for, and the others are used meanwhile.
        let wanted = m.shown.placements.filter { !isWaiting || s.monitorIDs[$0.slot] != nil }
        if isWaiting, !isToldToWait(s) { bad.append("waits for a monitor, and nobody is told") }
        if isWaiting, s.refusedMonitors == nil, m.shown.placements.count - wanted.count > o.waiting.count { bad.append("does not use a monitor that is there") }
        if hasTold(s) || Set(Displays.online()).isSubset(of: o.monitors) { return }
        if Set(s.monitorIDs.keys) != Set(wanted.map(\.slot)) { return bad.append("monitors \(s.monitorIDs.keys.sorted()), layout \(wanted.map(\.slot).sorted())") }
        if Set(s.monitorIDs.values) != o.monitors.subtracting(o.waiting) { bad.append("\(o.monitors.count) displays for \(s.monitorIDs.count) monitors") }
        if s.scene.layout != m.shown { bad.append("shows another layout") }
        // While something is open on a display, that display stays where it is.
        if s.waitsToArrange() { return }
        if !s.isSettled, !isWaiting { bad.append("never settles: \(s.state)") }
        for p in wanted {
            let b = Displays.bounds(s.monitorIDs[p.slot]!)
            if b.size != CGSize(width: p.pointsWide, height: p.pointsHigh) { bad.append("monitor \(p.slot + 1) is \(Int(b.width)) x \(Int(b.height)), not \(p.pointsWide) x \(p.pointsHigh)") }
        }
        // The pointer can go everywhere, and nothing covers anything.
        let all = Displays.online().filter { Displays.mirrors($0) == 0 && $0 != s.glasses?.id }.map(Displays.bounds)
        for (i, a) in all.enumerated() { for b in all[(i + 1)...] where a.intersection(b).width > 0 && a.intersection(b).height > 0 { bad.append("displays cover each other") } }
        if all.isEmpty { return }
        var reached = [0], next = 0
        while next < reached.count {
            let a = all[reached[next]]
            for (i, b) in all.enumerated() where !reached.contains(i) {
                let x = min(a.maxX, b.maxX) - max(a.minX, b.minX), y = min(a.maxY, b.maxY) - max(a.minY, b.minY)
                if (x == 0 && y >= 20) || (y == 0 && x >= 20) { reached.append(i) }
            }
            next += 1
        }
        if reached.count < all.count { bad.append("the pointer cannot reach every monitor") }
        // Up for the pointer is up in the room.
        for a in wanted { for b in wanted where a.pitch - b.pitch > 20 && abs(a.yaw - b.yaw) < 20 {
            if Displays.bounds(s.monitorIDs[a.slot]!).maxY > Displays.bounds(s.monitorIDs[b.slot]!).minY { bad.append("monitor \(a.slot + 1) is not above \(b.slot + 1) for the pointer") }
        } }
    }

    private static func picture(_ m: AppModel, _ o: RobotOutside, _ bad: inout [String]) {
        let s = m.session, scene = s.scene
        guard let g = s.glasses, o.hasGlasses else { return }
        if o.pictureOn != g.id { bad.append("no picture on the glasses: \(s.state)") }
        for why in [SceneState.Dark.closed, .stopping, .changing] where scene.isDark(for: why) { bad.append("black because of \(why)") }
        if m.isPaused != s.isPaused || s.isPaused != scene.isDark(for: .paused) { bad.append("not sure whether it is paused") }
        if s.isPaused { if o.isLit { bad.append("light while paused") }; return }
        // The only one is not there yet, and the note says where to look.
        if s.monitorIDs.isEmpty, !o.waiting.isEmpty { return }
        if !o.isLit, !o.looksAway, !s.isAway { bad.append("black without a reason: \(s.state)") }
        // One as wide as the signal fills it alone.
        let all = o.waiting.isEmpty ? scene.layout.placements.count : s.monitorIDs.count, isWide = scene.canvas != nil && scene.layout.placements.contains { $0.shape == .ultrawide }
        // Said to the user, who then has to do something.
        if hasTold(s) { return }
        let fits = isWide && scene.trackingMode != .around ? o.shown == 2 ? 2 : 1 : scene.trackingMode == .around ? all : scene.canvas == nil ? 1 : min(2, all)
        // One made anew in another shape keeps its last picture for as long as macOS keeps it off.
        if let n = o.shown, n != fits, o.isLit, o.waiting.isEmpty || n < (scene.trackingMode == .around ? fits : 1) || n > scene.layout.placements.count { bad.append("\(n) monitors in the picture, not \(fits)") }
        let horizon = scene.trackingMode == .around && scene.usesGlassesMotion
        if o.isMute { return }
        // Said to the wearer, who alone can change it.
        if m.glassesState.is3D == true, m.look.remarks.contains(where: { $0.contains("3D") }) { return }
        // Side View is a small picture in a corner, and Follow chosen by the wearer means that one monitor goes with the head.
        let isTheirs = o.isSideView || s.followsHead && all == 1
        if horizon, isTheirs { bad.append("turns a picture the wearer wants still") }
        if let glasses = o.glassesTurn, !isTheirs {
            if horizon, glasses { bad.append("both turn the picture") }
            if !horizon, !glasses, o.hasMotion { bad.append("nobody turns the picture") }
            if !horizon, !glasses, !o.hasMotion, s.motionAdvice == nil { bad.append("nobody turns the picture, and nobody is told") }
        }
        // A corner of the monitors would stay behind the edge of the glasses' screen, or the picture be too large.
        if horizon, let size = o.screenSize, abs(size - s.screenSize) > 1 { bad.append("drawn for a screen of \(s.screenSize)%, which is \(size)%") }
        if horizon, o.hasMotion, s.motionAdvice != nil { bad.append("says there is no motion") }
        // A picture as wide as the signal, or half of it is missing.
        if (scene.canvas != nil) != (GlassesMatcher.signal(of: g) == .ultrawide) { bad.append("drawn for another signal") }
    }
}

/// Runs a sequence and says what broke, and where.
@MainActor
struct RobotRun {
    struct Failure: CustomStringConvertible {
        var step: Int, what: [String]
        /// The first words, which stay the same when numbers change.
        var kind: String { String(what[0].prefix { !":,0123456789".contains($0) }).trimmingCharacters(in: .whitespaces) }
        var description: String { "after step \(step): \(what.joined(separator: " | "))" }
    }
    let world: RobotWorld
    /// How long anything may take to come to rest.
    var patience = 20.0
    var log: ((String) -> Void)?

    func settle(_ i: Int) async -> Failure? {
        var bad: [String] = [], waited = 0.0, late = world.outside.waiting
        repeat {
            await world.pause(0.25)
            waited += 0.25
            // One that comes only now has to be taken in first.
            if late != world.outside.waiting { (late, waited) = (world.outside.waiting, 0) }
            await world.look()
            bad = RobotRules.broken(world.model, world.outside)
            guard bad.isEmpty else { continue }
            // It must stay so, and be left alone.
            let before = world.outside.requests
            await world.pause(0.7)
            waited += 0.7
            await world.look()
            bad = RobotRules.broken(world.model, world.outside)
            if bad.isEmpty { return world.outside.requests - before > 3 ? Failure(step: i, what: ["keeps rearranging the displays"]) : nil }
        } while waited < patience
        return Failure(step: i, what: bad)
    }

    func callAsFunction(_ steps: [RobotStep]) async -> Failure? {
        for (i, s) in steps.enumerated() {
            log?("\(i) \(s)")
            switch s.kind {
            case .settle: if let f = await settle(i) { return f }
            case .wait: await world.pause(Double(s.n) / 1000)
            default: await world.perform(s)
            }
        }
        return nil
    }
}

enum RobotShortener {
    /// Leaves out what is not needed for the same failure, in parts that get smaller, then makes numbers simpler.
    static func shorten(_ steps: [RobotStep], tries: Int = 400, fails: ([RobotStep]) -> Bool) -> [RobotStep] {
        var best = steps, left = tries, size = max(1, steps.count / 2)
        func still(_ s: [RobotStep]) -> Bool { left -= 1; return left >= 0 && fails(s) }
        while size >= 1 {
            var i = 0, wasShorter = false
            while i < best.count {
                var less = best
                less.removeSubrange(i..<min(best.count, i + size))
                if !less.isEmpty, still(less) { best = less; wasShorter = true } else { i += size }
            }
            if size == 1, !wasShorter { break }
            size = max(1, size / 2)
        }
        for i in best.indices where best[i].n != 0 {
            for n in [0, best[i].n / 4, best[i].n / 2] where n != best[i].n && best[i].kind == .wait {
                var simpler = best
                simpler[i].n = n
                if still(simpler) { best = simpler; break }
            }
        }
        return best
    }
}

/// What the wearer does in Horizon itself, by the same calls the interface makes.
@MainActor
enum RobotHands {
    /// False when the step is not one of these.
    static func perform(_ s: RobotStep, _ m: AppModel) -> Bool {
        let n = s.n, slots = m.layout.placements.map(\.slot)
        func set(_ c: QuickControl, _ v: Double) { m.set(c, to: v); m.settle(c) }
        func press(_ code: Int) { m.hotKeys.action(.init(code: code))?() }
        switch s.kind {
        case .start: if !m.session.isActive { m.start() }
        case .stop: m.stop()
        case .escape: press(53)
        case .pause: press(4)
        case .layout: m.selectLayout(MonitorLayout.gallery[n % MonitorLayout.gallery.count].id)
        case .add: m.addMonitor()
        case .remove: if slots.contains(n) { m.removeMonitor(n) }
        case .shape: if var p = m.layout.placements.first(where: { $0.slot == n }) { p.reshape(p.shape == .normal ? .ultrawide : .normal); m.update(p); m.commit() }
        case .resolution: if var p = m.layout.placements.first(where: { $0.slot == n % 4 }) { p.resolution = Resolution.allCases[n / 4 % 4]; m.update(p); m.commit() }
        case .curve: set(.curve, Double(n) / 100)
        case .lean: set(.lean, Double(n))
        case .height: set(.height, Double(n))
        case .size: set(.size, Double(n))
        case .drag: if var p = m.layout.placements.last { p.yaw = Double(n); m.update(p) }
        case .drop: m.commit()
        case .tidy: m.tidyUp()
        case .undo: m.undo?.undo()
        case .redo: m.undo?.redo()
        case .focus: press([18, 19, 20, 21][n % 4])
        case .next: press(48)
        case .recenter: press(15)
        case .level: m.session.recenter(level: true)
        case .cool: m.runsCool = n == 1
        case .keepsLight: m.clearsWhenLookingAway = n == 0
        case .takesButtons: m.usesButtons = n == 1
        case .movesPointer: m.movesPointer = n == 1
        case .brightness: m.panel.set(.brightness, to: n)
        case .tint: m.panel.set(.tint, to: n)
        case .bar: m.toggleBar()
        default: return false
        }
        return true
    }
}
