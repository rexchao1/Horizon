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
    @ObservationIgnored private var restarts: [Int: Int] = [:]
    @ObservationIgnored private var displayCheck: Task<Void, Never>?
    @ObservationIgnored private var wantedMode = TrackingMode.around
    @ObservationIgnored var sharp = true
    @ObservationIgnored var movesPointer = true
    @ObservationIgnored var onEnded: (() -> Void)?

    init(layout: Layout) throws {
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
    func start(layout: Layout, mode: TrackingMode, mount: SensorMount, manualGlasses: CGDirectDisplayID? = nil) {
        guard !model.isActive else { return }
        refreshGlasses(manual: manualGlasses)
        guard ScreenRecording.isAllowed else {
            needsScreenRecording = true
            return
        }
        advice = nil
        needsScreenRecording = false
        restarts = [:]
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
            case .resumeOutput: Task { await self.resume() }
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
            try arrange()
            try await Task.sleep(for: .milliseconds(600))
            Windows.putBack(remembered, on: monitors.ids)
            remembered = []
        case .capture:
            let content = try await SCShareable.content()
            for (slot, id) in monitors.ids { try await startCapture(slot, id, content) }
        case .tracking:
            guard isGlassesSession else { break }
            link.start()
            for _ in 0..<60 where !pose.isReady { try await Task.sleep(for: .milliseconds(100)) }
            if pose.isReady {
                scene.usesGlassesMotion = true
                pose.recenter()
            } else if wantedMode == .around {
                // Four monitors nobody can look around at are useless; one steady one is not.
                scene.trackingMode = .steady
                advice = "No motion from the glasses, so one monitor is shown at a time. Check that Ethernet is on in the glasses' menu, then start again."
            }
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
            closeWindow()
        case .tracking:
            link.stop()
            scene.usesGlassesMotion = false
        case .capture:
            for c in captures.values { await c.stop() }
            captures = [:]
            policy = CapturePolicy()
        case .arrangement:
            if remembered.isEmpty { remembered = Windows.remember(on: monitors.ids) }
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

    private func arrange() throws {
        let ours = Set(monitors.ids.values)
        let real = Displays.online().filter { !ours.contains($0) && $0 != glasses?.id && CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
        // The Mac's own screen is the anchor whatever macOS currently calls the main display.
        guard let anchor = real.first(where: { CGDisplayIsBuiltin($0) != 0 }) ?? real.first else { throw SystemError("No screen of this Mac's own is on.") }
        var change = Displays.Change()
        let plan = Arrangement.plan(placements: scene.layout.placements, main: CGDisplayBounds(anchor),
                                    others: real.filter { $0 != anchor }.map(CGDisplayBounds), glasses: glasses.map { _ in CGSize(width: 1920, height: 1200) })
        for p in scene.layout.placements {
            guard let id = monitors.ids[p.slot] else { continue }
            change.origins[id] = plan.origins[p.slot]
            if let mode = try monitors.modeChange(slot: p.slot, resolution: p.resolution, sharp: sharp) { change.modes[id] = mode }
        }
        if let g = glasses?.id {
            change.origins[g] = plan.glasses
            if CGDisplayIsInMirrorSet(g) != 0 { change.unmirror.append(g) }
            if let mode = Displays.glassesMode(g) { change.modes[g] = mode }
        }
        changedDisplays = true
        try Displays.apply(change)
    }

    private func startCapture(_ slot: Int, _ id: CGDirectDisplayID, _ content: SCShareableContent) async throws {
        guard let pixels = monitors.pixels(slot: slot) else { throw SystemError("Monitor \(slot + 1) has no size.") }
        let compositor = compositor
        let c = MonitorCapture(slot: slot, pixels: pixels, onFrame: { compositor.update(slot: $0, pixelBuffer: $1) },
                               onStop: { slot, _ in Task { @MainActor [weak self] in self?.captureStopped(slot) } })
        try await c.start(displayID: id, content: content)
        captures[slot] = c
    }

    private func captureStopped(_ slot: Int) {
        guard phase == .running, let id = monitors.ids[slot] else { return }
        captures[slot] = nil
        let attempt = restarts[slot, default: 0]
        guard attempt < 5 else {
            advice = "macOS keeps stopping the picture of monitor \(slot + 1). Stop and start again."
            return
        }
        restarts[slot] = attempt + 1
        Task {
            try? await Task.sleep(for: .seconds(Double(attempt) * 0.5 + 0.3))
            guard phase == .running, captures[slot] == nil, let content = try? await SCShareable.content() else { return }
            do { try await startCapture(slot, id, content) } catch { captureStopped(slot) }
        }
    }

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
        let w = GlassesWindow(screen: screen, displayID: g.id, surface: surface)
        w.orderFrontRegardless()
        window = w
        note(for: g)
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

    private func resume() async {
        try? await Task.sleep(for: .milliseconds(600))
        guard phase == .running else { return }
        do {
            try arrange()
            try await Task.sleep(for: .milliseconds(600))
            guard phase == .running, window == nil else { return }
            try openWindow()
        } catch { advice = "The glasses came back but could not be used: \(error.localizedDescription)" }
    }

    // MARK: While running

    private func startTimer() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        timer?.tolerance = 0.01
    }

    private func tick() {
        let now = CACurrentMediaTime()
        if case .waitingForGlasses = phase { run(model.handle(.tick(now))) }
        guard phase == .running else { return }
        if scene.trackingMode == .steady, let slot = slotUnderPointer(), slot != scene.currentSteadySlot { scene.focus(slot) }
        for (slot, rate) in policy.update(scene.visibility(), at: now) {
            guard let c = captures[slot] else { continue }
            Task { try? await c.setRate(rate) }
        }
    }

    func slotUnderPointer() -> Int? {
        guard let p = CGEvent(source: nil)?.location else { return nil }
        return monitors.ids.first { CGDisplayBounds($0.value).contains(p) }?.key
    }

    private func displaysChanged() {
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
                    if w.displayID != g.id { self.closeWindow(); await self.resume() } else if let s = Displays.screen(for: g.id), w.frame != s.frame { w.setFrame(s.frame, display: false) }
                    if g != had { self.note(for: g) }
                }
            }
        }
    }

    private func woke() {
        guard phase == .running else { return }
        restarts = [:]
        // Streams usually survive sleep; ones that did not report it themselves and restart.
        displaysChanged()
    }

    func refreshGlasses(manual: CGDirectDisplayID? = nil) {
        let facts = Displays.facts()
        let chosen = manual ?? manualGlasses
        glasses = GlassesMatcher.find(in: facts) ?? facts.first { $0.id == chosen && !$0.isBuiltIn && !$0.isHorizon }
    }
    @ObservationIgnored var manualGlasses: CGDirectDisplayID?

    // MARK: Actions

    func apply(layout: Layout) {
        let old = scene.layout
        scene.layout = layout
        // Moving a monitor is only a picture. A different resolution is a real display change.
        guard phase == .running, zip(old.placements, layout.placements).contains(where: { $0.resolution != $1.resolution }) else { return }
        Task {
            do {
                try arrange()
                try await Task.sleep(for: .milliseconds(500))
                for (slot, c) in captures { if let p = monitors.pixels(slot: slot) { try await c.setPixels(p) } }
            } catch { advice = error.localizedDescription }
        }
    }

    func setMode(_ mode: TrackingMode) {
        guard mode == .steady || !isGlassesSession || pose.isReady else { return }
        scene.trackingMode = mode
    }

    func focus(_ slot: Int) {
        if scene.trackingMode == .around, scene.focusedSlot == slot { scene.clearFocus(); return }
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
        if let target { _ = Windows.moveFront(to: target) }
    }

    func recenter() { if scene.usesGlassesMotion { pose.recenter() } else { scene.turnRehearsal(yaw: 0, pitch: 0) } }
    func level() -> SensorMount? {
        guard scene.usesGlassesMotion else { return nil }
        pose.level()
        return pose.mount
    }

    var captureStatistics: [Int: MonitorCapture.Statistics] { captures.mapValues(\.statistics) }

    func showRehearsalPictures() {
        compositor.removeAllPictures()
        for slot in 0..<Slots.maximum { compositor.update(slot: slot, image: RehearsalPicture.make(slot: slot)) }
    }
}
