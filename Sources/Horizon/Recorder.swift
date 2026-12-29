import AppKit
import Carbon.HIToolbox
import HorizonCore
import HorizonGlasses
import HorizonGuard
import HorizonRender
import HorizonSystem

/// Horizon's own log, `EventLog`, for the whole app. Nothing is written in tests and drawings, where nobody opens it.
enum Events {
    nonisolated(unsafe) private(set) static var log: EventLog?
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    static func open() { if log == nil { log = EventLog(directory: eventDirectory(data: horizonDataDirectory()), by: "app", version: version) } }
    static func note(_ name: StaticString, _ values: KeyValuePairs<StaticString, EventLog.Value> = [:]) { log?.note(name, values) }

    /// Of an error only the kind and number: macOS's own words may name files, apps or displays.
    static func failed(_ doing: StaticString, _ error: Error) {
        guard let log else { return }
        let e = error as NSError
        let kind: EventLog.Value = switch true {
        case error is SystemError: words(of: error.localizedDescription) ?? "Horizon's own"
        case e.domain.contains("ScreenCaptureKit"): "screen recording"
        case e.domain == NSPOSIXErrorDomain: "system"
        case e.domain == NSCocoaErrorDomain: "Cocoa"
        default: "other"
        }
        log.note("failed", ["doing": .init(words: doing), "kind": kind, "code": .init(e.code)])
    }

    /// What the wearer was told, as far as these are Horizon's own words. The rest of a sentence may hold names, so it is left out.
    static func told(_ text: String?, _ old: String?) {
        guard let text, text != old else { return }
        note("told the wearer", ["what": words(of: text) ?? "something else"])
    }

    private static func words(of text: String) -> EventLog.Value? { known.first { text.hasPrefix($0.description) }.map { .init(words: $0) } }
    private static let known: [StaticString] = [
        "macOS would not start arranging displays", "macOS refused the display arrangement", "macOS did not answer", "macOS shows the picture of another monitor", "macOS removed monitor",
        "macOS keeps stopping the picture", "macOS's display service stopped answering", "Horizon did not answer", "Horizon was stuck",
        "Screen recording cannot see monitor", "This version of macOS does not offer virtual displays", "This Mac has no screen on", "Monitor ",
        "The glasses' display is not ready", "The glasses did not come back", "The glasses came back but cannot be used yet", "The glasses are running at", "The monitors could not be changed", "No motion from the glasses",
    ]

    static func phase(_ p: SessionPhase) {
        guard log != nil else { return }
        switch p {
        case .idle: note("phase", ["is": "idle"])
        case .starting(let step): note("phase", ["is": "starting", "step": .init(step)])
        case .running: note("phase", ["is": "running"])
        case .waitingForGlasses: note("phase", ["is": "waiting for glasses"])
        case .stopping: note("phase", ["is": "stopping"])
        case .failed: note("phase", ["is": "failed"])
        }
    }

    /// Pictures since the last time, about every ten seconds.
    static func pictures(_ f: FrameStatistics) {
        note("pictures", ["drawn": .init(f.drawn), "late": .init(f.late), "missed": .init(f.missed), "longest ms": .init(f.interval.percentile(1))])
    }

    static func name(of key: HotKeys.Key) -> EventLog.Value {
        switch (key.code, key.shift) {
        case (kVK_Escape, _): key.isBare ? "close quick bar" : "stop"
        case (kVK_ANSI_R, false): "recenter"
        case (kVK_ANSI_R, true): "recenter level"
        case (kVK_ANSI_F, _): "focus"
        case (kVK_Tab, _): "next monitor"
        case (kVK_ANSI_B, _): "quick bar"
        case (kVK_ANSI_G, _): "glance"
        case (kVK_ANSI_H, _): "pause"
        case (kVK_ANSI_E, _): "crisp text"
        case (kVK_ANSI_Minus, _): "less look-ahead"
        case (kVK_ANSI_Equal, _): "more look-ahead"
        case (kVK_ANSI_P, _): "pointer here"
        case (kVK_ANSI_V, _): "voice"
        case (kVK_ANSI_W, _): "something went wrong"
        case (kVK_ANSI_1, false), (kVK_ANSI_2, false), (kVK_ANSI_3, false), (kVK_ANSI_4, false): "focus a monitor"
        case (_, true): "send window"
        default: "another"
        }
    }
}

/// Notices what changes and writes it down, so that the rest of the app needs to know little about the log.
@MainActor
final class Recorder {
    private unowned let model: AppModel
    private var next = 0.0
    private var seen: [String: EventLog.Value] = [:]
    private var layout: [Placement] = [], pending: (layout: [Placement], since: Double)?
    private var observers: [NSObjectProtocol] = []

