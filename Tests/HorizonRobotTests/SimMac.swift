import AppKit
import CoreVideo
import CVirtualDisplay
import HorizonCore
import HorizonSystem
@testable import Horizon

/// A Mac with displays as docs/decisions.md 3a, 4 and docs/status.md describe them, and with their bad habits. Only what is known or was seen; see docs/robot.md.
final class SimMac: StandInMac {
    final class Screen: NSScreen {
        var bounds = CGRect.zero, id: CGDirectDisplayID = 0, high = 0.0, rate = 60, name = ""
        override func isEqual(_ o: Any?) -> Bool { self === o as AnyObject? }
        override var hash: Int { ObjectIdentifier(self).hashValue }
        override var frame: NSRect { NSRect(x: bounds.minX, y: high - bounds.maxY, width: bounds.width, height: bounds.height) }
        override var visibleFrame: NSRect { frame.insetBy(dx: 0, dy: 30) }
        override var deviceDescription: [NSDeviceDescriptionKey: Any] { [.init("NSScreenNumber"): NSNumber(value: id)] }
        override var maximumFramesPerSecond: Int { rate }
        override var localizedName: String { name }
    }
    enum Kind { case builtIn, beside, glasses, monitor }
    struct Display {
        var id: CGDirectDisplayID, kind: Kind, name: String, bounds: CGRect, mode: ModeOffer, offers: [ModeOffer], mirrors: CGDirectDisplayID = 0
        /// When it is listed with a real mode, and when AppKit has heard of it.
        var listed: Double, known: Double
        var terminated: (() -> Void)?
        /// What is on it, as a grey, and the marker over it.
        var grey = 0.0, repaints = 0, drawn: Double, marker: [Int]? = nil
    }
    final class Made: VirtualScreen {
        let displayID: CGDirectDisplayID, createSeconds = 0.2, applySeconds = 0.05
        private weak var mac: SimMac?
        init(_ id: CGDirectDisplayID, _ mac: SimMac) { (displayID, self.mac) = (id, mac) }
        func invalidate() { mac?.take(displayID) }
        deinit { mac?.take(displayID) }
    }

    let clock: SimClock
    var random: RobotRandom
    private(set) var displays: [Display] = []
    private var lastID: CGDirectDisplayID = 1
    /// What the user has saved: which screen is the main one, and the mode of the one beside.
    var mainIsBeside = false, besideIsLarge = false
    private var hasOwnArrangement = false
    private(set) var requests = 0
    var refusals = 0, monitorRefusals = 0
    var mayRecord = true
    /// macOS keeps the next monitor off for so many seconds, or shows it as a mirror of the main display.
    var lateness: Double?, mirrorsNext = false
    var broken: [String] = []
    private var wasRemoved = false
    /// macOS behaves: nothing is late, done over or mixed up.
    var isCalm = false
    /// macOS does things over only for a while after a change.
    private var lastChange = 0.0, overrides = 0

    init(_ clock: SimClock, seed: UInt64) {
        (self.clock, random) = (clock, RobotRandom(seed ^ 0xABCD))
        add(.builtIn, "Built-in", mode: ModeOffer(width: 1512, height: 982, pixelWidth: 3024, refreshRate: 120), offers: [])
        lay()
    }

    private func soon(_ most: Double) -> Double { isCalm ? 0.02 : Double(random.below(1000)) / 1000 * most }

    /// Set for given steps only.
    var log: ((String) -> Void)?

    // MARK: Which are there

    private func index(_ id: CGDirectDisplayID) -> Int? { displays.firstIndex { $0.id == id } }
    var online: [CGDirectDisplayID] { displays.filter { $0.listed <= clock.now }.map(\.id) }
    var glasses: Display? { displays.first { $0.kind == .glasses } }
    var hasBuiltIn: Bool { displays.contains { $0.kind == .builtIn } }
    var hasBeside: Bool { displays.contains { $0.kind == .beside } }
    var monitors: Set<CGDirectDisplayID> { Set(displays.filter { $0.kind == .monitor }.map(\.id)) }
    var main: CGDirectDisplayID { displays.first { $0.bounds.origin == .zero && $0.mirrors == 0 }?.id ?? displays.first?.id ?? 0 }

