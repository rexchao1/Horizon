import AppKit
import HorizonCore
import HorizonRender
import HorizonSystem
import Observation
import QuartzCore
import ScreenCaptureKit

/// Carries out what `SessionModel` decides, on the real Mac.
@MainActor @Observable
final class Session {
    private(set) var phase = SessionPhase.idle { didSet { Events.phase(phase) } }
    /// Things the user should know that do not stop the session.
    private(set) var advice: String? { didSet { Events.told(advice, oldValue) } }
    private(set) var motionAdvice: String? { didSet { Events.told(motionAdvice, oldValue) } }
    private(set) var windowAdvice: String?
    @ObservationIgnored private var lostSince: CFTimeInterval?
    @ObservationIgnored private var placingSince: CFTimeInterval?
    @ObservationIgnored private var restingSince: CFTimeInterval?
    @ObservationIgnored private var nextReport = 0.0
    @ObservationIgnored var reports = true
    /// A set of monitors macOS would not make.
    @ObservationIgnored private(set) var refusedMonitors: [Int: Shape]?
    @ObservationIgnored private var changesMonitors = false
    @ObservationIgnored private var hiddenSince: CFTimeInterval?
    /// How often macOS has refused an arrangement in a row, when it is asked for again, and what the wearer was told.
    @ObservationIgnored private var refusedArrangements = 0
    @ObservationIgnored private var nextArrangement: CFTimeInterval = 0
    @ObservationIgnored private var toldRefusal: String?
    /// The Mac slept, or a display came or went: whatever macOS did to the monitors meanwhile was not the user.
    @ObservationIgnored private var hasReason = false
    @ObservationIgnored private var arrangedBeside: Set<CGDirectDisplayID> = []
    /// macOS keeps a monitor off, and when the wearer is told next.
    @ObservationIgnored private var nextWaitingNote: CFTimeInterval?
    @ObservationIgnored private var strays = Strays()
    @ObservationIgnored private var nextStrays: CFTimeInterval = 0
    @ObservationIgnored private var strayCount = 0
    private(set) var glasses: DisplayFacts?
    private(set) var monitorIDs: [Int: CGDirectDisplayID] = [:]
    private(set) var isGlassesSession = false
    private(set) var isPaused = false
    /// The wearer looks at the Mac's own screen, so the monitors are out of the way.
    private(set) var isAway = false
    /// One flat picture, held by the glasses or fixed to the head, instead of monitors around the wearer.
    private(set) var isHeld = false
    /// The order of the displays may wait, see `matchArrangement`.
    @ObservationIgnored var waitsToArrange: () -> Bool = { false }
    var needsScreenRecording = false

    @ObservationIgnored let compositor: Compositor
    @ObservationIgnored let scene: SceneState
    @ObservationIgnored let pose = PoseStore()
    @ObservationIgnored let link: GlassesLink
    @ObservationIgnored private let desk: PictureDesk
    @ObservationIgnored private var model = SessionModel()
    @ObservationIgnored private var monitors = VirtualMonitors()
    @ObservationIgnored private var captures: [Int: MonitorCapture] = [:]
    @ObservationIgnored private var policy = CapturePolicy()
    @ObservationIgnored private(set) var window: PictureWindow?
    /// The glasses' signal the window was made for.
    @ObservationIgnored private var windowSignal: Signal?
    private struct Signal: Equatable {
        var id: CGDirectDisplayID, wide: Int, high: Int, rate: Double
        init(_ d: DisplayFacts) { (id, wide, high, rate) = (d.id, d.pixelsWide, d.pixelsHigh, d.refreshRate) }
    }
    /// The window has shown its first picture.
    @ObservationIgnored private var hasShown = Flag()
    @ObservationIgnored private var timer: Ticker?
    @ObservationIgnored private var isSlow = false
    @ObservationIgnored private var nextChecks: CFTimeInterval = 0
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var changedDisplays = false
    @ObservationIgnored private var remembered: [Windows.Remembered] = []
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// Pictures being started again, how often that was tried, and when to try next.
    @ObservationIgnored private var revivals: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var attempts: [Int: Int] = [:]
    @ObservationIgnored private var nextAttempt: [Int: CFTimeInterval] = [:]
    @ObservationIgnored private var resuming: Task<Void, Never>?
    @ObservationIgnored private var resizing: Task<Void, Never>?
    @ObservationIgnored private var nextResume: CFTimeInterval = 0
    @ObservationIgnored private var arranged: [Int: Resolution] = [:]
    @ObservationIgnored private var arrangedAround: Set<CGDirectDisplayID> = []
    @ObservationIgnored private var arrangedFor: [Placement] = []
    @ObservationIgnored private var arrangedPlan: Arrangement.Plan?
    /// When something was last being dragged.
    @ObservationIgnored private var lastDrag = 0.0
    @ObservationIgnored private var nextLook = 0.0
    @ObservationIgnored private var lastPointerSlot: Int?
    @ObservationIgnored private var displayCheck: Task<Void, Never>?
    @ObservationIgnored var tuning = StartTuning.current
    @ObservationIgnored private var keeper = ArrangementKeeper(.current)
    /// Puts late overrides by macOS right during the first seconds.
    @ObservationIgnored private var keeping: Task<Void, Never>?
    /// What can be recorded, asked for while the monitors are still being arranged.
    @ObservationIgnored private var earlyContent: Task<Recordable, Error>?
    /// When each part of the last start and stop was done.
    @ObservationIgnored private(set) var startTimes = Timeline(at: 0)
    @ObservationIgnored private(set) var stopTimes = Timeline(at: 0)
    @ObservationIgnored private var wantedMode = TrackingMode.around
    /// What is changed behind a black picture, one after another.
    @ObservationIgnored private var switching: Task<Void, Never>?
    @ObservationIgnored private var switches = 0
    @ObservationIgnored private var lookAway = LookAway()
    @ObservationIgnored private var pointer = (at: CGPoint.zero, moved: 0.0, onMac: false)
    @ObservationIgnored private var calibration: GlassesCalibration?
    @ObservationIgnored private var arrangedCool = false
    /// The glasses' own chip holds the picture still, as they say themselves. Unknown counts as no.
    @ObservationIgnored var glassesHold = false
    /// The wearer has chosen Follow in the glasses. With one monitor that means what it says: it moves with the head, until recentred.
    @ObservationIgnored var followsHead = false
    /// How large the glasses show the picture, in percent of the view, as they say themselves. At once, since they resize it in plain sight.
    @ObservationIgnored var screenSize = 100 { didSet { if screenSize != oldValue { applyOptics() } } }
    @ObservationIgnored var clearsWhenLookingAway = true
    /// Less work for the glasses: 60 pictures a second instead of 120, and streams at 30. `tick` carries it out.
    @ObservationIgnored var runsCool = false { didSet { if runsCool != oldValue { policy.visibleRate = runsCool ? 30 : 60; policy.forgetAll() } } }
    /// About twenty times a second while running.
    @ObservationIgnored var onTick: ((Double) -> Void)?
    @ObservationIgnored var onStopping: (() -> Void)?
    @ObservationIgnored private var rehearsed: [Int: Shape] = [:]
    @ObservationIgnored var sharp = true
    @ObservationIgnored var movesPointer = true
    @ObservationIgnored var onEnded: (() -> Void)?
    /// The main thread no longer answers. Called on another one.
    @ObservationIgnored var onStuck: @Sendable () -> Void = {}
    @ObservationIgnored private var watch: MainThreadWatch?

    /// Tests make thousands of sessions.
    static var sharedCompositor: Compositor?