    init(_ model: AppModel) { self.model = model }

    /// Once, when the app has really started.
    func begin() {
        Events.open()
        Events.note("opened")
        CGDisplayRegisterReconfigurationCallback({ id, flags, _ in Recorder.displayChanged(id, flags) }, nil)
        for id in Displays.online() { Self.kinds[id] = Self.kind(id) }
        let workspace = NSWorkspace.shared.notificationCenter
        for (name, words) in [(NSWorkspace.willSleepNotification, "Mac goes to sleep"), (NSWorkspace.didWakeNotification, "Mac wakes"), (NSWorkspace.screensDidSleepNotification, "screens sleep"),
                              (NSWorkspace.screensDidWakeNotification, "screens wake"), (NSWorkspace.activeSpaceDidChangeNotification, "Space changed"),
                              (NSWorkspace.sessionDidResignActiveNotification, "another user's screen"), (NSWorkspace.sessionDidBecomeActiveNotification, "back to this user")] as [(Notification.Name, StaticString)] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: nil) { _ in Events.note(words) })
        }
    }

    func started() {
        seen = [:]
        layout = []
        pending = nil
        Events.note("start", ["glasses": .init(model.session.isGlassesSession), "monitors": .init(model.shown.placements.count)])
        look(at: upSeconds() + 1)
    }

    /// About twenty times a second while a session runs; looks five times a second.
    func look(at now: Double = upSeconds()) {
        guard Events.log != nil, now >= next else { return }
        next = now + 0.2
        for (name, value) in state where seen[name.description] != value {
            // What is ordinary at the start is not news.
            if seen[name.description] != nil || value != false { Events.note(name, ["is": value]) }
            seen[name.description] = value
        }
        // A monitor being dragged changes all the time: only where it ends up counts.
        let hangs = model.shown.placements
        if hangs != pending?.layout { pending = (hangs, now) }
        if hangs != layout, let since = pending?.since, now - since > 0.5 || layout.isEmpty {
            for p in hangs where !layout.contains(p) {
                Events.note("monitor hangs", ["monitor": .init(p.slot + 1), "yaw": .init(p.yaw), "pitch": .init(p.pitch), "width": .init(p.width), "curve": .init(p.curve), "lean": .init(p.lean),
                                              "text": .init(p.resolution), "shape": .init(p.shape)])
            }
            for p in layout where !hangs.contains(where: { $0.slot == p.slot }) { Events.note("monitor taken away", ["monitor": .init(p.slot + 1)]) }
            layout = hangs
        }
    }

    private var state: [(StaticString, EventLog.Value)] {
        let s = model.session
        return [("tracking", .init(s.scene.trackingMode)), ("motion used", .init(s.scene.usesGlassesMotion)), ("paused", .init(s.isPaused)), ("looks at the Mac", .init(s.isAway)),
                ("focus", s.scene.focusedSlot.map { .init($0 + 1) } ?? "none"), ("quick bar", .init(model.bar.isOpen)), ("menu", .init(model.menu.isOpen)),
                ("glasses hold", .init(s.glassesHold)), ("screen size", .init(s.screenSize)), ("low heat", .init(s.runsCool)), ("ultrawide", .init(s.scene.canvas != nil)),
                ("glasses wide", .init(s.glasses?.pixelsWide ?? 0)), ("glasses high", .init(s.glasses?.pixelsHigh ?? 0)), ("glasses rate", .init(s.glasses?.refreshRate ?? 0))]
    }

    func glasses(_ new: GlassesControl.State, before old: GlassesControl.State) {
        guard Events.log != nil else { return }
        if new.link != old.link {
            switch new.link {
            case .off: Events.note("glasses link", ["is": "off"])
            // It tries again every few seconds without glasses; that is not news.
            case .noNetwork, .connecting: if old.link == .connected { Events.note("glasses link", ["is": "lost"]) }
            case .connected: Events.note("glasses link", ["is": "connected"])
            case .failed: if old.link == .connected { Events.note("glasses link", ["is": "failed"]) }
            }
        }
        for s in ControlWire.Setting.allCases { if let v = new.settings[s], v != old.settings[s] { Events.note("glasses setting", ["which": .init(s), "value": .init(v), "borrowed": .init(new.borrowed[s] != nil)]) } }
        if new.buttons != old.buttons {
            switch new.buttons {
            case .glasses: Events.note("glasses buttons", ["with": "glasses"])
            case .horizon: Events.note("glasses buttons", ["with": "Horizon"])
            case .takingOver, .givingBack: break
            }
        }
        if new.buttonsProblem != nil, old.buttonsProblem == nil { Events.note("glasses buttons refused") }
    }

    /// Everything at once, for the moment someone says that something is wrong.
    func wentWrong() {
        Events.note("went wrong")
        next = 0
        let s = model.session, d = Displays.online()
        for (name, value) in state { Events.note(name, ["is": value]) }
        Events.phase(s.phase)
        Events.note("then", ["window open": .init(s.window != nil), "settled": .init(s.isSettled), "black": .init(s.scene.isBlack), "displays": .init(d.count), "monitors": .init(s.monitorIDs.count),
                             "pointer on": s.slotUnderPointer().map { .init($0 + 1) } ?? "none", "motion age ms": .init(min(s.pose.age, 99) * 1000), "macOS refuses the network": .init(s.link.isRefused)])
        for id in d { Self.note(id, "display there") }
        Events.log?.flush(within: 0)
    }

    // MARK: Displays

    private enum Kind: CaseIterable { case mac, glasses, horizon, other }
    /// Kept, because nothing can be asked about one that has gone.
    private static var kinds: [CGDirectDisplayID: Kind] = [:]
    private static func kind(_ id: CGDirectDisplayID) -> Kind {
        let vendor = CGDisplayVendorNumber(id)
        return CGDisplayIsBuiltin(id) != 0 ? .mac : vendor == Displays.horizonVendor ? .horizon : GlassesMatcher.isGlasses(vendor: vendor) ? .glasses : .other
    }

    private nonisolated static func displayChanged(_ id: CGDirectDisplayID, _ flags: CGDisplayChangeSummaryFlags) {
        // Said before every change too, and then nothing is known yet.
        guard !flags.contains(.beginConfigurationFlag) else { return }
        // macOS calls on the main thread; should that change, nothing is written.
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated {
            if flags.contains(.removeFlag) {
                Events.note("display gone", ["id": .init(id), "kind": .init(kinds.removeValue(forKey: id) ?? .other)])
                return
            }
            if flags.contains(.addFlag) { kinds[id] = kind(id) }
            if flags.contains(.addFlag) { note(id, "display added") }
            else if flags.contains(.mirrorFlag) { note(id, "display mirrors") }
            else if !flags.isDisjoint(with: [.movedFlag, .setModeFlag, .setMainFlag, .unMirrorFlag, .enabledFlag, .disabledFlag]) { note(id, "display changed") }
        }
    }

    private static func note(_ id: CGDirectDisplayID, _ name: StaticString) {
        let b = CGDisplayBounds(id)
        func whole(_ v: CGFloat) -> EventLog.Value { .init(Double(v).rounded()) }
        Events.note(name, ["id": .init(id), "kind": .init(kinds[id] ?? kind(id)), "x": whole(b.minX), "y": whole(b.minY), "wide": whole(b.width), "high": whole(b.height), "main": .init(CGMainDisplayID() == id)])
    }
}