    func facts(_ id: CGDirectDisplayID) -> StandInDisplay? {
        guard let i = index(id) else { return nil }
        let d = displays[i], isThere = d.listed <= clock.now
        return StandInDisplay(bounds: isThere ? d.mirrors == 0 ? d.bounds : displays[index(d.mirrors) ?? i].bounds : CGRect(x: 0, y: 0, width: 1, height: 1),
                              mode: isThere ? d.mode : ModeOffer(width: 1, height: 1, pixelWidth: 1, refreshRate: 0), offers: d.offers, mirrors: d.mirrors, isBuiltIn: d.kind == .builtIn,
                              vendor: d.kind == .monitor ? Displays.horizonVendor : d.kind == .glasses ? 3647 : 1552, model: d.mode.pixelWidth > d.mode.width ? 2 : 1, name: d.kind == .glasses && d.known > clock.now ? "Display" : d.name)
    }

    private var screens: [CGDirectDisplayID: Screen] = [:]
    func screen(_ id: CGDirectDisplayID) -> NSScreen? {
        guard let i = index(id), displays[i].known <= clock.now, displays[i].mirrors == 0 else { return nil }
        let s = screens[id] ?? Screen()
        screens[id] = s
        (s.name, s.id, s.bounds, s.high, s.rate) = (displays[i].name, id, displays[i].bounds, Double(displays.first { $0.id == main }?.bounds.height ?? 0), Int(displays[i].mode.refreshRate))
        return s
    }

    @discardableResult
    private func add(_ kind: Kind, _ name: String, mode: ModeOffer, offers: [ModeOffer], late: Double = 0) -> CGDirectDisplayID {
        lastID += 1
        log?("\(lastID) comes, \(name)\(late > 1 ? ", in \(late) s" : "")")
        let right = displays.map(\.bounds.maxX).max() ?? 0
        displays.append(Display(id: lastID, kind: kind, name: name, bounds: CGRect(x: right, y: 0, width: Double(mode.width), height: Double(mode.height)), mode: mode, offers: offers,
                                listed: clock.now + late,
                                // On 28 December AppKit knew the glasses only after macOS's last word about them.
                                known: clock.now + late + soon(!isCalm && random.chance(25) ? 2.5 : 0.3), drawn: clock.now + late + 0.1))
        return lastID
    }

    func take(_ id: CGDirectDisplayID, byItself: Bool = false) {
        guard let i = index(id) else { return }
        let d = displays.remove(at: i)
        log?("\(id) gone, \(d.name)")
        screens[id] = nil
        wasRemoved = true
        for j in displays.indices where displays[j].mirrors == id { displays[j].mirrors = 0 }
        // The main display must be there.
        if !displays.contains(where: { $0.bounds.origin == .zero && $0.mirrors == 0 }), let o = displays.first(where: { $0.mirrors == 0 })?.bounds.origin { for j in displays.indices { displays[j].bounds.origin.x -= o.x; displays[j].bounds.origin.y -= o.y } }
        if d.kind != .monitor { hasOwnArrangement = false; layAgain(resets: true) }
        keepPointer()
        tell()
        if byItself { clock.after(0.01) { d.terminated?() } }
    }

    // MARK: Where they are

    /// As the user saved it, the monitors to the right.
    private func lay() {
        let real = displays.indices.filter { displays[$0].kind != .monitor && displays[$0].mirrors == 0 }
        let order = real.sorted { rank(displays[$0].kind) < rank(displays[$1].kind) }
        var x = 0.0
        for i in order + displays.indices.filter({ displays[$0].kind == .monitor }) {
            displays[i].bounds.origin = CGPoint(x: x, y: 0)
            x += displays[i].bounds.width
        }
    }
    private func rank(_ k: Kind) -> Int { switch k { case .builtIn: mainIsBeside ? 1 : 0; case .beside: mainIsBeside ? 0 : 1; case .glasses: 2; case .monitor: 3 } }

    /// After real displays came or went macOS puts everything where it thinks best, some of it later, and opens monitors in their first size again.
    private func layAgain(resets: Bool) {
        (lastChange, overrides) = (clock.now, 0)
        if isCalm { return lay() }
        let wait = soon(0.5)
        clock.after(wait) { [self] in
            if resets, random.chance(50) { for i in displays.indices where displays[i].kind == .monitor { take(displays[i].offers[0], i) } }
            lay()
            keepPointer()
            tell()
        }
    }

    private func take(_ m: ModeOffer, _ i: Int) {
        displays[i].mode = m
        displays[i].repaints += 1
        displays[i].bounds.size = CGSize(width: m.width, height: m.height)
    }

    /// macOS tells of a change later, and more than once.
    var onChange: (() -> Void)?
    private func tell() { for _ in 0..<(isCalm ? 1 : 1 + random.below(3)) { clock.after(soon(0.25)) { [self] in onChange?() } } }

