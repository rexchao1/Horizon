import AppKit
import CoreGraphics
import CVirtualDisplay
import HorizonCore
import IOKit
import QuartzCore

/// Read-only facts about the displays macOS sees.
public enum Displays {
    public static var horizonVendor: UInt32 { HZVirtualDisplayVendor }

    public static func online() -> [CGDirectDisplayID] {
        if let standIn { return standIn.online }
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(32, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    public static func screen(for id: CGDirectDisplayID) -> NSScreen? {
        if let standIn { return standIn.screen(id) }
        return NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
    }

    public static func facts() -> [DisplayFacts] {
        online().map { id in
            let mode = seen(id), name = screen(for: id)?.localizedName ?? productName(of: id) ?? "Display \(id)"
            return DisplayFacts(id: id, name: name, vendor: CGDisplayVendorNumber(id),
                                pixelsWide: mode?.pixelWidth ?? 0, pixelsHigh: mode.map { $0.height * $0.pixelWidth / max(1, $0.width) } ?? 0,
                                refreshRate: mode?.refreshRate ?? 0, isBuiltIn: CGDisplayIsBuiltin(id) != 0,
                                isHorizon: CGDisplayVendorNumber(id) == horizonVendor && !name.contains("(simulated)"))
        }
    }

    /// The name the display gives itself. AppKit leaves out mirrored displays, and glasses often start mirrored.
    static func productName(of id: CGDirectDisplayID) -> String? {
        if let standIn { return standIn.facts(id)?.name }
        var all: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebuffer"), &all) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(all) }
        while case let service = IOIteratorNext(all), service != 0 {
            defer { IOObjectRelease(service) }
            guard let a = IORegistryEntryCreateCFProperty(service, "DisplayAttributes" as CFString, nil, 0)?.takeRetainedValue() as? [String: Any],
                  let product = a["ProductAttributes"] as? [String: Any],
                  (product["LegacyManufacturerID"] as? NSNumber)?.uint32Value == CGDisplayVendorNumber(id),
                  (product["ProductID"] as? NSNumber)?.uint32Value == CGDisplayModelNumber(id) else { continue }
            return product["ProductName"] as? String
        }
        return nil
    }

    public static func refreshRate(_ id: CGDirectDisplayID) -> Int { Int((seen(id)?.refreshRate ?? 0).rounded()) }

    /// The mode a display is in. When a display comes back after another was removed, macOS 27.0.1 stops naming any mode of the last
    /// one in its list to this process, for as long as it runs, while other processes see them all. Its bounds stay right.
    public static func seen(_ id: CGDirectDisplayID) -> ModeOffer? {
        if let m = standIn?.facts(id)?.mode { return m }
        if standIn == nil, let m = CGDisplayCopyDisplayMode(id) { return ModeOffer(width: m.width, height: m.height, pixelWidth: m.pixelWidth, refreshRate: m.refreshRate) }
        let b = CGDisplayBounds(id).size
        // Of the Mac's own and of strange displays nothing is known then, and nothing is changed.
        guard b.width >= 16, CGDisplayVendorNumber(id) == horizonVendor || GlassesMatcher.isGlasses(vendor: CGDisplayVendorNumber(id)) else { return nil }
        let scale = CGDisplayVendorNumber(id) == horizonVendor && CGDisplayModelNumber(id) == 2 ? 2 : 1
        return ModeOffer(width: Int(b.width), height: Int(b.height), pixelWidth: Int(b.width) * scale, refreshRate: Double(screen(for: id)?.maximumFramesPerSecond ?? 0))
    }

    public static func modes(of id: CGDirectDisplayID) -> [String] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
        var seen = Set<String>()
        return modes.map { "\($0.pixelWidth)x\($0.pixelHeight) px (\($0.width)x\($0.height) pt) @\(Int($0.refreshRate.rounded()))" }
            .filter { seen.insert($0).inserted }
    }

    /// Everything that must be the same after a session as before it.
    public struct Snapshot: Equatable, CustomStringConvertible {
        public struct Entry: Equatable {
            public var id: CGDirectDisplayID
            public var bounds: CGRect
            public var mode: String
            public var mirrors: CGDirectDisplayID
        }
        public var main: CGDirectDisplayID
        public var entries: [Entry]
        public var description: String {
            entries.map { "  \($0.id == main ? "*" : " ")\($0.id)  \($0.bounds)  \($0.mode)\($0.mirrors == 0 ? "" : "  mirrors \($0.mirrors)")" }.joined(separator: "\n")
        }
    }

    public static func snapshot() -> Snapshot {
        Snapshot(main: CGMainDisplayID(), entries: online().sorted().map { id in
            let m = seen(id)
            return .init(id: id, bounds: CGDisplayBounds(id),
                         mode: m.map { "\($0.pixelWidth)x\($0.height * $0.pixelWidth / max(1, $0.width))@\($0.refreshRate)" } ?? "?", mirrors: CGDisplayMirrorsDisplay(id))
        })
    }

    static func offers(_ id: CGDirectDisplayID) -> ([CGDisplayMode?], [ModeOffer]) {
        if let standIn { let all = standIn.facts(id)?.offers ?? []; return (all.map { _ in nil }, all) }
        // Without this option macOS leaves out the 2x modes.
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []).filter { $0.isUsableForDesktopGUI() }
        return (modes, modes.map { ModeOffer(width: $0.width, height: $0.height, pixelWidth: $0.pixelWidth, refreshRate: $0.refreshRate) })
    }

