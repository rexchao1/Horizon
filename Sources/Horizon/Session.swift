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
    @ObservationIgnored private var lastPointerSlot: Int?
    @ObservationIgnored private var displayCheck: Task<Void, Never>?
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
    func start(layout: MonitorLayout, mode: TrackingMode, mount: SensorMount) {
        guard !model.isActive else { return }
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
        attempts = [:]
        nextAttempt = [:]
        lastPointerSlot = nil
        wantedMode = mode
        scene.layout = layout
        scene.trackingMode = glasses == nil ? .around : mode
        pose.reset(mount: mount)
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
            for p in scene.layout.placements {
                try await monitors.create(slot: p.slot, resolution: p.resolution, sharp: sharp)
                try Task.checkCancellation()
            }
            monitorIDs = monitors.ids
            // Arranged too early, macOS has not placed them yet and does it over (found by Pocket XR).
            try await Task.sleep(for: .seconds(1))
        case .arrangement:
            try await arrange()
            try await Task.sleep(for: .milliseconds(600))
            Windows.putBack(remembered, on: monitors.ids)
            remembered = []
        case .capture:
            let content = try await SCShareable.content()
            for (slot, id) in monitors.ids {
                try await startCapture(slot, id, content)
                try Task.checkCancellation()
            }
        case .tracking:
            guard isGlassesSession else { break }
            link.start()
            for _ in 0..<60 where !pose.isReady { try await Task.sleep(for: .milliseconds(100)) }
            followMotion()
        case .presentation:
            if isGlassesSession { try openWindow() }
            startTimer()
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
            scene.usesGlassesMotion = false
            motionAdvice = nil
        case .capture:
            for t in revivals.values { t.cancel() }
            for t in revivals.values { await t.value }
            revivals = [:]
            await withTaskGroup(of: Void.self) { g in for c in captures.values { g.addTask { await c.stop() } } }
            captures = [:]
            policy = CapturePolicy()
        case .arrangement:
            if remembered.isEmpty { remembered = await Windows.remember(on: monitors.ids) }
        case .virtualDisplays:
            monitors.onLost = nil
            await monitors.removeAll()
            monitorIDs = [:]
            if changedDisplays {
                Displays.restoreSaved()
                changedDisplays = false
            }
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            activity = nil
            showRehearsalPictures()
            refreshGlasses()
        }
    }

    // MARK: Pieces

    private var resolutions: [Int: Resolution] { Dictionary(uniqueKeysWithValues: scene.layout.placements.map { ($0.slot, $0.resolution) }) }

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
                try await Task.sleep(for: .milliseconds(800))
            }
        }
        let real = Displays.online().filter { !ours.contains($0) && $0 != glasses?.id && CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
        // The Mac's own screen is the anchor whatever macOS currently calls the main display.
        guard let anchor = real.first(where: { CGDisplayIsBuiltin($0) != 0 }) ?? real.first else { throw SystemError("No screen of this Mac's own is on.") }
        var change = Displays.Change()
        // If the glasses had become the main display, the Mac's own screen takes that place back.
        let glassesWereMain = glasses?.id == CGMainDisplayID()
        let shift = glassesWereMain ? CGDisplayBounds(anchor).origin : .zero
        func bounds(_ id: CGDirectDisplayID) -> CGRect { CGDisplayBounds(id).offsetBy(dx: -shift.x, dy: -shift.y) }
        if glassesWereMain { for d in real { change.origins[d] = bounds(d).origin } }
        let plan = Arrangement.plan(placements: scene.layout.placements, main: bounds(anchor),
                                    others: real.filter { $0 != anchor }.map(bounds), glasses: glasses.map { _ in CGSize(width: 1920, height: 1200) })
        for p in scene.layout.placements {
            guard let id = monitors.ids[p.slot] else { continue }
            change.origins[id] = plan.origins[p.slot]
            if let mode = try monitors.modeChange(slot: p.slot, resolution: p.resolution, sharp: sharp) { change.modes[id] = mode }
        }
        if let g = glasses?.id {
            change.origins[g] = plan.glasses
            if let mode = Displays.glassesMode(g) { change.modes[g] = mode }
        }
        changedDisplays = true
        arranged = resolutions
        try Displays.apply(change)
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
        guard phase == .running else { return }
        stop()
        advice = "macOS removed monitor \(slot + 1), so Horizon stopped. Your windows are back on this Mac."
    }

    private func openWindow() throws {
        guard let g = glasses, let screen = Displays.screen(for: g.id) else { throw SystemError("The glasses' display is not ready.") }
        let scene = scene
        let surface = SurfaceView(compositor: compositor, maximumRate: Float(max(60, screen.maximumFramesPerSecond))) { scene.frame(at: $0) }
        surface.fixedDrawableSize = CGSize(width: 1920, height: 1200)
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
    private func pointTheWay(at now: CFTimeInterval) {
        guard isGlassesSession, window != nil, scene.trackingMode == .around, scene.usesGlassesMotion else { return }
        guard let way = scene.wayToNearest(at: now) else { lostSince = nil; return }
        let since = lostSince ?? now
        if lostSince == nil { lostSince = now }
        // Once each time, and not for a glance down at the keyboard.
        guard since > 0, now - since > 2 else { return }
        lostSince = -1
        compositor.setNote(NoteCard.make(title: "Look \(way)", detail: "Your monitors are there. ⌃⌥⇧R brings them to where you look.", isUrgent: false))
        scene.showNote(for: 4)
    }

    private func note(for g: DisplayFacts) {
        switch GlassesMatcher.signal(of: g) {
        case .native1610: break
        case .onboardSpatialMode: advice = "The glasses are in Wide or 3D mode. Turn that off in their menu, or they and Horizon will both move the picture."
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
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        timer?.tolerance = 0.01
    }

    /// Decides from the motion itself, so it does not matter whether it is late, stops or comes back.
    private func followMotion() {
        guard isGlassesSession else { return }
        let age = pose.age
        if !scene.usesGlassesMotion, pose.isReady, age < 0.3 {
            pose.recenter()
            scene.usesGlassesMotion = true
            scene.trackingMode = wantedMode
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
        if case .waitingForGlasses = phase { run(model.handle(.tick(now))) }
        guard phase == .running else { return }
        followMotion()
        pointTheWay(at: now)
        revive(at: now)
        matchResolutions()
        if isGlassesSession, glasses != nil, window == nil, now >= nextResume { resume() }
        // Only when the pointer arrives on another monitor, or it would undo the shortcuts.
        if let slot = slotUnderPointer(), slot != lastPointerSlot {
            lastPointerSlot = slot
            if scene.trackingMode == .steady, slot != scene.currentSteadySlot { scene.focus(slot) }
        }
        for (slot, rate) in policy.update(scene.visibility(), at: now) { captures[slot]?.setRate(rate) }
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
            let had = self.glasses
            self.refreshGlasses()
            if had != nil, self.glasses == nil { self.run(self.model.handle(.glassesLost(at: CACurrentMediaTime()))) }
            if let g = self.glasses {
                if case .waitingForGlasses = self.phase { self.run(self.model.handle(.glassesReturned)) } else if self.phase == .running, let w = self.window {
                    if w.displayID != g.id { self.closeWindow(); self.resume() } else if let s = Displays.screen(for: g.id), w.frame != s.frame { w.setFrame(s.frame, display: false) }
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
        let facts = Displays.facts()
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

    func moveFrontWindow(to slot: Int?) {
        guard phase == .running else { return }
        let target = slot.map { monitors.ids[$0] } ?? CGMainDisplayID()
        if let target { Windows.moveFront(to: target) }
    }

    func recenter() {
        // A focused monitor hangs where it was brought up, which would no longer be in front.
        if scene.trackingMode == .around { scene.clearFocus() }
        if scene.usesGlassesMotion { pose.recenter() } else { scene.turnRehearsal(yaw: 0, pitch: 0) }
    }

    func level() -> SensorMount? {
        guard scene.usesGlassesMotion else { return nil }
        if scene.trackingMode == .around { scene.clearFocus() }
        pose.level()
        return pose.mount
    }

    var captureStatistics: [Int: MonitorCapture.Statistics] { captures.mapValues(\.statistics) }

    func showRehearsalPictures() {
        compositor.removeAllPictures()
        for slot in 0..<Slots.maximum { compositor.update(slot: slot, image: RehearsalPicture.make(slot: slot)) }
    }
}