    func apply(_ change: Displays.Change) throws {
        log?("arranged \(change.origins.sorted { $0.key < $1.key }.map { "\($0.key) at \(Int($0.value.x)) \(Int($0.value.y))" }) modes \(change.modes.keys.sorted()) apart \(change.unmirror)\(refusals > 0 ? ", refused" : "")")
        requests += 1
        lastChange = clock.now
        if refusals > 0 { refusals -= 1; throw SystemError("macOS refused the display arrangement (error 1001).") }
        for id in Set(change.origins.keys).union(change.modes.keys).union(change.unmirror) where !online.contains(id) { throw SystemError("macOS refused the display arrangement (error 1001, display \(id)).") }
        for id in change.unmirror { displays[index(id)!].mirrors = 0; displays[index(id)!].known = clock.now + soon(0.4) }
        for (id, t) in change.modes {
            let i = index(id)!
            guard displays[i].offers.contains(t.offer) else { broken.append("asked for a mode display \(id) does not offer"); continue }
            take(t.offer, i)
            displays[i].drawn = clock.now + soon(0.1)
        }
        for (id, p) in change.origins { displays[index(id)!].bounds.origin = p }
        if !displays.contains(where: { $0.bounds.origin == .zero && $0.mirrors == 0 }) { broken.append("arranged without a main display") }
        hasOwnArrangement = true
        keepPointer()
        tell()
        // Now and then it does it over.
        if !isCalm, random.chance(12), overrides < 2 { rearrange(after: 0.03 + soon(0.8)) }
    }

    /// By itself.
    func rearrange(after s: Double = 0, always: Bool = false) {
        // Horizon gives in after three times (`ArrangementCheck`), so macOS must not insist longer.
        if !always, clock.now - lastChange > 2.5 || overrides > 2 { return }
        overrides += 1
         clock.after(s) { [self] in log?("does it over"); lay(); keepPointer(); tell() } }

    func restoreSaved() {
        hasOwnArrangement = false
        for i in displays.indices where displays[i].kind == .beside { take(besideMode, i) }
        for i in displays.indices where displays[i].kind == .glasses { displays[i].mirrors = 0; take(ordinary(displays[i].offers), i) }
        lay()
        keepPointer()
        tell()
    }
    /// What the process asked for ends with it, and so do its monitors.
    func processEnded() {
        for id in monitors { take(id) }
        restoreSaved()
    }

    /// What is not as the user saved it.
    var changed: [String] {
        let old = displays
        defer { displays = old }
        lay()
        return zip(old, displays).filter { $0.bounds != $1.bounds || $0.kind == .beside && $0.mode != besideMode }.map { "\($0.name) at \($0.bounds), not \($1.bounds)" }
    }

    func work(_ act: @escaping () -> Void) { clock.after(0.05 + soon(0.3), act) }

    func make(_ name: String, sizes: [NSSize], hiDPI: Bool, terminated: @escaping () -> Void) throws -> VirtualScreen {
        if let why = HZVirtualDisplay.refusal(forSizes: sizes.map { NSValue(size: $0) }, hiDPI: hiDPI) { broken.append("a size that crashes macOS: \(why)"); throw SystemError(why) }
        if monitorRefusals > 0 { monitorRefusals -= 1; throw SystemError("macOS would not make a monitor.") }
        let offers = sizes.flatMap { s in (hiDPI ? [2, 1] : [1]).map { ModeOffer(width: Int(s.width), height: Int(s.height), pixelWidth: Int(s.width) * $0, refreshRate: 60) } }
        let id = add(.monitor, name, mode: offers[0], offers: offers, late: lateness ?? soon(0.25))
        if let l = lateness { clock.after(l) { [self] in if index(id) != nil { tell() } } }
        lateness = nil
        if mirrorsNext, let m = displays.first(where: { $0.id == main && $0.id != id }) { displays[index(id)!].mirrors = m.id; mirrorsNext = false }
        displays[index(id)!].grey = 0.2 + 0.2 * (Double(name.suffix(1)) ?? 0)
        displays[index(id)!].terminated = terminated
        tell()
        return Made(id, self)
    }

    // MARK: Things that happen

    var waiting: Set<CGDirectDisplayID> { Set(displays.filter { $0.kind == .monitor && $0.listed > clock.now + 0.5 }.map(\.id)) }
    /// The question about the new display: extend.
    func answer() {
        if waiting.isEmpty { return }
        for i in displays.indices where displays[i].listed > clock.now { (displays[i].listed, displays[i].known, displays[i].drawn) = (clock.now, clock.now + soon(0.3), clock.now + 0.1) }
        layAgain(resets: false)
        tell()
    }