    /// A mode to switch to. Without `mode` this process cannot name it, see `seen`, and another one has to.
    public struct Target {
        public var offer: ModeOffer
        var mode: CGDisplayMode?
    }

    /// One change to several displays at once, so the screens blink once. `.forAppOnly` means
    /// WindowServer undoes it when the process ends, including after a crash.
    public struct Change {
        public var origins: [CGDirectDisplayID: CGPoint] = [:]
        public var modes: [CGDirectDisplayID: Target] = [:]
        public var unmirror: [CGDirectDisplayID] = []
        public init() {}
        public var isEmpty: Bool { origins.isEmpty && modes.isEmpty && unmirror.isEmpty }
    }

    public static func apply(_ change: Change) throws {
        guard !change.isEmpty else { return }
        requests += 1
        if let standIn { return try standIn.apply(change) }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { throw SystemError("macOS would not start arranging displays.") }
        var result = CGError.success
        for id in change.unmirror where result == .success { result = CGConfigureDisplayMirrorOfDisplay(config, id, kCGNullDirectDisplay) }
        let outside = change.modes.filter { $0.value.mode == nil }
        for (id, t) in change.modes where result == .success { if let mode = t.mode { result = CGConfigureDisplayWithDisplayMode(config, id, mode, nil) } }
        for (id, p) in change.origins where result == .success && outside[id] == nil { result = CGConfigureDisplayOrigin(config, id, Int32(p.x), Int32(p.y)) }
        guard result == .success else {
            CGCancelDisplayConfiguration(config)
            throw SystemError("macOS refused the display arrangement (error \(result.rawValue)).")
        }
        result = CGCompleteDisplayConfiguration(config, .forAppOnly)
        guard result == .success else { throw SystemError("macOS refused the display arrangement (error \(result.rawValue)).") }
        for (id, t) in outside {
            let p = change.origins[id] ?? CGDisplayBounds(id).origin, o = t.offer
            let helper = Process()
            helper.executableURL = Bundle.main.executableURL
            helper.arguments = [helperFlag] + [Int(id), o.width, o.height, o.pixelWidth, Int(o.refreshRate.rounded()), Int(p.x), Int(p.y)].map(String.init)
            // Not waited for: whoever arranges looks at what comes of it anyway.
            try helper.run()
            onHelper?()
        }
    }

    /// How often Horizon has asked for another arrangement. For the robot.
    nonisolated(unsafe) public private(set) static var requests = 0

    /// What a helper changed does not end with this process, so `EscapeGuard` must know.
    nonisolated(unsafe) public static var onHelper: (@Sendable () -> Void)?