    init(layout: MonitorLayout) throws {
        compositor = try Self.sharedCompositor ?? Compositor()
        scene = SceneState(layout: layout, pose: pose)
        link = GlassesLink(store: pose)
        desk = PictureDesk(compositor: compositor, scene: scene)
        showRehearsalPictures()
        refreshGlasses()
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.displaysChanged() }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.woke() }
        })
    }

    var isActive: Bool { model.isActive }
    /// Every change is carried out and every monitor has its picture.
    var isSettled: Bool { phase == .running && resizing == nil && resuming == nil && switches == 0 && scene.waiting.isEmpty && Set(monitors.ids.keys) == Set(scene.layout.placements.map(\.slot)) && arranged == resolutions && arrangedFor == scene.layout.placements && !desk.isWaiting }
    /// There is a picture in the glasses, not only a black one.
    var isShowing: Bool { isSettled && window != nil && !scene.isDark(for: .closed) }

    /// For an evaluation that waits in vain.
    var state: String {
        "\(phase), glasses \(glasses.map { "\($0.id) \($0.pixelsWide)x\($0.pixelsHigh)" } ?? "none"), window \(window.map(\.state) ?? "none"), mode \(scene.trackingMode)"
            + "\(resizing != nil ? ", resizing" : "")\(resuming != nil ? ", resuming" : "")\(switches > 0 ? ", switching" : ""), waiting \(scene.waiting.sorted()) [\(desk.waits)]"
            + ", monitors \(monitors.ids.keys.sorted()), arranged \(arranged == resolutions), motion \(pose.isReady) \(Int(min(pose.age, 99) * 1000)) ms, advice \(advice ?? "none")"
    }

    // MARK: Start and stop

    /// Nothing about the Mac changes until this is called.
    func start(layout: MonitorLayout, mode: TrackingMode) {
        guard !model.isActive else { return }
        startTimes = Timeline(at: CACurrentMediaTime())
        refreshGlasses()
        guard ScreenRecording.isAllowed else {
            needsScreenRecording = true
            Events.note("start refused", ["because": "no Screen Recording"])
            return
        }
        advice = nil
        needsScreenRecording = false
        motionAdvice = nil
        windowAdvice = nil
        lostSince = nil
        refusedMonitors = nil
        (refusedArrangements, nextArrangement, toldRefusal, hasReason) = (0, 0, nil, false)
        nextWaitingNote = nil
        strays = Strays()
        attempts = [:]
        nextAttempt = [:]
        lastPointerSlot = nil
        wantedMode = mode
        isGlassesSession = glasses != nil
        // In the glasses nothing is shown before it is real; the preview on the Mac keeps its stand-ins until then.
        if isGlassesSession { compositor.removeAllPictures() }
        scene.begin(layout, havePictures: !isGlassesSession)
        for d in [SceneState.Dark.stopping, .paused, .away, .changing] { scene.setDark(d, false, over: 0) }
        scene.setDark(.closed, isGlassesSession, over: 0)
        desk.reset()
        isPaused = false
        isAway = false
        lookAway = LookAway()
        arrangedFor = []
        arrangedPlan = nil
        glassesHold = false
        followsHead = false
        scene.trackingMode = glasses == nil ? .around : mode
        scene.canvas = nil
        pose.reset()
        placingSince = nil
        run(model.handle(.start(needsGlasses: isGlassesSession)))
    }

    /// The picture fades first, and then the Mac's displays are put back.
    func stop() {
        guard model.isActive, model.phase != .stopping else { return }
        onStopping?()
        run(model.handle(.stop))
    }

    /// Whatever the reason for ending is: monitors to black, then black to the desktop.
    private func fadeAway() async {
        guard let w = window, w.alphaValue > 0 else { return }
        if !scene.isBlack {
            scene.setDark(.stopping, true, over: 0.25)
            try? await Task.sleep(for: .milliseconds(270))
        }
        w.fade(to: 0, over: 0.2)
        try? await Task.sleep(for: .milliseconds(220))
    }

    /// For quitting: returns when everything has been put back.
    func stopAndWait() async {
        stop()
        while model.isActive { try? await Task.sleep(for: .milliseconds(20)) }
    }

    /// Something that ended an earlier session, for the user to read.
    func say(_ text: String) { advice = text }

    private func run(_ actions: [SessionModel.Action]) {
        if model.phase == .running, case .starting = phase { startTimes.mark("running", at: CACurrentMediaTime()) }
        // Setting it redraws the interface, and `tick` comes here twenty times a second.
        if phase != model.phase { phase = model.phase }
        for action in actions {
            switch action {
            case .perform(let step):
                work = Task { [weak self] in
                    guard let self else { return }
                    do {
                        try await self.perform(step)
                        guard !Task.isCancelled else { return }
                        self.run(self.model.handle(.finished(step)))
                    } catch {
                        guard !Task.isCancelled else { return }
                        Events.failed("start", error)
                        self.run(self.model.handle(.failed(step, error.localizedDescription)))
                    }
                }
            case .undo(let steps):
                // Let the running step reach a stopping point first, so nothing appears after it was undone.
                let running = work
                running?.cancel()
                keeping?.cancel()
                stopTimes = Timeline(at: CACurrentMediaTime())
                work = Task { [weak self] in
                    await running?.value
                    await self?.fadeAway()
                    for step in steps { await self?.undo(step) }
                    guard let self else { return }
                    self.watch?.stop()
                    self.watch = nil
                    self.run(self.model.handle(.stopped))
                    self.onEnded?()
                }
            case .suspendOutput: closeWindow()
            case .resumeOutput: resume()
            }
        }
    }

    private func perform(_ step: SessionStep) async throws {
        switch step {
        case .virtualDisplays:
            guard VirtualMonitors.isSupported else { throw SystemError("This version of macOS does not offer virtual displays.") }
            keepAwake(!isPaused)
            let watch = MainThreadWatch(end: onStuck)
            self.watch = watch
            watch.start()
            monitors.onLost = { [weak self] slot in self?.monitorLost(slot) }
            monitors.onWaiting = { [weak self] in self?.tellWaiting(at: CACurrentMediaTime()) }
            keeper = ArrangementKeeper(tuning)
            // Only listens. Early, because the first readings take a moment; `tracking` waits for them.
            if isGlassesSession {
                link.start()
            }
            // The first question starts macOS's recording service, which can happen meanwhile.
            Task { _ = try? await SCShareable.content() }
            // macOS makes them one after another, a quarter second each. So the one the wearer sees first comes first, and
            // the others fade in when they are ready: `matchMonitors` sees that they are missing.
            for p in scene.layout.placements { desk.hold(p.slot, isNew: true) }
            // Black from the first moment: the desktop there would only be seen being moved about.
            if isGlassesSession {
                try? openWindow()
                await window?.appear(over: tuning.fade / 1000)
                startTimes.mark("black", at: CACurrentMediaTime())
            }
            try await monitors.create(byNearness.prefix(Int(tuning.first)).map { .init($0, sharp: sharp) }, tuning: tuning, limit: 60)
            stopTellingWaiting()
            try Task.checkCancellation()
            startTimes.mark("created", at: CACurrentMediaTime())
            monitorIDs = monitors.ids
            self.watch?.monitors = Set(monitors.ids.values)
            earlyContent = tuning.earlyContent > 0 ? Task { try await SCShareable.content() } : nil
            // Arranged too early, macOS has not placed them yet and does it over (found by Pocket XR).
            // This catches most of that; `keeper` puts the rest right.
            try await Displays.waitUntilQuiet(tuning.listedQuiet, limit: 1000, poll: tuning.poll)
        case .arrangement:
            try await arrange()
            startTimes.mark("arranged", at: CACurrentMediaTime())
        case .capture:
            // Side by side: a stream follows its monitor when that is moved.
            async let settled: Void = settle()
            try await startCaptures()
            startTimes.mark("streams started", at: CACurrentMediaTime())
            try await settled
            matchPixels()
            putWindowsBack()
            try await waitForPictures()
        case .tracking:
            guard isGlassesSession else { break }
            let end = CACurrentMediaTime() + 6
            while !pose.isReady, CACurrentMediaTime() < end { try await Task.sleep(for: .milliseconds(20)) }
            // Start was just pressed on the Mac, so that is mostly where the head points.
            if pose.isReady, pose.speed < 20 { lookAway.sawMac(pitch: Angles.yawPitch(of: pose.orientation(at: CACurrentMediaTime())).pitch) }
            followMotion()
        case .presentation:
            if isGlassesSession {
                // AppKit hears of a changed display later than everyone else.
                let end = CACurrentMediaTime() + 2
                while let g = glasses, Displays.screen(for: g.id) == nil, CACurrentMediaTime() < end { try await Task.sleep(for: .milliseconds(20)) }
                try openWindow()
                await window?.appear(over: tuning.fade / 1000)
                await waitUntilShown()
                scene.setDark(.closed, false, over: 0.3)
            }
            startTimer()
            keepArranged()
        }
    }

    private func undo(_ step: SessionStep) async {
        switch step {
        case .presentation:
            timer?.invalidate()
            timer = nil
            for t in [resuming, resizing, switching] { t?.cancel(); await t?.value }
            resuming = nil
            resizing = nil
            closeWindow()
        case .tracking:
            link.stop()
            pose.saveRecording()
            scene.usesGlassesMotion = false
            motionAdvice = nil
        case .capture:
            for t in revivals.values { t.cancel() }
            for t in revivals.values { await t.value }
            revivals = [:]
            await withTaskGroup(of: Void.self) { g in for c in captures.values { g.addTask { await c.stop() } } }
            captures = [:]
            policy = CapturePolicy()
            policy.visibleRate = runsCool ? 30 : 60
            stopTimes.mark("streams stopped", at: CACurrentMediaTime())
        case .arrangement:
            await keeping?.value
            keeping = nil
            if remembered.isEmpty { remembered = await Windows.remember(on: monitors.ids) }
        case .virtualDisplays:
            // Open from the first step on, so also when starting ended early.
            closeWindow()
            monitors.onLost = nil
            monitors.onWaiting = nil
            stopTellingWaiting()
            earlyContent = nil
            link.stop()
            watch?.monitors = []
            await monitors.removeAll(tuning: tuning)
            stopTimes.mark("monitors removed", at: CACurrentMediaTime())
            monitorIDs = [:]
            if changedDisplays {
                Displays.restoreSaved()
                changedDisplays = false
            }
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            activity = nil
            isPaused = false
            isAway = false
            isHeld = false
            stopTimes.mark("displays restored", at: CACurrentMediaTime())
            showRehearsalPictures()
            refreshGlasses()
        }
    }

    // MARK: Pieces

    /// Of the monitors that are there.
    private var resolutions: [Int: Resolution] { Dictionary(uniqueKeysWithValues: scene.layout.placements.filter { monitors.ids[$0.slot] != nil }.map { ($0.slot, $0.resolution) }) }

    /// The monitor to show first is the one the glasses hold, or the one ahead.
    private var byNearness: [Placement] {
        let all = scene.layout.placements
        func turn(_ p: Placement) -> Double { wantedMode == .steady && p.slot == scene.currentSteadySlot ? -1 : hypot(p.yaw, p.pitch) }
        return all.sorted { turn($0) < turn($1) }
    }

    private func putWindowsBack() {
        Windows.putBack(remembered, on: monitors.ids)
        remembered.removeAll { monitors.ids[$0.slot] != nil }
    }

    private var ownDisplays: Set<CGDirectDisplayID> { Set(Displays.online()).subtracting(monitors.everyID).subtracting(glasses.map { [$0.id] } ?? []) }

    /// The displays the monitors go around, and where they go.
    private func planArrangement() -> (real: [CGDirectDisplayID], anchor: CGDirectDisplayID?, shift: CGPoint, plan: Arrangement.Plan) {
        let ours = monitors.everyID
        let real = Displays.online().filter { !ours.contains($0) && $0 != glasses?.id && CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
        // The Mac's own screen is the anchor whatever macOS currently calls the main display. There is none with the lid
        // closed: then a monitor becomes the main display.
        let anchor = real.first(where: { CGDisplayIsBuiltin($0) != 0 }) ?? real.first
        let shift = Arrangement.shift(anchor: anchor.map { CGDisplayBounds($0) }, main: CGMainDisplayID(), glassesAndMonitors: ours.union(glasses.map { [$0.id] } ?? []))
        func bounds(_ id: CGDirectDisplayID) -> CGRect { CGDisplayBounds(id).offsetBy(dx: -shift.x, dy: -shift.y) }
        let plan = Arrangement.plan(placements: scene.layout.placements.filter { monitors.ids[$0.slot] != nil }, main: anchor.map(bounds),
                                    others: real.filter { $0 != anchor }.map(bounds), glasses: glasses.map { _ in CGSize(width: 1920, height: 1200) })
        return (real, anchor, shift, plan)
    }

    /// macOS overrides an arrangement up to seconds later, so each new one is watched.
    private func keepArranged() {
        keeping?.cancel()
        keeping = Task { [weak self] in
            guard let keeper = self?.keeper else { return }
            try? await keeper.watch(while: {
                switch self?.phase {
                case .starting, .running: true
                default: false
                }
            }, isBusy: { self.map { $0.resuming != nil || $0.resizing != nil || $0.nextArrangement > CACurrentMediaTime() } ?? false }, again: { await self?.arrangeAgain() })
        }
    }

    private func arrange(isNew: Bool = true) async throws {
        let placements = scene.layout.placements.filter { monitors.ids[$0.slot] != nil }
        let ours = monitors.everyID
        // Whichever of the two mirrors the other. Apart first, because until then both report the same place. A monitor mirrors
        // when that was the answer to macOS's question about it.
        let apartFrom = ours.union(glasses.map { [$0.id] } ?? [])
        let mirrors = Displays.online().filter { let other = CGDisplayMirrorsDisplay($0); return other != 0 && (apartFrom.contains($0) || apartFrom.contains(other)) }
        if !mirrors.isEmpty {
            var apart = Displays.Change()
            apart.unmirror = mirrors
            changedDisplays = true
            try Displays.apply(apart)
            // A real display may need a while to find its signal; `keeper` puts right what comes later.
            try await Displays.waitUntilQuiet(tuning.apartQuiet, limit: tuning.apartLimit, poll: tuning.poll) {
                let there = Set(Displays.online())
                return mirrors.allSatisfy { there.contains($0) && CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
            }
        }
        let (real, anchor, shift, plan) = planArrangement()
        if anchor == nil, glasses == nil { throw SystemError("This Mac has no screen on.") }
        var change = Displays.Change(), modes: [CGDirectDisplayID: Displays.Target] = [:]
        func bounds(_ id: CGDirectDisplayID) -> CGRect { CGDisplayBounds(id).offsetBy(dx: -shift.x, dy: -shift.y) }
        if shift != .zero { for d in real { change.origins[d] = bounds(d).origin } }
        for p in placements {
            guard let id = monitors.ids[p.slot] else { continue }
            change.origins[id] = plan.origins[p.slot]
            if let mode = monitors.modeChange(p, sharp: sharp) {
                modes[id] = mode
                // Its last picture stays until there is one of the new size. A new monitor has none yet, and waits anyway.
                if !scene.waiting.contains(p.slot) { desk.hold(p.slot) }
            }
        }
        // What was asked about them before is then no longer true.
        if !modes.isEmpty { earlyContent = nil }
        if let g = glasses?.id {
            change.origins[g] = plan.glasses
            if let mode = Displays.glassesMode(g, calm: runsCool) { modes[g] = mode }
        }
        change.modes = modes
        // What it should look like then. The Mac's own displays are to stay where they are.
        var expected = Displays.places(Set(monitors.ids.values).union(real).union(glasses.map { [$0.id] } ?? []))
        for id in expected.keys {
            if let mode = modes[id]?.offer { expected[id] = DisplayPlace(bounds: CGRect(x: 0, y: 0, width: mode.width, height: mode.height), pixelsWide: mode.pixelWidth) }
            expected[id]!.bounds.origin = change.origins[id] ?? bounds(id).origin
        }
        changedDisplays = true
        arranged = resolutions
        arrangedAround = ownDisplays
        arrangedBeside = Set(Displays.online()).subtracting(ours)
        arrangedFor = placements
        arrangedPlan = plan
        arrangedCool = runsCool
        startTimes.mark("listed", at: CACurrentMediaTime())
        try Displays.apply(change)
        // At once, not when AppKit hears of it, or the desktop shows beside it meanwhile.
        if let w = window, let g = glasses?.id, w.displayID == g { w.cover(CGDisplayBounds(g)) }
        startTimes.mark("asked for the arrangement", at: CACurrentMediaTime())
        keeper.arranged(expected, isNew: isNew)
        if isNew, phase == .running { keepArranged() }
    }

    /// Until the arrangement holds, for a limited time. One that macOS insists on is accepted.
    private func settle() async throws {
        let held = try await keeper.settle { await arrangeAgain() }
        startTimes.mark(held ? "arrangement holds" : "ARRANGEMENT NOT AS PLANNED", at: CACurrentMediaTime())
    }

    private func arrangeAgain() async {
        // Those arrange by themselves.
        guard resuming == nil, resizing == nil || changesMonitors else { return }
        startTimes.mark("macOS overrode it, arranging again", at: CACurrentMediaTime())
        Events.note("arranging again")
        do { try await arrange(isNew: false) } catch { if phase == .running, !(error is CancellationError) { askAgain() } }
        matchPixels()
    }

    /// Starts every stream that is missing. While displays are still changing macOS may refuse one, so it is tried again.
    private func startCaptures() async throws {
        let giveUp = CACurrentMediaTime() + 2
        while true {
            do {
                let early = try? await earlyContent?.value
                earlyContent = nil
                let known = early?.displays ?? []
                let content = if let early, known.isSuperset(of: monitors.ids.values) { early } else { try await SCShareable.content() }
                try Task.checkCancellation()
                let missing = monitors.ids.filter { captures[$0.key]?.hasEnded ?? true }
                if tuning.streams == .parallel {
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        for (slot, id) in missing { group.addTask { try await self.startCapture(slot, id, content) } }
                        try await group.waitForAll()
                    }
                } else { for (slot, id) in missing { try await startCapture(slot, id, content) } }
                try await replaceMistaken()
                return try Task.checkCancellation()
            } catch {
                guard !Task.isCancelled, CACurrentMediaTime() < giveUp else { throw error }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    /// Until every monitor has sent a picture. One that sends none for long must not keep the others from being used.
    private func waitForPictures() async throws {
        let end = CACurrentMediaTime() + tuning.pictureLimit / 1000
        while let slot = monitors.ids.keys.first(where: { (captures[$0]?.statistics.frames ?? 0) == 0 }) {
            guard CACurrentMediaTime() < end else {
                startTimes.mark("NO PICTURE FROM MONITOR \(slot + 1)", at: CACurrentMediaTime())
                Events.note("no picture", ["monitor": .init(slot + 1)])
                return
            }
            if captures.values.contains(where: \.hasEnded) { try await startCaptures() }
            try await Task.sleep(for: .milliseconds(5))
        }
        startTimes.mark("every first picture", at: CACurrentMediaTime())
    }

    private func startCapture(_ slot: Int, _ id: CGDirectDisplayID, _ content: Recordable) async throws {
        guard let pixels = monitors.pixels(slot: slot) else { throw SystemError("Monitor \(slot + 1) has no size.") }
        let desk = desk
        desk.expect(slot, pixels)
        let c = MonitorCapture(slot: slot, pixels: pixels, onFrame: { slot, picture, _ in desk.received(slot, picture) })
        try await c.start(displayID: id, content: content)
        captures[slot] = c
        policy.forget(slot)
        mistaken.remove(slot)
        if !(await shows(slot, id, c, pixels)), captures[slot] === c { mistaken.insert(slot) }
    }

    /// Whether the stream shows its own monitor, see `Marker`. Yes also when that cannot be told.
    private func shows(_ slot: Int, _ id: CGDirectDisplayID, _ c: MonitorCapture, _ pixels: (Int, Int)) async -> Bool {
        let marker = Marker(on: id)
        desk.ask(slot, for: marker.colours, pixels)
        defer { marker.close(); desk.stopAsking(slot) }
        let end = CACurrentMediaTime() + 2
        var first: Double?
        while !desk.answer(slot).seen {
            let now = CACurrentMediaTime()
            if first == nil, c.statistics.frames > 0 { first = now }
            if let first, now - first > 0.6 { return false }
            guard now < end, !Task.isCancelled, !c.hasEnded else { return true }
            marker.follow()
            try? await Task.sleep(for: .milliseconds(5))
        }
        marker.close()
        let gone = CACurrentMediaTime() + 0.5
        while !desk.answer(slot).clean, CACurrentMediaTime() < gone, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
        return true
    }

    /// Another monitor in place of each whose stream shows a wrong one. It gets a later place in macOS's list, because the wrong one
    /// stays until the new one is seen to be right.
    private func replaceMistaken() async throws {
        // One that came late in place of another has made that one superfluous.
        guard !mistaken.isEmpty else { return await monitors.removeRetired(tuning: tuning) }
        for slot in mistaken.sorted() {
            guard let p = scene.layout.placements.first(where: { $0.slot == slot }), let old = monitors.ids[slot] else { mistaken.remove(slot); continue }
            startTimes.mark("macOS recorded another monitor for \(slot + 1)", at: CACurrentMediaTime())
            Events.note("wrong picture recorded", ["monitor": .init(slot + 1)])
            remembered += await Windows.remember(on: [slot: old])
            for _ in 0..<3 where mistaken.contains(slot) {
                if let c = captures.removeValue(forKey: slot) { await c.stop() }
                try await monitors.replace(.init(p, sharp: sharp), tuning: tuning, limit: 20)
                guard let id = monitors.ids[slot] else { break }
                try await startCapture(slot, id, SCShareable.content())
            }
            if mistaken.remove(slot) != nil { advice = "macOS shows the picture of another monitor for monitor \(slot + 1). Unplug the glasses and start again." }
        }
        await monitors.removeRetired(tuning: tuning)
        monitorIDs = monitors.ids
        watch?.monitors = Set(monitors.ids.values)
        try await arrange()
        matchPixels()
        putWindowsBack()
        startTimes.mark("right ones instead", at: CACurrentMediaTime())
    }
    /// Slots whose stream was seen to show something else.
    private var mistaken: Set<Int> = []

    /// The monitors' real sizes, after macOS changed them.
    private func matchPixels() { for (slot, c) in captures { if let p = monitors.pixels(slot: slot) { c.setPixels(p); desk.expect(slot, p) } } }

    private func monitorLost(_ slot: Int) {
        monitorIDs = monitors.ids
        watch?.monitors = Set(monitors.ids.values)
        // Several may go at once: the first one ends the session.
        switch phase {
        case .starting, .running, .waitingForGlasses: stop()
        default: return
        }
        advice = "macOS removed monitor \(slot + 1), so Horizon stopped. Your windows are back on this Mac."
    }

    /// Black until `.closed` is taken from the scene. In place of the one before, if there is one, so that the desktop never shows.
    private func openWindow() throws {
        // Their mode may just have been changed.
        let had = glasses
        refreshGlasses()
        if glasses == nil { glasses = had }
        guard let g = glasses, let screen = Displays.screen(for: g.id) else { throw SystemError("The glasses' display is not ready.") }
        // One that shows its pictures and still fits is kept. Making another takes a tenth of a second, and its first pictures get lost.
        if let w = window, windowSignal == Signal(g), hasShown.isSet { return w.cover(CGDisplayBounds(g.id)) }
        scene.canvas = GlassesMatcher.signal(of: g) == .ultrawide ? .canvas(wide: g.pixelsWide, high: g.pixelsHigh) : nil
        let scene = scene
        let pose = pose, shown = Flag()
        hasShown = shown
        // To compare: HORIZON_OUTPUT=queued is the oldest way, =direct the one before, which tears.
        let way: SurfaceView.Way = switch ProcessInfo.processInfo.environment["HORIZON_OUTPUT"] { case "queued": .queued; case "direct": .direct; default: .placed }
        let w: PictureWindow
        clearGlasses(g.id, screen)
        if let make = StandInWindow.make { w = make(g.id, { scene.frame(at: $0) }, { _ in shown.set() }) } else {
            let surface = SurfaceView(compositor: compositor, maximumRate: Float(max(60, screen.maximumFramesPerSecond)), to: screen, way,
                                      onShown: { head, time in
                                          shown.set()
                                          if scene.drawsWithHead { pose.drew(head, shown: time) }
                                      }) { scene.frame(at: $0) }
            surface.fixedDrawableSize = scene.canvas.map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) } ?? CGSize(width: 1920, height: 1200)
            w = GlassesWindow(screen: screen, displayID: g.id, surface: surface)
        }
        let old = window
        // Over the desktop it comes slowly, see `appear`; in place of another at once.
        if old == nil { w.alphaValue = 0 }
        w.bringUp()
        window = w
        windowSignal = Signal(g)
        old?.takeDown()
        note(for: g)
    }

    /// A window's first pictures get lost, and a fade that began with them would seem to start in its middle.
    private func waitUntilShown() async {
        let end = CACurrentMediaTime() + 0.6
        while window != nil, !hasShown.isSet, !Task.isCancelled, CACurrentMediaTime() < end { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// Horizon's picture covers the glasses' whole display, so no window may be left under it.
    private func clearGlasses(_ id: CGDirectDisplayID, _ screen: NSScreen) {
        guard let mac = macScreen(besides: screen) else { return }
        for w in isStandIn ? [] : NSApp.windows where w.isVisible && w.level == .normal && w.screen == screen {
            let room = mac.visibleFrame, size = CGSize(width: min(w.frame.width, 1040, room.width), height: min(w.frame.height, 720, room.height))
            w.setFrame(NSRect(x: room.midX - size.width / 2, y: room.midY - size.height / 2, width: size.width, height: size.height), display: true)
        }
        let macID = Self.id(of: mac)
        if Windows.isAllowed { Windows.moveAll(from: id, to: macID) } else {
            let apps = Windows.apps(on: id)
            if !apps.isEmpty { windowAdvice = "\(apps.joined(separator: ", ")) has a window behind the picture in the glasses. Stop, drag it onto the Mac, and start again." }
        }
    }

    private func macScreen(besides screen: NSScreen) -> NSScreen? {
        Displays.screens.first(where: { s in Displays.facts().contains { $0.isBuiltIn && Displays.screen(for: $0.id) == s } }) ?? Displays.screens.first(where: { $0 != screen })
    }
    private static func id(of s: NSScreen) -> CGDirectDisplayID { (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID() }

    /// Mission Control shows the glasses' own display too and lets apps be thrown onto it, where nobody can see or reach them.
    private func watchForStrays(at now: CFTimeInterval) {
        guard now >= nextStrays, resizing == nil, resuming == nil, let w = window else { return }
        nextStrays = now + 2
        let id = w.displayID
        Task {
            let apps = await Windows.appsInBackground(on: id)
            guard phase == .running, window?.displayID == id else { return }
            if apps.count != strayCount { strayCount = apps.count; Events.note("apps behind the picture", ["how many": .init(apps.count)]) }
            switch strays.look(apps, canMove: Windows.isAllowed, isDragging: Displays.isButtonDown) {
            case nil: break
            case .bringBack: if let screen = Displays.screen(for: id), let mac = macScreen(besides: screen) { Windows.moveAll(from: id, to: Self.id(of: mac)) }
            case .clear: windowAdvice = nil
            case .tell(let names):
                windowAdvice = "\(names.joined(separator: ", ")) is behind the picture in the glasses, where nobody can see it. Stop Horizon to get it back.\(Windows.isAllowed ? "" : " With Accessibility allowed Horizon does it by itself.")"
                compositor.setNote(NoteCard.make(title: "\(names[0]) went behind the picture", detail: "Stop Horizon to get it back.", isUrgent: false))
                scene.showNote(for: 5)
            }
        }
    }

    /// Black everywhere looks like a failure, so say where the monitors are.
    /// Start is pressed on the Mac, usually looking down at it. So the monitors first stay in front of the head, and
    /// hang where it comes to rest.
    private func chooseThePlace(at now: CFTimeInterval) {
        guard window != nil, scene.usesGlassesMotion, scene.trackingMode == .around else { return }
        // Nobody can choose a place while there is nothing to see.
        if isPaused {
            // Chosen anew afterwards, unless it already was.
            if scene.isPlacing { placingSince = nil }
            return
        }
        guard let since = placingSince else {
            placingSince = now
            restingSince = nil
            scene.isPlacing = true
            compositor.setNote(NoteCard.make(title: "Look where you want your monitors", detail: "Hold still for a moment. ⌃⌥R brings them here again, ⌃⌥Escape ends.", isUrgent: false))
            scene.showNote(for: 4)
            return
        }
        guard scene.isPlacing else { return }
        if pose.speed > 6 { restingSince = nil } else if restingSince == nil { restingSince = now }
        if now - since > 2.5, let r = restingSince, now - r > 0.5 { scene.place() } else if now - since > 8 { scene.place() }
    }

    private func pointTheWay(at now: CFTimeInterval) {
        guard isGlassesSession, window != nil, scene.trackingMode == .around, scene.usesGlassesMotion, !scene.isPlacing, !isAway, !isPaused else { return }
        guard let way = scene.wayToNearest(at: now) else { lostSince = nil; return }
        let since = lostSince ?? now
        if lostSince == nil { lostSince = now }
        // Once each time, and not for a glance down at the keyboard.
        guard since > 0, now - since > 2 else { return }
        lostSince = -1
        compositor.setNote(NoteCard.make(title: "Look \(way)", detail: "Your monitors are there. ⌃⌥R brings them to where you look.", isUrgent: false))
        scene.showNote(for: 4)
    }

    private func note(for g: DisplayFacts) {
        switch GlassesMatcher.signal(of: g) {
        case .native1610, .ultrawide: break
        case .other(let size): advice = "The glasses are running at \(size) instead of 1920 × 1200, so the picture is slightly soft."
        }
    }

    private func closeWindow() {
        if isGlassesSession { scene.setDark(.closed, true, over: 0) }
        window?.takeDown()
        window = nil
    }

    /// Tried again every few seconds by `tick` for as long as the glasses are there without a picture. They may come back in
    /// another mode, and find their signal again more than once, so nothing is shown before all of that is over.
    private var isMissingGlasses: Bool { phase != .running || glasses == nil }

    private var isMirrored: Bool {
        guard let g = glasses?.id else { return false }
        return CGDisplayMirrorsDisplay(g) != kCGNullDirectDisplay || Displays.online().contains { CGDisplayMirrorsDisplay($0) == g }
    }

    private func resume() {
        guard resuming == nil else { return }
        resuming = Task {
            defer { resuming = nil; nextResume = CACurrentMediaTime() + 1 }
            do {
                let end = CACurrentMediaTime() + 2
                while !isMissingGlasses, Displays.screen(for: glasses!.id) == nil, !isMirrored, CACurrentMediaTime() < end { try await Task.sleep(for: .milliseconds(20)) }
                guard !isMissingGlasses else { return }
                // Black over the desktop macOS shows there. If they came back mirrored there is no screen for a window until `arrange` has parted them.
                try? openWindow()
                await window?.appear(over: 0.15)
                try await arrange()
                try await Displays.waitUntilQuiet(500, limit: 3000, poll: 20)
                // macOS puts the monitors back to their first size when the glasses go, and may do it again as they return.
                for _ in 0..<2 where scene.layout.placements.contains(where: { monitors.modeChange($0, sharp: sharp) != nil }) && !isMissingGlasses {
                    try await arrange()
                    try await Displays.waitUntilQuiet(300, limit: 2000, poll: 20)
                }
                // AppKit hears of it last.
                let listed = CACurrentMediaTime() + 2
                while !isMissingGlasses, Displays.screen(for: glasses!.id) == nil, CACurrentMediaTime() < listed { try await Task.sleep(for: .milliseconds(20)) }
                // When stopping, the window is fading out and closed after that.
                guard !isMissingGlasses else { return }
                matchPixels()
                advice = nil
                // What macOS would not make before is asked for once more, or nobody would be told of it any longer.
                refusedMonitors = nil
                try openWindow()
                await window?.appear(over: 0.15)
                // Without motion everything would be shown in the wrong way for a moment.
                let ready = CACurrentMediaTime() + 4
                while !pose.isReady || pose.age > 0.3, CACurrentMediaTime() < ready { try await Task.sleep(for: .milliseconds(20)) }
                followMotion()
                await switching?.value
                await waitUntilShown()
                scene.setDark(.closed, false, over: 0.3)
            } catch is CancellationError {} catch {
                guard phase == .running else { return }
                closeWindow()
                Events.failed("resume", error)
                advice = "The glasses came back but cannot be used yet. \(error.localizedDescription)"
            }
        }
    }

    /// Does something that cannot be shown calmly, such as a different way of drawing, while the glasses are black.
    private func veiled(_ act: @escaping @MainActor () async -> Void) {
        let before = switching
        switches += 1
        switching = Task {
            await before?.value
            if window != nil, !scene.isBlack {
                scene.setDark(.changing, true, over: 0.2)
                try? await Task.sleep(for: .milliseconds(230))
            }
            if !Task.isCancelled { await act() }
            await waitUntilShown()
            switches -= 1
            scene.setDark(.changing, false, over: 0.3)
        }
    }

    /// Adds and removes monitors while everything else goes on. Every picture stops for a moment while macOS does it, so not in
    /// the middle of a movement.
    private func matchMonitors(at now: CFTimeInterval) {
        guard resizing == nil, resuming == nil, !monitors.isBusy, !scene.isAnimating else { return }
        let wanted = Dictionary(uniqueKeysWithValues: scene.layout.placements.map { ($0.slot, $0.shape) }), there = monitors.shapes
        let step = MonitorStep.next(wanted: wanted, made: there, listed: Set(monitors.ids.keys), online: monitors.arrived, refused: refusedMonitors)
        var old: Set<Int> = []
        switch step {
        case .none:
            desk.forget(except: Set(wanted.keys))
            return stopTellingWaiting()
        case .wait: return tellWaiting(at: now)
        case .adopt: break
        case .change(let remove): old = remove
        }
        resizing = Task {
            changesMonitors = true
            defer { changesMonitors = false; resizing = nil; monitorIDs = monitors.ids; watch?.monitors = Set(monitors.ids.values) }
            do {
                let reshaped = old.intersection(wanted.keys)
                for slot in old {
                    // The scene fades the last picture out, or keeps it until the monitor is back in its new shape.
                    if reshaped.contains(slot) { desk.hold(slot) } else { desk.forget(slot) }
                    if let c = captures.removeValue(forKey: slot) { await c.stop() }
                    if !reshaped.contains(slot) { scene.forgetPicture(of: slot) }
                }
                if !reshaped.isEmpty { remembered += await Windows.remember(on: monitors.ids.filter { reshaped.contains($0.key) }) }
                // Their windows go to the other displays by themselves: macOS sees to that.
                if !old.isEmpty { await monitors.remove(old, tuning: tuning) }
                for slot in wanted.keys where there[slot] == nil { desk.hold(slot, isNew: true) }
                startTimes.mark("making others", at: CACurrentMediaTime())
                // Not waited for longer: `tick` sees when a late one arrives, and meanwhile the others and the glasses are arranged.
                if step == .adopt { Events.note("a late monitor is there", ["how many": .init(monitors.arrived.count)]); monitors.adopt() } else { try await monitors.create(wantedRequests(wanted), tuning: tuning, limit: 1.5) }
                startTimes.mark("made", at: CACurrentMediaTime())
                try await Displays.waitUntilQuiet(tuning.listedQuiet, limit: 1000, poll: tuning.poll)
                earlyContent = nil
                try await arrange()
                // Side by side, as at the start.
                async let settled: Void = settle()
                try await startCaptures()
                startTimes.mark("their streams", at: CACurrentMediaTime())
                try await settled
                matchPixels()
                putWindowsBack()
                refusedMonitors = nil
                startTimes.mark("\(monitors.ids.count) monitors", at: CACurrentMediaTime())
            } catch is CancellationError {} catch is VirtualMonitors.NotListed {
                startTimes.mark("macOS keeps one off", at: CACurrentMediaTime())
                // One made anew beside it is another display to macOS, though the layout may be the same: `matchArrangement` places it.
                arranged = [:]
            } catch {
                // The monitors are as wanted, only not where: `matchArrangement` tries that again.
                if phase == .running, !Task.isCancelled, monitors.shapes == wanted { return askAgain() }
                // Not again and again: the screens would blink each time.
                refusedMonitors = wanted
                Events.failed("change monitors", error)
                if phase == .running { advice = "The monitors could not be changed. \(error.localizedDescription) Stop and start to try again." }
            }
        }
    }

    private func wantedRequests(_ wanted: [Int: Shape]) -> [VirtualMonitors.Request] {
        scene.layout.placements.filter { wanted[$0.slot] == $0.shape }.map { .init($0, sharp: sharp) }
    }

    /// On 29 December macOS asked on the Mac's screen, for nine seconds, whether to mirror or extend, and the wearer saw only black.
    private func tellWaiting(at now: CFTimeInterval) {
        guard now >= nextWaitingNote ?? 0 else { return }
        if nextWaitingNote == nil { Events.note("macOS keeps a monitor off", ["how many": .init(monitors.keptOff.count)]) }
        nextWaitingNote = now + 12
        advice = Self.waitingAdvice
        compositor.setNote(NoteCard.make(title: "Look at your Mac's screen", detail: "macOS asks about the new monitor: choose to extend. Or choose another layout.", isUrgent: true))
        scene.showNote(for: 8)
    }
    private func stopTellingWaiting() {
        guard nextWaitingNote != nil else { return }
        nextWaitingNote = nil
        if advice == Self.waitingAdvice { advice = nil }
        scene.hideNote()
    }
    private static let waitingAdvice = "macOS keeps a new monitor off until you answer its question on the Mac's screen: choose to extend the display. Or choose another layout."

    /// A monitor that was taken away and wanted again before that was carried out: a new stream brings a first picture.
    private func wakeWaiting() {
        guard resizing == nil, resuming == nil else { return }
        for slot in scene.waiting where revivals[slot] == nil && desk.isLive(slot) {
            guard let c = captures.removeValue(forKey: slot) else { continue }
            desk.hold(slot, isNew: true)
            revivals[slot] = Task { await c.stop(); revivals[slot] = nil }
        }
    }

    /// Puts right a resolution chosen while the session could not act on it, and the way the pointer goes between monitors that
    /// changed places: once they hang where they are to stay, because every picture stops for a moment.
    private func matchArrangement(at now: CFTimeInterval) {
        let wanted = resolutions, there = scene.layout.placements.filter { monitors.ids[$0.slot] != nil }
        guard resizing == nil, resuming == nil, switches == 0, !scene.isAnimating, now >= nextArrangement else { return }
        if wanted == arranged {
            guard there != arrangedFor, !waitsToArrange(), now - lastDrag > 0.5, !Displays.isButtonDown else { return }
            guard planArrangement().plan != arrangedPlan else { arrangedFor = there; return }
        }
        arranged = wanted
        arrangedFor = there
        // The pointer may be on a monitor that is put elsewhere, for instance after its height was changed there.
        let slot = slotUnderPointer(), before = slot.flatMap { monitors.ids[$0] }.map { CGDisplayBounds($0) }, pointer = Displays.pointer
        resizing = Task {
            defer { resizing = nil }
            do {
                try await arrange()
                try await Displays.waitUntilQuiet(100, limit: 1000, poll: tuning.poll)
                matchPixels()
                if let slot, let before, let id = monitors.ids[slot], let p = pointer, Displays.pointer == p {
                    let b = CGDisplayBounds(id)
                    if b.size == before.size, b.origin != before.origin {
                        CGWarpMouseCursorPosition(CGPoint(x: p.x + b.minX - before.minX, y: p.y + b.minY - before.minY))
                        CGAssociateMouseAndMouseCursorPosition(1)
                    }
                }
                refusedArrangements = 0
                if let told = toldRefusal, advice == told { advice = nil }
            } catch is CancellationError {} catch {
                Events.failed("arrange", error)
                refusedArrangements += 1
                // For good after a few times, or the screens might blink for ever.
                if refusedArrangements > 3 { refusedArrangements = 0; toldRefusal = error.localizedDescription; advice = toldRefusal } else { askAgain() }
            }
        }
    }

    /// macOS refuses while something else is changing displays, so what it refused is asked for once more a little later.
    private func askAgain() {
        arranged = [:]
        nextArrangement = CACurrentMediaTime() + 0.5 * pow(2, Double(refusedArrangements))
    }

    /// The glasses take a moment to find another refresh rate, and the window is made for one.
    private func matchRate() {
        guard isGlassesSession, window != nil, switches == 0, resizing == nil, resuming == nil, arrangedCool != runsCool else { return }
        arrangedCool = runsCool
        veiled { [self] in
            do {
                try await arrange()
                try await Displays.waitUntilQuiet(300, limit: 2000, poll: tuning.poll)
                // When they went away meanwhile, `resume` does the rest.
                if window != nil { try openWindow() }
            } catch is CancellationError {} catch { Events.failed("change rate", error); askAgain() }
        }
    }

    // MARK: While running

    private func startTimer(slow: Bool = false) {
        timer?.invalidate()
        isSlow = slow
        // Often, because a fast glance reaches the next monitor in 60 ms; and also while a menu is open or something is dragged.
        timer = Ticker(every: slow ? 0.1 : 1.0 / 120, tolerance: slow ? 0.05 : 0.001) { [weak self] in self?.tick() }
    }

    /// Decides by itself who draws, from the motion and from what the glasses say, so it does not matter whether either is
    /// late, stops or comes back.
    private func followMotion() {
        guard isGlassesSession, switches == 0 else { return }
        let held = glassesHold || scene.canvas != nil
        if scene.layout.placements.count > 1 { followsHead = false }
        // Four monitors nobody can look around at are useless; one steady one is not.
        let holding = Holding(motionAge: pose.isReady ? pose.age : nil, usedMotion: scene.usesGlassesMotion, chipHolds: held, wantsAround: wantedMode == .around && !followsHead)
        let has = holding.usesMotion, mode: TrackingMode = holding.isAround ? .around : .steady
        motionAdvice = has || held || wantedMode == .steady ? nil : "No motion from the glasses, so one monitor is shown at a time. " + (link.isRefused
            ? "macOS does not let Horizon reach them: turn Horizon on in System Settings, Privacy & Security, Local Network, then open Horizon again."
            : "If this stays, check that Ethernet is on in the glasses' menu.")
        guard has != scene.usesGlassesMotion || mode != scene.trackingMode else { return }
        let change = { [self] in
            scene.usesGlassesMotion = has
            scene.trackingMode = mode
            if has, mode == .around { scene.place() }
        }
        if window == nil || scene.isBlack { change() } else { veiled(change) }
    }

    private func keepAwake(_ on: Bool) {
        let old = activity
        activity = ProcessInfo.processInfo.beginActivity(options: on ? [.userInitiated, .latencyCritical, .idleSystemSleepDisabled] : .userInitiatedAllowingIdleSystemSleep, reason: "Horizon session")
        if let old { ProcessInfo.processInfo.endActivity(old) }
    }

    /// Also while starting or while the glasses are unplugged: then the picture comes when it is wanted again.
    func setPaused(_ on: Bool) {
        guard on != isPaused, !on || (model.isActive && phase != .stopping) else { return }
        isPaused = on
        window?.rests = false
        // The Mac may fall asleep by itself while nobody looks.
        if activity != nil { keepAwake(!on) }
        // `tick` slows everything down once the picture is gone.
        scene.setDark(.paused, on, over: 0.3)
        guard !on, timer != nil else { return }
        startTimer()
    }

    private func watchTheHead(at now: Double) {
        var away = false
        if isGlassesSession, clearsWhenLookingAway, window != nil, !isPaused, !scene.isPlacing, !scene.isDark(for: .closed), pose.isReady, pose.age < 0.3 {
            let look = Angles.yawPitch(of: pose.orientation(at: now))
            away = lookAway.update(yaw: look.yaw, pitch: look.pitch, pitchSpeed: pose.angularVelocity.x * 180 / .pi, monitors: scene.directions,
                                   usesMac: pointer.onMac && now - pointer.moved < 0.3, at: now)
        }
        guard away != isAway else { return }
        isAway = away
        scene.setDark(.away, away, over: 0.2)
    }

    /// macOS may leave the pointer on the glasses' own display, where Horizon's picture hides it and from whose corner it is hard to get away.
    private func freeThePointer(at now: Double) {
        guard window != nil, resizing == nil, resuming == nil, !isMirrored, let g = glasses, let p = Displays.pointer, CGDisplayBounds(g.id).contains(p), !Displays.isButtonDown else { hiddenSince = nil; return }
        let since = hiddenSince ?? now
        hiddenSince = since
        guard now - since > 0.5 else { return }
        hiddenSince = nil
        Events.note("pointer behind the picture")
        // To where the wearer looks.
        if let slot = scene.gazedSlot() ?? monitors.ids.keys.min(), monitors.ids[slot] != nil { return movePointer(to: slot) }
        let b = CGDisplayBounds(CGMainDisplayID())
        CGWarpMouseCursorPosition(CGPoint(x: b.midX, y: b.midY))
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    /// Whether the wearer is at work on one of the Mac's own screens.
    private func watchThePointer(at now: Double) {
        guard let p = Displays.pointer, p != pointer.at else { return }
        pointer = (p, now, slotUnderPointer() == nil && !(glasses.map { CGDisplayBounds($0.id).contains(p) } ?? false))
    }

    /// Starts again any picture macOS has ended, for as long as the session runs.
    private func revive(at now: CFTimeInterval) {
        // `matchMonitors` starts its own.
        guard resizing == nil else { return }
        for (slot, id) in monitors.ids where captures[slot]?.hasEnded ?? true {
            guard revivals[slot] == nil, now >= nextAttempt[slot, default: 0] else { continue }
            captures[slot] = nil
            let n = attempts[slot, default: 0] + 1
            attempts[slot] = n
            nextAttempt[slot] = now + min(5, 0.5 * Double(n))
            Events.note("picture stopped, starting it again", ["monitor": .init(slot + 1), "try": .init(n)])
            if n == 5 { advice = "macOS keeps stopping the picture of monitor \(slot + 1). Horizon keeps trying." }
            revivals[slot] = Task {
                defer { revivals[slot] = nil }
                guard let content = try? await SCShareable.content(), !Task.isCancelled else { return }
                try? await startCapture(slot, id, content)
                if mistaken.contains(slot) { try? await replaceMistaken() }
                if n >= 5, captures[slot] != nil { advice = nil }
            }
        }
    }

    private func tick() {
        let now = CACurrentMediaTime()
        desk.tick(at: now, isBusy: resizing != nil)
        watchTheHead(at: now)
        if isPaused, scene.isBlack {
            // A tenth of a second later black has reached the glasses.
            if !isSlow { startTimer(slow: true) } else if let w = window, hasShown.isSet, !w.rests { w.rests = true }
        }
        if phase == .running { for (slot, rate) in policy.update(scene.visibility(), at: now) { captures[slot]?.setRate(rate) } }
        // The rest is slower business.
        guard now >= nextChecks else { return }
        nextChecks = now + 0.05
        if case .waitingForGlasses = phase { waitForGlasses(at: now) }
        guard phase == .running else { return }
        onTick?(now)
        watchThePointer(at: now)
        freeThePointer(at: now)
        if resuming == nil { followMotion() }
        let held = scene.trackingMode == .steady
        if isHeld != held { isHeld = held }
        chooseThePlace(at: now)
        pointTheWay(at: now)
        report(at: now)
        revive(at: now)
        wakeWaiting()
        matchMonitors(at: now)
        matchArrangement(at: now)
        watchForStrays(at: now)
        matchRate()
        if isGlassesSession, glasses != nil, window == nil, now >= nextResume { resume() }
        // Only when the pointer arrives on another monitor, or it would undo the shortcuts.
        if let slot = slotUnderPointer(), slot != lastPointerSlot {
            lastPointerSlot = slot
            if scene.trackingMode == .steady, slot != scene.currentSteadySlot { scene.focus(slot) }
        }
    }

    /// For the robot.
    var keptOff: Set<CGDirectDisplayID> { monitors.keptOff }

    func slotUnderPointer() -> Int? {
        guard let p = Displays.pointer else { return nil }
        return monitors.ids.first { CGDisplayBounds($0.value).contains(p) }?.key
    }

    /// Looks for itself: macOS tells of new displays once, and AppKit may know their names only after that. On 28 December the glasses
    /// were back after three seconds and Horizon never saw them.
    private func waitForGlasses(at now: CFTimeInterval) {
        if now >= nextLook {
            nextLook = now + 0.25
            refreshGlasses()
            if glasses != nil { return run(model.handle(.glassesReturned)) }
        }
        let actions = model.handle(.tick(now))
        if !actions.isEmpty {
            onStopping?()
            advice = "The glasses did not come back, so Horizon stopped. Your windows are back on this Mac."
        }
        run(actions)
    }

    private func displaysChanged() {
        // At once: macOS may move the window onto the Mac's own screen, where it would cover everything.
        if let w = window {
            if !Displays.online().contains(w.displayID) { closeWindow() } else if let s = Displays.screen(for: w.displayID) { w.cover(s) }
        }
        // Also when it is gone again by the time of the check below: macOS may have put the monitors back to their first size.
        let others = Set(Displays.online()).subtracting(monitors.everyID)
        if others != arrangedBeside, window != nil || !isGlassesSession { hasReason = true }
        displayCheck?.cancel()
        // macOS sends several of these for one change.
        displayCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            // The lid was opened or closed, or a screen came or went: the monitors belong around what there is now.
            let own = self.ownDisplays
            if self.phase == .running, own != self.arrangedAround || self.hasReason && !self.keeper.isAsPlanned { self.arranged = [:] }
            self.hasReason = false
            let had = self.glasses
            self.refreshGlasses()
            // Still there, only without its name for a moment.
            if self.glasses == nil, let had, Displays.online().contains(had.id) { self.glasses = had }
            if had != nil, self.glasses == nil { self.run(self.model.handle(.glassesLost(at: CACurrentMediaTime()))) }
            if let g = self.glasses {
                if case .waitingForGlasses = self.phase { self.run(self.model.handle(.glassesReturned)) } else if self.phase == .running, let w = self.window {
                    if w.displayID != g.id || (GlassesMatcher.signal(of: g) == .ultrawide) != (self.scene.canvas != nil) { if self.resuming == nil { self.closeWindow(); self.resume() } }
                    if g != had { self.note(for: g) }
                }
            }
            // One of the Mac's screens has another size or place, or the glasses came to a preview: `matchArrangement` compares and plans anew.
            if self.phase == .running, self.resuming == nil, self.resizing == nil, self.window != nil || !self.isGlassesSession { self.arrangedFor = [] }
        }
    }

    private func woke() {
        guard phase == .running else { return }
        attempts = [:]
        nextAttempt = [:]
        hasReason = true
        displaysChanged()
    }

    func refreshGlasses() {
        // Real glasses that happen to be plugged in are left alone while working with simulated ones.
        let simulates = ProcessInfo.processInfo.environment["HORIZON_GLASSES"] == "simulated"
        let facts = Displays.facts().filter { !simulates || $0.name.contains("(simulated)") }
        glasses = GlassesMatcher.find(in: facts) ?? facts.first { $0.name == chosenGlasses && !$0.isBuiltIn && !$0.isHorizon }
    }
    var chosenGlasses: String?

    // MARK: Actions

    /// Moving a monitor is only a picture. `tick` notices other monitors and resolutions, which are real display changes.
    /// `live` while something is being dragged.
    func apply(layout: MonitorLayout, live: Bool = false) {
        if live { lastDrag = CACurrentMediaTime() }
        scene.show(layout, !model.isActive ? .atOnce : live ? .live : .calm, havePictures: !model.isActive)
        if !model.isActive { showRehearsalPictures(onlyNew: true) }
    }

    /// Only for the shortcut that compares the two. `followMotion` carries it out.
    func setMode(_ mode: TrackingMode) { wantedMode = mode }
    /// Horizon is to turn the picture against the head, so the glasses must not.
    var wantsToTrack: Bool { isActive && isGlassesSession && wantedMode == .around }

    func focus(_ slot: Int, toggles: Bool = false) {
        if toggles, scene.trackingMode == .around, scene.focusedSlot == slot { scene.clearFocus(); return }
        scene.focus(slot)
        if movesPointer { movePointer(to: slot) }
    }

    /// Everything measured since the last call.
    func measure() -> (frames: FrameStatistics?, place: PictureJudge.Score) {
        defer { window?.resetStatistics() }
        return (window?.statistics, pose.takeScore())
    }

    var handOver: String { window?.handOver ?? "no window" }

    /// What decides how still the monitors stand, every ten seconds, for whoever started Horizon from a terminal.
    private func report(at now: CFTimeInterval) {
        guard reports, isGlassesSession, let s = window, now >= nextReport else { return }
        defer { nextReport = now + 10; s.resetStatistics() }
        guard nextReport > 0 else { return }
        let f = s.statistics, m = link.statistics
        Events.pictures(f)
        let j = pose.takeScore()
        func ms(_ v: Double) -> String { String(format: "%.1f", v) }
        func px(_ v: Double) -> String { String(format: "%.2f", v) }
        FileHandle.standardError.write(Data("""
        picture: every \(ms(f.interval.percentile(0.5))) ms, p99 \(ms(f.interval.percentile(0.99))), \(f.late) late, \(f.missed) missed of \(f.drawn); begun \(ms(f.margin)) ms before the refresh; head to frame \(ms(f.poseToGlass.percentile(0.5))) ms, p99 \(ms(f.poseToGlass.percentile(0.99))); \
        GPU \(ms(f.gpu.percentile(0.5))) ms, p99 \(ms(f.gpu.percentile(0.99))) | motion: \(m.imu) samples, \(m.rejected) rejected, newest \(ms(pose.age * 1000)) ms old | lead \(ms(pose.displayLead * 1000)) ms\nplace: still, shake \(px(j.stillShake)) px; turning, shake \(px(j.turningShake)), off \(px(j.turningOff)), p99 \(px(j.turningWorst)) (\(j.frames) frames)\n
        """.utf8))
    }

    func toggleFocus() {
        if scene.trackingMode == .around, scene.focusedSlot != nil { scene.clearFocus() } else if let slot = scene.gazedSlot() { focus(slot) }
    }

    func focusNext() {
        let slots = scene.layout.placements.map(\.slot)
        guard !slots.isEmpty else { return }
        let now = scene.focusedSlot ?? scene.gazedSlot() ?? slots[0]
        let next = slots[((slots.firstIndex(of: now) ?? -1) + 1) % slots.count]
        scene.focus(next)
        if movesPointer { movePointer(to: next) }
    }

    func movePointer(to slot: Int) {
        guard phase == .running, let id = monitors.ids[slot], slotUnderPointer() != slot else { return }
        let b = CGDisplayBounds(id)
        CGWarpMouseCursorPosition(CGPoint(x: b.midX, y: b.midY))
        // Without this macOS ignores the mouse for a quarter second after a warp.
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    /// Brings an app's windows onto a monitor. Asks for Accessibility the first time.
    func bring(_ app: Windows.App, to slot: Int) {
        guard Windows.isAllowed else { return Windows.request() }
        guard phase == .running, let id = monitors.ids[slot] else { return }
        Windows.move(app, to: id)
    }

    func moveFrontWindow(to slot: Int?) {
        guard phase == .running else { return }
        let target = slot.map { monitors.ids[$0] } ?? CGMainDisplayID()
        if let target { Windows.moveFront(to: target) }
    }

    func recenter(level: Bool = false) {
        followsHead = false
        // A focused monitor hangs where it was brought up, which would no longer be in front.
        if scene.trackingMode == .around { scene.clearFocus() }
        if scene.usesGlassesMotion { scene.place(level: level) } else { scene.turnRehearsal(yaw: 0, pitch: 0) }
    }

    private func applyOptics() {
        let o = (calibration.map(Optics.init) ?? .xreal1S).shown(percent: screenSize)
        if scene.optics != o { scene.optics = o }
    }

    func use(_ c: GlassesCalibration) {
        guard c != calibration else { return }
        calibration = c
        let change = { [self] in
            pose.calibrate(c)
            applyOptics()
        }
        // Everything turns a little and changes its size. While the monitors hang in front of the head only the size does.
        if window == nil || scene.isBlack || scene.isPlacing { change() } else { veiled(change) }
    }

    /// How long macOS took to answer when making each monitor.
    var monitorAnswerTimes: String { monitors.answerTimes.sorted { $0.key < $1.key }.map { "\($0.key + 1): \($0.value)" }.joined(separator: ", ") }
    var arrangementHolds: Bool { keeper.isAsPlanned }
    var tuningDescription: String { tuning.description }

    func brightness(of slot: Int) -> Double? { desk.brightness(of: slot) }
    var captureStatistics: [Int: MonitorCapture.Statistics] { captures.mapValues(\.statistics) }

    /// `onlyNew`: those whose monitor has another shape now.
    func showRehearsalPictures(onlyNew: Bool = false) {
        if !onlyNew {
            compositor.removeAllPictures()
            rehearsed = [:]
            // Also after a session: everything where it is, under its own key.
            scene.begin(scene.layout, havePictures: true)
            for d in [SceneState.Dark.closed, .stopping, .paused, .away, .changing] { scene.setDark(d, false, over: 0) }
        }
        for slot in 0..<Slots.maximum {
            let shape = scene.layout.placements.first { $0.slot == slot }?.shape ?? .normal
            guard rehearsed[slot] != shape else { continue }
            rehearsed[slot] = shape
            compositor.update(slot: slot, image: RehearsalPicture.make(slot: slot, shape: shape))
        }
    }
}

/// Ends the process when the main thread is stuck, see `StuckWatch`.
final class MainThreadWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var state = StuckWatch(), ids: Set<CGDirectDisplayID> = [], hasAnswered = true
    private var timer: DispatchSourceTimer?
    private let interval: Double, end: @Sendable () -> Void
    /// Horizon's monitors that should be there.
    var monitors: Set<CGDirectDisplayID> { get { lock.withLock { ids } } set { lock.withLock { ids = newValue } } }

    init(interval: Double = StuckWatch.interval, end: @escaping @Sendable () -> Void) { (self.interval, self.end) = (interval, end) }
    deinit { timer?.cancel() }

    func start() {
        if isStandIn { return }
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "Horizon watch", qos: .userInitiated))
        t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(50))
        t.setEventHandler { [weak self] in self?.look() }
        timer = t
        t.resume()
    }
    func stop() { timer?.cancel(); timer = nil }

    private func look() {
        let answered = lock.withLock { defer { hasAnswered = false }; return hasAnswered }
        if answered { DispatchQueue.main.async { [weak self] in self?.lock.withLock { self?.hasAnswered = true } } }
        guard state.shouldEnd(answered: answered, areMonitorsGone: areMonitorsGone) else { return }
        timer?.cancel()
        end()
    }

    /// macOS may not answer that either, which says the same.
    private func areMonitorsGone() -> Bool {
        let wanted = monitors
        guard !wanted.isEmpty else { return false }
        let done = DispatchSemaphore(value: 0), are = Flag()
        DispatchQueue.global(qos: .userInitiated).async {
            if wanted.isDisjoint(with: Displays.online()) { are.set() }
            done.signal()
        }
        return done.wait(timeout: .now() + 1) == .timedOut || are.isSet
    }
}

/// Set once, on another thread.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