    static let ordinary = [120.0, 90, 60].map { ModeOffer(width: 1920, height: 1200, pixelWidth: 1920, refreshRate: $0) }
    static let wide = [90.0, 60].map { ModeOffer(width: 3840, height: 1080, pixelWidth: 3840, refreshRate: $0) }
    private func ordinary(_ offers: [ModeOffer]) -> ModeOffer { offers.contains(Self.wide[1]) ? Self.wide[1] : Self.ordinary[2] }
    func plug(wide: Bool, mirrored: Bool) {
        guard glasses == nil else { return }
        let offers = wide ? Self.wide + Self.ordinary : Self.ordinary
        let id = add(.glasses, "XREAL 1S", mode: ordinary(offers), offers: offers, late: soon(0.2))
        hasOwnArrangement = false
        if mirrored, let first = displays.first(where: { $0.kind != .glasses && $0.kind != .monitor }) { displays[index(id)!].mirrors = first.id }
        layAgain(resets: true)
        tell()
    }
    func unplug() { if let g = glasses { take(g.id) } }

    private var besideMode: ModeOffer { besideIsLarge ? ModeOffer(width: 2560, height: 1440, pixelWidth: 2560, refreshRate: 60) : ModeOffer(width: 1920, height: 1080, pixelWidth: 1920, refreshRate: 60) }
    func beside(_ on: Bool) {
        guard on != hasBeside else { return }
        if on { add(.beside, "Beside", mode: besideMode, offers: []); layAgain(resets: false); tell() } else { take(displays.first { $0.kind == .beside }!.id) }
    }
    func lid(closed: Bool) {
        guard closed == hasBuiltIn, displays.count > 1 || !closed else { return }
        if closed { take(displays.first { $0.kind == .builtIn }!.id) } else {
            add(.builtIn, "Built-in", mode: ModeOffer(width: 1512, height: 982, pixelWidth: 3024, refreshRate: 120), offers: [])
            layAgain(resets: false)
            tell()
        }
    }
    /// In System Settings, so it is the new way to have it.
    func userChanges() {
        for i in displays.indices where displays[i].kind == .beside { take(besideMode, i) }
        lay()
        keepPointer()
        tell()
    }

    // MARK: Pointer

    private(set) var pointer = CGPoint(x: 700, y: 400)
    private(set) var isFree = true
    var isButtonDown = false
    func warp(_ p: CGPoint) { pointer = p; isFree = false; keepPointer() }
    func freePointer() { isFree = true }
    func move(to id: CGDirectDisplayID) { if let i = index(id), displays[i].mirrors == 0 { pointer = CGPoint(x: displays[i].bounds.midX + 3, y: displays[i].bounds.midY + 5) } }
    /// macOS lets it be nowhere else.
    private func keepPointer() {
        if !displays.contains(where: { $0.mirrors == 0 && $0.bounds.contains(pointer) }), let d = displays.first(where: { $0.id == main }) { pointer = CGPoint(x: d.bounds.midX, y: d.bounds.midY) }
    }

    // MARK: Recording

    private final class Stream {
        var id: CGDirectDisplayID, of: CGDirectDisplayID, isOver = false, onEnd: () -> Void, onFrame: (CVPixelBuffer) -> Void, pixels: () -> (Int, Int), last: [Int]?, sent = 0
        init(_ id: CGDirectDisplayID, of: CGDirectDisplayID, _ pixels: @escaping () -> (Int, Int), _ onFrame: @escaping (CVPixelBuffer) -> Void, _ onEnd: @escaping () -> Void) { (self.id, self.of, self.pixels, self.onFrame, self.onEnd) = (id, of, pixels, onFrame, onEnd) }
    }
    private var streams: [Stream] = []
    var recording: Int { streams.count }

    func recordable() async throws -> Set<CGDirectDisplayID> {
        try await Clock.sleep(for: .milliseconds(20 + soon(0.15) * 1000))
        return Set(online)
    }