    static let helperFlag = "--set-display"
    /// What the app does instead of being the app when `apply` started it. For the login session, because a change for the app only
    /// would end with this process; `restoreSaved` takes it back, and a monitor's ends with the monitor.
    public static func helpIfAsked(_ arguments: [String] = CommandLine.arguments) {
        guard arguments.count > 1, arguments[1] == helperFlag else { return }
        let n = arguments.dropFirst(2).compactMap(Int.init)
        guard n.count == 7, let id = CGDirectDisplayID(exactly: n[0]) else { exit(2) }
        let (modes, offers) = offers(id)
        guard let i = offers.firstIndex(where: { $0.width == n[1] && $0.height == n[2] && $0.pixelWidth == n[3] && (n[4] == 0 || abs($0.refreshRate - Double(n[4])) < 1) }) else { exit(3) }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { exit(4) }
        guard let mode = modes[i], CGConfigureDisplayWithDisplayMode(config, id, mode, nil) == .success, CGConfigureDisplayOrigin(config, id, Int32(n[5]), Int32(n[6])) == .success else {
            CGCancelDisplayConfiguration(config)
            exit(5)
        }
        exit(CGCompleteDisplayConfiguration(config, .forSession) == .success ? 0 : 6)
    }

    /// Returns displays to the arrangement the user saved. Changes nothing the user set.
    public static func restoreSaved() { if let standIn { return standIn.restoreSaved() }; CGRestorePermanentDisplayConfiguration() }

    /// The mode the glasses should run in, or nil if they are already in it or do not offer it.
    public static func glassesMode(_ id: CGDirectDisplayID, calm: Bool = false) -> Target? {
        let (modes, offers) = offers(id), now = seen(id)
        guard !modes.isEmpty else {
            // Their own size, which every 1S offers at both rates. An ultrawide picture stays as it is.
            guard let now, now.width == 1920, now.height == 1200, now.refreshRate != (calm ? 60 : 120) else { return nil }
            return Target(offer: ModeOffer(width: 1920, height: 1200, pixelWidth: 1920, refreshRate: calm ? 60 : 120))
        }
        guard let i = ModeChoice.glasses(offers, calm: calm) else { return nil }
        return now?.width == offers[i].width && now?.height == offers[i].height && now?.refreshRate == offers[i].refreshRate ? nil : Target(offer: offers[i], mode: modes[i])
    }
}

public struct SystemError: LocalizedError {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

extension StartTuning {
    /// From HORIZON_START, or the defaults.
    public static let current: StartTuning = {
        guard let text = ProcessInfo.processInfo.environment["HORIZON_START"] else { return StartTuning() }
        if let t = StartTuning(text) { return t }
        FileHandle.standardError.write(Data("HORIZON_START is not understood and was ignored: \(text)\n".utf8))
        return StartTuning()
    }()
}

extension Displays {
    /// The places of those displays that are there and have a real mode; a new one reads 1 x 1 at first.
    public static func places(_ ids: some Sequence<CGDirectDisplayID>) -> [UInt32: DisplayPlace] {
        let there = Set(online())
        var places: [UInt32: DisplayPlace] = [:]
        for id in ids where there.contains(id) {
            if let m = seen(id), m.width >= 16 { places[id] = DisplayPlace(bounds: CGDisplayBounds(id), pixelsWide: m.pixelWidth) }
        }
        return places
    }

    /// Returns once `isReady` and no display has changed for `quiet` milliseconds, or after `limit`.
    @MainActor @discardableResult
    public static func waitUntilQuiet(_ quiet: Double, limit: Double, poll: Double, _ isReady: () -> Bool = { true }) async throws -> Bool {
        var steadiness = Steadiness<[UInt32: DisplayPlace]>()
        let end = CACurrentMediaTime() + limit / 1000
        while true {
            let now = CACurrentMediaTime()
            if steadiness.seconds(places(online()), at: now) >= quiet / 1000, isReady() { return true }
            if now >= end { return false }
            try await Task.sleep(for: .milliseconds(poll))
        }
    }
}

/// Holds the arrangement last asked for against what macOS makes of it.
@MainActor
public final class ArrangementKeeper {
    private var check: ArrangementCheck
    public let tuning: StartTuning

    public init(_ tuning: StartTuning) {
        self.tuning = tuning
        check = ArrangementCheck(tuning)
    }

    private var last = 0.0
    /// `isNew`: not only the same once more because macOS has overridden it.
    public func arranged(_ plan: [UInt32: DisplayPlace], isNew: Bool = false) {
        if isNew { check.renew(tuning) }
        check.arranged(plan)
        last = CACurrentMediaTime()
    }
    public var isAsPlanned: Bool { Displays.places(check.plan.keys) == check.plan }

