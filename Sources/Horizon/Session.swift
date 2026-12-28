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
    private(set) var phase = SessionPhase.idle
    /// Things the user should know that do not stop the session.
    private(set) var advice: String?
    private(set) var motionAdvice: String?
    private(set) var windowAdvice: String?
    @ObservationIgnored private var lostSince: CFTimeInterval?
    @ObservationIgnored private var placingSince: CFTimeInterval?
    @ObservationIgnored private var restingSince: CFTimeInterval?
    @ObservationIgnored private var nextReport = 0.0
    @ObservationIgnored var reports = true
    /// A set of monitors macOS would not make.
    @ObservationIgnored private var refusedMonitors: Set<Int>?
    @ObservationIgnored private var changesMonitors = false
    private(set) var glasses: DisplayFacts?
    private(set) var monitorIDs: [Int: CGDirectDisplayID] = [:]
    private(set) var isGlassesSession = false
    var needsScreenRecording = false

    @ObservationIgnored let compositor: Compositor
    @ObservationIgnored let scene: SceneState
    @ObservationIgnored let pose = PoseStore()
    @ObservationIgnored let link: GlassesLink
    @ObservationIgnored private var model = SessionModel()
    @ObservationIgnored private var monitors = VirtualMonitors()
    @ObservationIgnored private var captures: [Int: MonitorCapture] = [:]
    @ObservationIgnored private var policy = CapturePolicy()
    @ObservationIgnored private(set) var window: GlassesWindow?
    @ObservationIgnored private var timer: Timer?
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
    @ObservationIgnored private var lastPointerSlot: Int?
    @ObservationIgnored private var displayCheck: Task<Void, Never>?
    @ObservationIgnored private let tuning = StartTuning.current
    @ObservationIgnored private var keeper = ArrangementKeeper(.current)
    /// Puts late overrides by macOS right during the first seconds.
    @ObservationIgnored private var keeping: Task<Void, Never>?
    /// What can be recorded, asked for while the monitors are still being arranged.
    @ObservationIgnored private var earlyContent: Task<SCShareableContent, Error>?
    /// When each part of the last start and stop was done.
    @ObservationIgnored private(set) var startTimes = Timeline(at: 0)
    @ObservationIgnored private(set) var stopTimes = Timeline(at: 0)
    @ObservationIgnored private var wantedMode = TrackingMode.around
    @ObservationIgnored var sharp = true
    @ObservationIgnored var movesPointer = true
    @ObservationIgnored var onEnded: (() -> Void)?

    init(layout: MonitorLayout) throws {
        compositor = try Compositor()
        scene = SceneState(layout: layout, pose: pose)
        link = GlassesLink(store: pose)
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

    // MARK: Start and stop

    /// Nothing about the Mac changes until this is called.
    func start(layout: MonitorLayout, mode: TrackingMode) {
        guard !model.isActive else { return }
        startTimes = Timeline(at: CACurrentMediaTime())
        refreshGlasses()
        guard ScreenRecording.isAllowed else {
            needsScreenRecording = true
            return
        }
        advice = nil
        needsScreenRecording = false
        motionAdvice = nil
        windowAdvice = nil
        lostSince = nil
        refusedMonitors = nil
        attempts = [:]
        nextAttempt = [:]
        lastPointerSlot = nil
        wantedMode = mode
        scene.layout = layout
        scene.trackingMode = glasses == nil ? .around : mode
        scene.canvas = nil
        pose.reset()
        placingSince = nil
        isGlassesSession = glasses != nil
        run(model.handle(.start(needsGlasses: isGlassesSession)))
    }

    func stop() { run(model.handle(.stop)) }

    /// For quitting: returns when everything has been put back.
    func stopAndWait() async {
        stop()
        while model.isActive { try? await Task.sleep(for: .milliseconds(20)) }
    }

    private func run(_ actions: [SessionModel.Action]) {
        if model.phase == .running, case .starting = phase { startTimes.mark("running", at: CACurrentMediaTime()) }
        phase = model.phase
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
                    for step in steps { await self?.undo(step) }
                    guard let self else { return }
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
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical, .idleSystemSleepDisabled], reason: "Horizon session")
            monitors.onLost = { [weak self] slot in self?.monitorLost(slot) }
            keeper = ArrangementKeeper(tuning)
            // Only listens. Early, because the first readings take a moment; `tracking` waits for them.
            if isGlassesSession { link.start() }
            // The first question starts macOS's recording service, which can happen meanwhile.
            Task { _ = try? await SCShareable.content() }
            try await monitors.create(scene.layout.placements.map { .init($0, sharp: sharp) }, tuning: tuning)
            try Task.checkCancellation()
            startTimes.mark("created", at: CACurrentMediaTime())
            monitorIDs = monitors.ids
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
            Windows.putBack(remembered, on: monitors.ids)
            remembered = []
            try await waitForPictures()
        case .tracking:
            guard isGlassesSession else { break }
            let end = CACurrentMediaTime() + 6
            while !pose.isReady, CACurrentMediaTime() < end { try await Task.sleep(for: .milliseconds(20)) }
            followMotion()
        case .presentation:
            if isGlassesSession {
                // AppKit hears of a changed display later than everyone else.
                let end = CACurrentMediaTime() + 2
                while let g = glasses, Displays.screen(for: g.id) == nil, CACurrentMediaTime() < end { try await Task.sleep(for: .milliseconds(20)) }
                try openWindow()
            }
            startTimer()
            keeping = Task { [weak self] in
                guard let keeper = self?.keeper else { return }
                try? await keeper.watch(while: {
                    switch self?.phase {
                    case .starting, .running: true
                    default: false
                    }
                }, again: { await self?.arrangeAgain() })
            }
        }
    }

    private func undo(_ step: SessionStep) async {
        switch step {
        case .presentation:
            timer?.invalidate()
            timer = nil
            for t in [resuming, resizing] { t?.cancel(); await t?.value }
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
            stopTimes.mark("streams stopped", at: CACurrentMediaTime())
        case .arrangement:
            await keeping?.value
            keeping = nil
            if remembered.isEmpty { remembered = await Windows.remember(on: monitors.ids) }
        case .virtualDisplays:
            monitors.onLost = nil
            earlyContent = nil
            link.stop()
            await monitors.removeAll(tuning: tuning)
            stopTimes.mark("monitors removed", at: CACurrentMediaTime())
            monitorIDs = [:]
            if changedDisplays {
                Displays.restoreSaved()
                changedDisplays = false
            }
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            activity = nil
            stopTimes.mark("displays restored", at: CACurrentMediaTime())
            showRehearsalPictures()
            refreshGlasses()
        }
    }

    // MARK: Pieces

    private var resolutions: [Int: Resolution] { Dictionary(uniqueKeysWithValues: scene.layout.placements.map { ($0.slot, $0.resolution) }) }

    private var ownDisplays: Set<CGDirectDisplayID> { Set(Displays.online()).subtracting(monitors.ids.values).subtracting(glasses.map { [$0.id] } ?? []) }

    private func arrange() async throws {
        let ours = Set(monitors.ids.values)
        if let g = glasses?.id {
            // Whichever of the two mirrors the other. Apart first, because until then both report the same place.
            let mirrors = Displays.online().filter { d in !ours.contains(d) && (d == g ? CGDisplayMirrorsDisplay(d) != 0 : CGDisplayMirrorsDisplay(d) == g) }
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
        }
        let real = Displays.online().filter { !ours.contains($0) && $0 != glasses?.id && CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
        // The Mac's own screen is the anchor whatever macOS currently calls the main display. There is none with the lid
        // closed: then a monitor becomes the main display.
        let anchor = real.first(where: { CGDisplayIsBuiltin($0) != 0 }) ?? real.first
        if anchor == nil, glasses == nil { throw SystemError("This Mac has no screen on.") }
        var change = Displays.Change(), modes: [CGDirectDisplayID: CGDisplayMode] = [:]
        // If the glasses had become the main display, the Mac's own screen takes that place back.
        let glassesWereMain = anchor != nil && glasses?.id == CGMainDisplayID()
        let shift = glassesWereMain ? CGDisplayBounds(anchor!).origin : .zero
        func bounds(_ id: CGDirectDisplayID) -> CGRect { CGDisplayBounds(id).offsetBy(dx: -shift.x, dy: -shift.y) }
        if glassesWereMain { for d in real { change.origins[d] = bounds(d).origin } }
        let plan = Arrangement.plan(placements: scene.layout.placements, main: anchor.map(bounds),
                                    others: real.filter { $0 != anchor }.map(bounds), glasses: glasses.map { _ in CGSize(width: 1920, height: 1200) })
        for p in scene.layout.placements {
            guard let id = monitors.ids[p.slot] else { continue }
            change.origins[id] = plan.origins[p.slot]
            if let mode = try monitors.modeChange(p, sharp: sharp) { modes[id] = mode }
        }
        // What was asked about them before is then no longer true.
        if !modes.isEmpty { earlyContent = nil }
        if let g = glasses?.id {
            change.origins[g] = plan.glasses
            if let mode = Displays.glassesMode(g) { modes[g] = mode }
        }
        change.modes = modes
        // What it should look like then. The Mac's own displays are to stay where they are.
        var expected = Displays.places(ours.union(real).union(glasses.map { [$0.id] } ?? []))
        for id in expected.keys {
            if let mode = modes[id] { expected[id] = DisplayPlace(bounds: CGRect(x: 0, y: 0, width: mode.width, height: mode.height), pixelsWide: mode.pixelWidth) }
            expected[id]!.bounds.origin = change.origins[id] ?? bounds(id).origin
        }
        changedDisplays = true
        arranged = resolutions
        arrangedAround = ownDisplays
        try Displays.apply(change)
        keeper.arranged(expected)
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
        try? await arrange()
        matchPixels()
    }

    /// Starts every stream that is missing. While displays are still changing macOS may refuse one, so it is tried again.
    private func startCaptures() async throws {
        let giveUp = CACurrentMediaTime() + 2
        while true {
            do {
                let early = try? await earlyContent?.value
                earlyContent = nil
                let known = Set(early?.displays.map(\.displayID) ?? [])
                let content = if let early, known.isSuperset(of: monitors.ids.values) { early } else { try await SCShareable.content() }
                try Task.checkCancellation()
                let missing = monitors.ids.filter { captures[$0.key]?.hasEnded ?? true }
                if tuning.streams == .parallel {
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        for (slot, id) in missing { group.addTask { try await self.startCapture(slot, id, content) } }
                        try await group.waitForAll()
                    }
                } else { for (slot, id) in missing { try await startCapture(slot, id, content) } }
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
                return
            }
            if captures.values.contains(where: \.hasEnded) { try await startCaptures() }
            try await Task.sleep(for: .milliseconds(5))
        }
        startTimes.mark("every first picture", at: CACurrentMediaTime())
    }

    private func startCapture(_ slot: Int, _ id: CGDirectDisplayID, _ content: SCShareableContent) async throws {
        guard let pixels = monitors.pixels(slot: slot) else { throw SystemError("Monitor \(slot + 1) has no size.") }
        let compositor = compositor
        let c = MonitorCapture(slot: slot, pixels: pixels, onFrame: { compositor.update(slot: $0, pixelBuffer: $1) })
        try await c.start(displayID: id, content: content)
        captures[slot] = c
        policy.forget(slot)
    }

    /// The monitors' real sizes, after macOS changed them.
    private func matchPixels() { for (slot, c) in captures { if let p = monitors.pixels(slot: slot) { c.setPixels(p) } } }

    private func monitorLost(_ slot: Int) {
        monitorIDs = monitors.ids
        switch phase {
        case .starting, .running: stop()
        default: return
        }
        advice = "macOS removed monitor \(slot + 1), so Horizon stopped. Your windows are back on this Mac."
    }

    private func openWindow() throws {
        // Their mode may just have been changed.
        let had = glasses
        refreshGlasses()
        if glasses == nil { glasses = had }
        guard let g = glasses, let screen = Displays.screen(for: g.id) else { throw SystemError("The glasses' display is not ready.") }
        scene.canvas = GlassesMatcher.signal(of: g) == .ultrawide ? .canvas(wide: g.pixelsWide, high: g.pixelsHigh) : nil
        let scene = scene
        let pose = pose
        // The old way stays to compare with: HORIZON_OUTPUT=queued.
        let direct = ProcessInfo.processInfo.environment["HORIZON_OUTPUT"] != "queued"
        let surface = SurfaceView(compositor: compositor, maximumRate: Float(max(60, screen.maximumFramesPerSecond)), directTo: direct ? screen : nil,
                                  onShown: { head, time in if scene.drawsWithHead { pose.drew(head, shown: time) } }) { scene.frame(at: $0) }
        surface.fixedDrawableSize = scene.canvas.map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) } ?? CGSize(width: 1920, height: 1200)
        clearGlasses(g.id, screen)
        let w = GlassesWindow(screen: screen, displayID: g.id, surface: surface)
        w.orderFrontRegardless()
        window = w
        note(for: g)
    }

    /// Horizon's picture covers the glasses' whole display, so no window may be left under it.
    private func clearGlasses(_ id: CGDirectDisplayID, _ screen: NSScreen) {
        guard let mac = NSScreen.screens.first(where: { s in Displays.facts().contains { $0.isBuiltIn && Displays.screen(for: $0.id) == s } })
                ?? NSScreen.screens.first(where: { $0 != screen }) else { return }
        for w in NSApp.windows where w.isVisible && w.level == .normal && w.screen == screen {
            let room = mac.visibleFrame, size = CGSize(width: min(w.frame.width, 1040, room.width), height: min(w.frame.height, 720, room.height))
            w.setFrame(NSRect(x: room.midX - size.width / 2, y: room.midY - size.height / 2, width: size.width, height: size.height), display: true)
        }
        let macID = (mac.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        if Windows.isAllowed { Windows.moveAll(from: id, to: macID) } else {
            let apps = Windows.apps(on: id)
            if !apps.isEmpty { windowAdvice = "\(apps.joined(separator: ", ")) has a window behind the picture in the glasses. Stop, drag it onto the Mac, and start again." }
        }
    }

    /// Black everywhere looks like a failure, so say where the monitors are.
    /// Start is pressed on the Mac, usually looking down at it. So the monitors first stay in front of the head, and
    /// hang where it comes to rest.
    private func chooseThePlace(at now: CFTimeInterval) {
        guard window != nil, scene.usesGlassesMotion, scene.trackingMode == .around else { return }
        guard let since = placingSince else {
            placingSince = now
            restingSince = nil
            scene.isPlacing = true
            compositor.setNote(NoteCard.make(title: "Look where you want your monitors", detail: "Hold still for a moment. ⌃⌥R brings them to where you look.", isUrgent: false))
            scene.showNote(for: 4)
            return
        }
        guard scene.isPlacing else { return }
        if pose.speed > 6 { restingSince = nil } else if restingSince == nil { restingSince = now }
        if now - since > 2.5, let r = restingSince, now - r > 0.5 { scene.place() } else if now - since > 8 { scene.place() }
    }

    private func pointTheWay(at now: CFTimeInterval) {
        guard isGlassesSession, window != nil, scene.trackingMode == .around, scene.usesGlassesMotion, !scene.isPlacing else { return }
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
        window?.surface.stop()
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
    }

    /// Tried again every few seconds by `tick` for as long as the glasses are there without a picture.
    private func resume() {
        guard resuming == nil else { return }
        resuming = Task {
            defer { resuming = nil; nextResume = CACurrentMediaTime() + 3 }
            do {
                try await Task.sleep(for: .milliseconds(600))
                guard phase == .running, glasses != nil else { return }
                try await arrange()
                try await Task.sleep(for: .milliseconds(600))
                guard phase == .running, window == nil, glasses != nil else { return }
                matchPixels()
                advice = nil
                try openWindow()
            } catch is CancellationError {} catch { advice = "The glasses came back but cannot be used yet. \(error.localizedDescription)" }
        }
    }

    /// Adds and removes monitors while everything else goes on.
    private func matchMonitors() {
        let wanted = Set(scene.layout.placements.map(\.slot))
        guard resizing == nil, resuming == nil, wanted != Set(monitors.ids.keys), wanted != refusedMonitors else { return }
        resizing = Task {
            changesMonitors = true
            defer { changesMonitors = false; resizing = nil; monitorIDs = monitors.ids }
            do {
                let old = Set(monitors.ids.keys).subtracting(wanted)
                for slot in old {
                    if let c = captures.removeValue(forKey: slot) { await c.stop() }
                    compositor.removePicture(slot: slot)
                }
                // Their windows go to the other displays by themselves: macOS sees to that.
                if !old.isEmpty { await monitors.remove(old, tuning: tuning) }
                try await monitors.create(scene.layout.placements.map { .init($0, sharp: sharp) }, tuning: tuning)
                try await Displays.waitUntilQuiet(tuning.listedQuiet, limit: 1000, poll: tuning.poll)
                earlyContent = nil
                try await arrange()
                try await settle()
                try await startCaptures()
                matchPixels()
                refusedMonitors = nil
            } catch is CancellationError {} catch {
                // Not again and again: the screens would blink each time.
                refusedMonitors = wanted
                advice = "The monitors could not be changed. \(error.localizedDescription) Stop and start to try again."
            }
        }
    }

    /// Puts right a resolution chosen while the session could not act on it.
    private func matchResolutions() {
        let wanted = resolutions
        guard resizing == nil, wanted != arranged else { return }
        arranged = wanted // Also when it fails: once refused, asking again would only make the screens blink.
        resizing = Task {
            defer { resizing = nil }
            do {
                try await arrange()
                try await Task.sleep(for: .milliseconds(500))
                matchPixels()
            } catch is CancellationError {} catch { advice = error.localizedDescription }
        }
    }

    // MARK: While running

    private func startTimer() {
        // Often, because a fast glance reaches the next monitor in 60 ms; and also while a menu is open or something is dragged.
        let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        t.tolerance = 0.001
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Decides from the motion itself, so it does not matter whether it is late, stops or comes back.
    private func followMotion() {
        guard isGlassesSession else { return }
        let age = pose.age
        if !scene.usesGlassesMotion, pose.isReady, age < 0.3 {
            scene.usesGlassesMotion = true
            scene.trackingMode = wantedMode
            scene.place()
            motionAdvice = nil
        } else if motionAdvice == nil, !pose.isReady || age > 1.5 {
            scene.usesGlassesMotion = false
            // Four monitors nobody can look around at are useless; one steady one is not.
            scene.trackingMode = .steady
            if wantedMode == .around {
                motionAdvice = "No motion from the glasses, so one monitor is shown at a time. If this stays, check that Ethernet is on in the glasses' menu."
            }
        }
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
            if n == 5 { advice = "macOS keeps stopping the picture of monitor \(slot + 1). Horizon keeps trying." }
            revivals[slot] = Task {
                defer { revivals[slot] = nil }
                guard let content = try? await SCShareable.content(), !Task.isCancelled else { return }
                try? await startCapture(slot, id, content)
                if n >= 5, captures[slot] != nil { advice = nil }
            }
        }
    }

    private func tick() {
        let now = CACurrentMediaTime()
        if phase == .running { for (slot, rate) in policy.update(scene.visibility(), at: now) { captures[slot]?.setRate(rate) } }
        // The rest is slower business.
        guard now >= nextChecks else { return }
        nextChecks = now + 0.05
        if case .waitingForGlasses = phase { run(model.handle(.tick(now))) }
        guard phase == .running else { return }
        followMotion()
        chooseThePlace(at: now)
        pointTheWay(at: now)
        report(at: now)
        revive(at: now)
        matchMonitors()
        matchResolutions()
        if isGlassesSession, glasses != nil, window == nil, now >= nextResume { resume() }
        // Only when the pointer arrives on another monitor, or it would undo the shortcuts.
        if let slot = slotUnderPointer(), slot != lastPointerSlot {
            lastPointerSlot = slot
            if scene.trackingMode == .steady, slot != scene.currentSteadySlot { scene.focus(slot) }
        }
    }

    func slotUnderPointer() -> Int? {
        guard let p = CGEvent(source: nil)?.location else { return nil }
        return monitors.ids.first { CGDisplayBounds($0.value).contains(p) }?.key
    }

    private func displaysChanged() {
        // At once: macOS may move the window onto the Mac's own screen, where it would cover everything.
        if let w = window, !Displays.online().contains(w.displayID) { closeWindow() }
        displayCheck?.cancel()
        // macOS sends several of these for one change.
        displayCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            // The lid was opened or closed, or a screen came or went: the monitors belong around what there is now.
            let own = self.ownDisplays
            if self.phase == .running, own != self.arrangedAround { self.arranged = [:] }
            let had = self.glasses
            self.refreshGlasses()
            if had != nil, self.glasses == nil { self.run(self.model.handle(.glassesLost(at: CACurrentMediaTime()))) }
            if let g = self.glasses {
                if case .waitingForGlasses = self.phase { self.run(self.model.handle(.glassesReturned)) } else if self.phase == .running, let w = self.window {
                    if w.displayID != g.id || (GlassesMatcher.signal(of: g) == .ultrawide) != (self.scene.canvas != nil) { self.closeWindow(); self.resume() } else if let s = Displays.screen(for: g.id), w.frame != s.frame { w.setFrame(s.frame, display: false) }
                    if g != had { self.note(for: g) }
                }
            }
        }
    }

    private func woke() {
        guard phase == .running else { return }
        attempts = [:]
        nextAttempt = [:]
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

    func apply(layout: MonitorLayout) {
        // Moving a monitor is only a picture. `tick` notices a different resolution, which is a real display change.
        scene.layout = layout
    }

    func setMode(_ mode: TrackingMode) {
        wantedMode = mode
        motionAdvice = nil
        // Without motion `followMotion` puts the steady monitor back, and says why.
        scene.trackingMode = mode
    }

    func focus(_ slot: Int, toggles: Bool = false) {
        if toggles, scene.trackingMode == .around, scene.focusedSlot == slot { scene.clearFocus(); return }
        scene.focus(slot)
        if movesPointer { movePointer(to: slot) }
    }

    /// Everything measured since the last call.
    func measure() -> (frames: FrameStatistics?, place: PictureJudge.Score) {
        defer { window?.surface.resetStatistics() }
        return (window?.surface.statistics, pose.takeScore())
    }

    /// What decides how still the monitors stand, every ten seconds, for whoever started Horizon from a terminal.
    private func report(at now: CFTimeInterval) {
        guard reports, isGlassesSession, let s = window?.surface, now >= nextReport else { return }
        defer { nextReport = now + 10; s.resetStatistics() }
        guard nextReport > 0 else { return }
        let f = s.statistics, m = link.statistics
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
        // A focused monitor hangs where it was brought up, which would no longer be in front.
        if scene.trackingMode == .around { scene.clearFocus() }
        if scene.usesGlassesMotion { scene.place(level: level) } else { scene.turnRehearsal(yaw: 0, pitch: 0) }
    }

    func use(_ c: GlassesCalibration) {
        pose.calibrate(c)
        scene.optics = Optics(c)
    }

    /// How long macOS took to answer when making each monitor.
    var monitorAnswerTimes: String { monitors.answerTimes.sorted { $0.key < $1.key }.map { "\($0.key + 1): \($0.value)" }.joined(separator: ", ") }
    var arrangementHolds: Bool { keeper.isAsPlanned }
    var tuningDescription: String { tuning.description }

    var captureStatistics: [Int: MonitorCapture.Statistics] { captures.mapValues(\.statistics) }

    func showRehearsalPictures() {
        compositor.removeAllPictures()
        for slot in 0..<Slots.maximum { compositor.update(slot: slot, image: RehearsalPicture.make(slot: slot)) }
    }
}