    func record(_ id: CGDirectDisplayID, pixels: @escaping () -> (Int, Int), onFrame: @escaping (CVPixelBuffer) -> Void, onEnd: @escaping () -> Void) async throws -> () -> Void {
        try await Clock.sleep(for: .milliseconds(20 + soon(0.2) * 1000))
        guard index(id) != nil else { throw SystemError("no such display") }
        // decisions.md 4: a monitor made after another display went shows a neighbour's picture.
        let others = monitors.filter { $0 != id }.sorted(), isMistaken = !isCalm && wasRemoved && !others.isEmpty && random.chance(25)
        if isMistaken { wasRemoved = false }
        let s = Stream(id, of: isMistaken ? random.of(others) : id, pixels, onFrame, onEnd)
        streams.append(s)
        log?("records \(id)\(isMistaken ? " but sees \(s.of)" : "")")
        send(s)
        return { [weak self, weak s] in self?.log?("stops recording \(id)"); s?.isOver = true; self?.streams.removeAll { $0 === s } }
    }
    func endStream(_ k: Int) { if k < streams.count { end(streams[k]) } }
    private func end(_ s: Stream) { log?("ends the recording of \(s.id)"); s.isOver = true; streams.removeAll { $0 === s }; s.onEnd() }

    /// A picture when something changed, and at first a few.
    private func send(_ s: Stream) {
        clock.after(s.sent < 4 ? 0.03 : 0.05) { [self, weak s] in
            guard let s, !s.isOver else { return }
            guard index(s.id) != nil else { return end(s) }
            defer { send(s) }
            guard let i = index(s.of) else { return }
            let d = displays[i], isDrawn = d.drawn <= clock.now, p = s.pixels()
            let what = [p.0, p.1, d.repaints, isDrawn ? Int(d.grey * 255) : 0] + (d.marker ?? [])
            guard what != s.last else { return }
            (s.last, s.sent) = (what, s.sent + 1)
            s.onFrame(Pictures.make(p, isDrawn ? d.grey : 0, d.marker))
        }
    }
    func mark(_ id: CGDirectDisplayID, _ fields: [Int]?) { if let i = index(id) { displays[i].marker = fields } }

    // MARK: Motion

    var hasMotion = true
    /// Where the head is and goes, in degrees.
    var head = (yaw: 0.0, pitch: 0.0), goal = (yaw: 0.0, pitch: 0.0)
    private weak var store: PoseStore?
    private var motionRun = 0
    func motion(_ s: PoseStore, _ on: Bool) {
        motionRun += 1
        store = on ? s : nil
        if on { clock.after(0.3 + soon(1)) { [self, motionRun] in sample(motionRun) } }
    }
    private func sample(_ run: Int) {
        guard run == motionRun, let store else { return }
        let dt = 0.01, before = head
        head.yaw += (goal.yaw - head.yaw) * 0.12
        head.pitch += (goal.pitch - head.pitch) * 0.12
        if hasMotion, glasses != nil {
            let r = Double.pi / 180, a = head.pitch * r
            // About the head's own axes: turning about the room's upright one is seen tilted by a raised head.
            let up = (head.yaw - before.yaw) / dt * r
            // The sensor's own axes: SensorMount turns them.
            store.ingest([IMUSample(time: clock.now, gyro: SIMD3((head.pitch - before.pitch) / dt * r, -up * cos(a), up * sin(a)), accel: SIMD3(0, -cos(a), sin(a)) * 9.81, temperature: 40)], at: clock.now)
        }
        clock.after(dt) { [self] in sample(run) }
    }
}

/// Pictures as streams send them: only the places Horizon looks at are filled in.
enum Pictures {
    private static var made: [[Int]: CVPixelBuffer] = [:], order: [[Int]] = []
    static func make(_ size: (Int, Int), _ grey: Double, _ marker: [Int]?) -> CVPixelBuffer {
        let key = [size.0, size.1, Int(grey * 255)] + (marker ?? [])
        if let b = made[key] { return b }
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, size.0, size.1, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &made)
        let b = made!, (w, h) = size, row = CVPixelBufferGetBytesPerRow(b)
        CVPixelBufferLockBaseAddress(b, [])
        let p = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self), g = UInt8(grey * 255)
        for y in (0..<8).map({ ($0 * 2 + 1) * h / 16 }) + [h / 2] { memset(p + y * row, Int32(g), w * 4) }
        if let marker {
            for (i, f) in marker.enumerated() {
                let q = p + h / 32 * row + (2 * i + 1) * w / 64 * 4
                (q[0], q[1], q[2]) = (f & 4 != 0 ? 255 : 0, f & 2 != 0 ? 255 : 0, f & 1 != 0 ? 255 : 0)
            }
        }
        CVPixelBufferUnlockBaseAddress(b, [])
        self.made[key] = b
        order.append(key)
        if order.count > 24 { self.made[order.removeFirst()] = nil }
        return b
    }
}