    /// Waits until the arrangement holds, calling `again` when macOS has overridden it. True if it is as planned.
    public func settle(again: () async throws -> Void) async throws -> Bool {
        let end = CACurrentMediaTime() + tuning.arrangedLimit / 1000
        while CACurrentMediaTime() < end {
            switch look() {
            case .asPlanned: return true
            case .accepted: return false
            case .arrangeAgain: try await again()
            case .wait: break
            }
            try await Task.sleep(for: .milliseconds(tuning.poll))
        }
        return isAsPlanned
    }

    /// Puts late overrides right until a few seconds after the last arrangement, for as long as `goesOn`, except while something else is arranging.
    public func watch(while goesOn: () -> Bool, isBusy: () -> Bool = { false }, again: () async throws -> Void) async throws {
        last = max(last, CACurrentMediaTime())
        while CACurrentMediaTime() < last + tuning.watch / 1000, goesOn() {
            if isBusy() { last = CACurrentMediaTime() } else if look() == .arrangeAgain { try await again() }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func look() -> ArrangementCheck.Verdict { check.look(Displays.places(check.plan.keys), at: CACurrentMediaTime()) }
}

/// Owns the virtual monitors. Dropping this object removes them.
@MainActor
public final class VirtualMonitors {
    public struct Request: Sendable {
        public var slot: Int, resolution: Resolution, shape: Shape, sharp: Bool
        /// Not 0 when another monitor of this slot is still there: macOS shows only one of two with the same serial number.
        var copy = 0
        public init(slot: Int, resolution: Resolution, shape: Shape = .normal, sharp: Bool) { (self.slot, self.resolution, self.shape, self.sharp) = (slot, resolution, shape, sharp) }
        public init(_ p: Placement, sharp: Bool) { self.init(slot: p.slot, resolution: p.resolution, shape: p.shape, sharp: sharp) }
    }
    private struct Made: @unchecked Sendable {
        var slot: Int, shape: Shape, token: Int, copy: Int, display: VirtualScreen
    }

    public private(set) var ids: [Int: CGDirectDisplayID] = [:]
    /// How long macOS took to answer for each monitor.
    public private(set) var answerTimes: [Int: String] = [:]
    private var displays: [Int: Made] = [:]
    /// Still there, but another one has taken their slot.
    private var retired: [Made] = []
    public var everyID: Set<CGDirectDisplayID> { Set((Array(displays.values) + retired).map(\.display.displayID)) }
    /// Every monitor made, also those macOS keeps off. It cannot turn one shape into the other: that one has to be removed and made again.
    public var shapes: [Int: Shape] { displays.mapValues(\.shape) }
    /// Made, and not in use yet.
    public var keptOff: Set<CGDirectDisplayID> { Set(displays.filter { ids[$0.key] == nil }.map(\.value.display.displayID)) }
    /// Of those not in `ids` yet, the ones macOS shows by now.
    public var arrived: Set<Int> {
        let late = displays.filter { ids[$0.key] == nil }
        guard !late.isEmpty else { return [] }
        let places = Displays.places(late.values.map(\.display.displayID))
        return Set(late.filter { places[$0.value.display.displayID] != nil }.keys)
    }
    public func adopt() { for slot in arrived { ids[slot] = displays[slot]?.display.displayID } }
    /// `create` or `replace` is at work.
    public private(set) var isBusy = false
    /// macOS keeps a monitor off for longer than usual while `create` or `replace` waits for it.
    public var onWaiting: (() -> Void)?
    public struct NotListed: LocalizedError {
        public var slot: Int
        public var errorDescription: String? { "macOS has not turned on monitor \(slot + 1). If it asks on the Mac's screen what to do with the new display, choose to extend." }
    }
    private var lastToken = 0
    /// macOS took a monitor away without being asked.
    public var onLost: ((Int) -> Void)?
    /// These calls wait for WindowServer, which must hold up neither the interface nor the threads Swift shares.
    private nonisolated static let queue = DispatchQueue(label: "Horizon monitors", qos: .userInitiated, attributes: .concurrent)
    private nonisolated static func work(_ act: @escaping @Sendable () -> Void) { if let s = Displays.standIn { s.work(act) } else { queue.async(execute: act) } }

    public init() {}
    public nonisolated static var isSupported: Bool { Displays.standIn != nil || HZVirtualDisplay.isSupported() }

    /// Returns once all of them are usable. After an error, `removeAll` removes those that were made. After `NotListed`, thrown when macOS
    /// keeps one off for `limit` seconds, that one stays, and `arrived` tells when it is there.
    public func create(_ requests: [Request], tuning: StartTuning = .current, limit: Double) async throws {
        isBusy = true
        defer { isBusy = false }
        let new = requests.filter { displays[$0.slot] == nil }
        if tuning.creation == .single {
            for r in new {
                try await make([[r]])
                try await waitUntilListed([r.slot], poll: tuning.poll, limit: limit)
            }
        } else {
            try await make(tuning.creation == .parallel ? new.map { [$0] } : [new])
        }
        try await waitUntilListed(requests.map(\.slot), poll: tuning.poll, limit: limit)
    }

    /// Another monitor for the slot. The old one stays until `removeRetired`, so that the new one gets another place in macOS's list.
    public func replace(_ request: Request, tuning: StartTuning = .current, limit: Double) async throws {
        var r = request
        if let old = displays[r.slot] {
            r.copy = (old.copy + 1) % 8
            retired.append(old)
            displays[r.slot] = nil
            ids[r.slot] = nil
        }
        try await create([r], tuning: tuning, limit: limit)
    }

    public func removeRetired(tuning: StartTuning = .current) async {
        let old = retired
        retired = []
        await take(old, tuning)
    }

    /// Batches at the same time, the monitors within one after another.
    private func make(_ batches: [[Request]]) async throws {
        let jobs = batches.map { batch in
            batch.map { r in
                lastToken += 1
                return (request: r, token: lastToken)
            }
        }
        var failure: Error?
        await withTaskGroup(of: [Result<Made, Error>].self) { group in
            for job in jobs {
                group.addTask {
                    do {
                        // One that appears after this has given up is dropped, which removes it.
                        return try await limited(6, "macOS") {
                            await withCheckedContinuation { c in
                                Self.work { c.resume(returning: job.map { j in Result { try Self.make(j.request, j.token, for: self) } }) }
                            }
                        }
                    } catch { return [.failure(error)] }
                }
            }
            for await results in group {
                for result in results {
                    switch result {
                    // Kept even when another one failed, so that `removeAll` knows about it.
                    case .success(let made):
                        displays[made.slot] = made
                        answerTimes[made.slot] = "\(Int(made.display.createSeconds * 1000)) + \(Int(made.display.applySeconds * 1000)) ms"
                    case .failure(let error): failure = failure ?? error
                    }
                }
            }
        }
        if let failure { throw failure }
    }

    /// What macOS is asked for. The wanted size goes first, because a new monitor opens in it, unless macOS might crash
    /// on that: then the standard one does, and `modeChange` switches. Ultrawide ones are only proven at 2x.
    public nonisolated static func offer(_ r: Request) -> (sizes: [NSValue], hiDPI: Bool) {
        let hiDPI = r.sharp || r.shape == .ultrawide
        func sizes(_ first: Resolution) -> [NSValue] {
            ([first] + Resolution.allCases.filter { $0 != first }).map { NSValue(size: NSSize(width: $0.pointsWide * (r.shape == .ultrawide ? 2 : 1), height: $0.pointsHigh)) }
        }
        let wanted = sizes(r.resolution)
        return (HZVirtualDisplay.refusal(forSizes: wanted, hiDPI: hiDPI) == nil ? wanted : sizes(.standard), hiDPI)
    }

    private nonisolated static func make(_ r: Request, _ token: Int, for owner: VirtualMonitors?) throws -> Made {
        let (sizes, hiDPI) = offer(r)
        // An ultrawide one is another monitor to macOS, or it would remember the wrong size for the slot.
        let serial = UInt32(r.slot + 1 + (r.shape == .ultrawide ? 100 : 0) + r.copy * 1000)
        // The pool, because a reference left in one would keep the monitor on after it was removed.
        return try autoreleasepool {
            let terminated = { [weak owner] in MainActor.assumeIsolated { owner?.lost(r.slot, token) } ?? () }
            let name = "Horizon \(r.slot + 1)"
            let display: VirtualScreen = try Displays.standIn?.make(name, sizes: sizes.map(\.sizeValue), hiDPI: hiDPI, terminated: terminated)
                ?? HZVirtualDisplay(name: name, serial: serial, sizes: sizes, hiDPI: hiDPI, refreshRates: [60], terminated: terminated)
            return Made(slot: r.slot, shape: r.shape, token: token, copy: r.copy, display: display)
        }
    }

    /// The token, because this can arrive late, when the slot already has its next monitor.
    private func lost(_ slot: Int, _ token: Int) {
        guard displays[slot]?.token == token else { return }
        displays[slot] = nil
        ids[slot] = nil
        onLost?(slot)
    }

    private func waitUntilListed(_ slots: [Int], poll: Double, limit: Double) async throws {
        let start = CACurrentMediaTime(), end = start + limit
        var hasTold = false
        while true {
            let places = Displays.places(slots.compactMap { displays[$0]?.display.displayID })
            for slot in slots { if let id = displays[slot]?.display.displayID, places[id] != nil { ids[slot] = id } }
            guard let missing = slots.first(where: { ids[$0] == nil }) else { return }
            let now = CACurrentMediaTime()
            if now >= end { throw NotListed(slot: missing) }
            if now - start > 1.5, !hasTold { hasTold = true; onWaiting?() }
            try await Task.sleep(for: .milliseconds(poll))
        }
    }

    /// The mode change a monitor needs, or nil when it already has it.
    public func modeChange(_ p: Placement, sharp: Bool) -> Displays.Target? {
        guard let id = ids[p.slot] else { return nil }
        let (modes, offers) = Displays.offers(id), now = Displays.seen(id)
        guard !modes.isEmpty else {
            guard let now, now.width != p.pointsWide || now.height != p.pointsHigh else { return nil }
            return .init(offer: ModeOffer(width: p.pointsWide, height: p.pointsHigh, pixelWidth: p.pointsWide * (now.pixelWidth / now.width), refreshRate: 0))
        }
        // A Mac that refuses the 2x size still gets the monitor, only less sharp. Without the wanted size at all it stays as it
        // opened: text of another size is better than no monitor.
        guard let i = ModeChoice.monitor(offers, wide: p.pointsWide, high: p.pointsHigh, sharp: sharp) ?? ModeChoice.monitor(offers, wide: p.pointsWide, high: p.pointsHigh, sharp: false) else { return nil }
        return now?.width == offers[i].width && now?.pixelWidth == offers[i].pixelWidth ? nil : .init(offer: offers[i], mode: modes[i])
    }

    /// What macOS really made, in pixels.
    public func pixels(slot: Int) -> (Int, Int)? { ids[slot].flatMap(Displays.seen).map { ($0.pixelWidth, $0.height * $0.pixelWidth / $0.width) } }

    public func removeAll(tuning: StartTuning = .current) async {
        await remove(Set(displays.keys), tuning: tuning)
        await removeRetired(tuning: tuning)
    }

    public func remove(_ slots: Set<Int>, tuning: StartTuning = .current) async {
        let old = displays.values.filter { slots.contains($0.slot) }
        for slot in slots {
            displays[slot] = nil
            ids[slot] = nil
            answerTimes[slot] = nil
        }
        await take(old, tuning)
    }

    private func take(_ old: [Made], _ tuning: StartTuning) async {
        guard !old.isEmpty else { return }
        let gone = old.map(\.display.displayID)
        let batches = tuning.removal == .parallel ? old.map { [$0] } : [old]
        try? await limited(3, "macOS") {
            await withTaskGroup(of: Void.self) { group in
                for batch in batches {
                    group.addTask {
                        await withCheckedContinuation { c in
                            Self.work {
                                for made in batch { autoreleasepool { made.display.invalidate() } }
                                c.resume()
                            }
                        }
                    }
                }
            }
        }
        let end = CACurrentMediaTime() + 1.8
        while CACurrentMediaTime() < end, !Set(Displays.online()).isDisjoint(with: gone) { try? await Task.sleep(for: .milliseconds(tuning.poll)) }
    }
}