/// The way out that does not depend on Horizon's main thread, for as long as a session runs.
@MainActor
final class WayOut {
    private var guardian: EscapeGuard?
    private var watch: StallWatch?
    /// The words for the next time Horizon opens: once it is stuck, nothing can be shown.
    nonisolated static func why(_ reason: EscapeRules.Reason?) -> String {
        reason == .stuck ? "Horizon was stuck, so it was ended. Your displays are back as they were."
            : "Horizon did not answer ⌃⌥Escape in time, so it was ended. Your displays are back as they were."
    }

    func open(executable: URL?, stop: @escaping @MainActor @Sendable () -> Void, remember: @escaping @Sendable (String) -> Void) {
        close()
        guard let executable else { return }
        var calls = EscapeGuard.Calls()
        calls.stop = { Events.note("asked to stop by the guardian"); stop() }
        calls.force = { remember(WayOut.why($0)); Events.log?.flush() }
        calls.ready = { Events.note("guardian ready", ["shortcut": .init($0)]) }
        calls.lost = { Events.note("guardian lost") }
        let g = EscapeGuard(executable: executable, log: Events.log, version: Events.version, calls: calls)
        g.start()
        guardian = g
        Displays.onHelper = { g.changedForSession() }
        watch = StallWatch(onStuck: { Events.note("main thread stuck") }, onBack: { Events.note("main thread back", ["seconds": .init($0)]) }, onBeat: { g.beat() })
    }

    func stopping() { guardian?.stopping() }

    /// Everything is back.
    func close() {
        watch?.stop()
        guardian?.over()
        Displays.onHelper = nil
        (watch, guardian) = (nil, nil)
    }
}
