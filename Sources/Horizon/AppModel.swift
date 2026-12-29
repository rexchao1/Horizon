import AppKit
import Carbon.HIToolbox
import HorizonCore
import HorizonGlasses
import HorizonGuard
import HorizonInputs
import HorizonRender
import HorizonSystem
import Observation
import SwiftUI

/// What a glasses button, a shortcut or a voice command can do.
enum HorizonAction: String, CaseIterable, Identifiable {
    case none, recenter, pause, focus, nextMonitor, bar, glance, quiet, talk, playPause, nextTrack
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: "Nothing"
        case .recenter: "Recenter"
        case .pause: "Pause or show the picture"
        case .focus: "Focus what I look at"
        case .nextMonitor: "Next monitor"
        case .bar: "Quick bar"
        case .glance: "Glance"
        case .quiet: "Quiet on or off"
        case .talk: "Voice command"
        case .playPause: "Play or pause"
        case .nextTrack: "Next track"
        }
    }
}

extension String {
    var isBlank: Bool { allSatisfy(\.isWhitespace) }
}

@MainActor @Observable
final class AppModel {
    let session: Session
    let companion: Companion
    let panel = GlassesPanel()
    let bar = QuickBar()
    /// The glasses show nothing while true; monitors and windows stay as they are.
    var isPaused = false { didSet { if isPaused != oldValue { session.setPaused(isPaused) } } }
    /// Looking down at the Mac's own screen fades the monitors out and clears the tint.
    var clearsWhenLookingAway: Bool { didSet { defaults.set(clearsWhenLookingAway, forKey: "lookAway"); session.clearsWhenLookingAway = clearsWhenLookingAway } }
    /// Less work for the glasses: lower refresh rate and brightness.
    var runsCool: Bool { didSet { defaults.set(runsCool, forKey: "cool"); applyCool() } }
    private(set) var layouts: [MonitorLayout]
    /// As the user made it, which is what is saved.
    private(set) var layout: MonitorLayout
    /// As it hangs: bent monitors that would touch move apart a little. While something is being changed it is `layout` itself.
    var shown: MonitorLayout { isEditing ? layout : layout.hung() }
    @ObservationIgnored private var isEditing = false
    /// What was there when a hand went down on a slider, so that monitors pushed aside come back when it goes back.
    @ObservationIgnored private var held: MonitorLayout?
    /// How much of the room shows through all monitors. See `Comfort.transparency`.
    private(set) var transparency = 0.0
    /// As last saved.
    @ObservationIgnored private var settledTransparency = 0.0
    /// The monitor that Size, Curve, Lean and Height are for; nil means all of them. The window, the menu and the quick bar share it.
    private(set) var selected: Int? = 0
    /// The panel in the Mac's menu bar.
    let menu = MenuWindow()
    /// What the last Tidy up did, for as long as its button says so.
    private(set) var tidying: Tidying?
    enum Tidying { case done, nothing }
    @ObservationIgnored private var tidyingEnds: Task<Void, Never>?
    /// The window shows what the glasses show instead of the map.
    var showsPreview = false
    /// Set only when drawing the interface to files.
    @ObservationIgnored var pretend: Look?
    /// The main window's once it has been open, so that Undo in the Edit menu works.
    @ObservationIgnored var undo: UndoManager? = UndoManager() { didSet { canUndo = undo?.canUndo ?? false } }
    private(set) var canUndo = false
    private(set) var saveProblem: String?
    private(set) var glassesState = GlassesControl.State()
    private(set) var refusedShortcuts = 0
    var sharp: Bool { didSet { defaults.set(sharp, forKey: "sharp"); session.sharp = sharp } }
    var enhancesText: Bool { didSet { defaults.set(enhancesText, forKey: "enhancesText"); session.scene.enhancesText = enhancesText } }
    var softensWhite: Bool { didSet { defaults.set(softensWhite, forKey: "softWhite"); applyComfort() } }
    /// 1, 0 or -1. See `ScanOut.strength`.
    var rowCorrection: Int { didSet { defaults.set(rowCorrection, forKey: "rowCorrection"); session.scene.rowCorrection = Double(rowCorrection) } }
    /// Milliseconds. See `PoseStore.displayLead`.
    var displayLead: Double { didSet { defaults.set(displayLead, forKey: "displayLead"); session.pose.displayLead = displayLead / 1000 } }
    var movesPointer: Bool { didSet { defaults.set(movesPointer, forKey: "movesPointer"); session.movesPointer = movesPointer } }
    var showsMusic: Bool { didSet { defaults.set(showsMusic, forKey: "music"); companion.setMusic(showsMusic) } }
    var usesGestures: Bool { didSet { defaults.set(usesGestures, forKey: "gestures"); applyGestures() } }
    var usesAirPods: Bool { didSet { defaults.set(usesAirPods, forKey: "airPods"); applyGestures() } }
    var usesVoice: Bool
    var usesButtons: Bool { didSet { defaults.set(usesButtons, forKey: "buttons"); applyButtons() } }
    private(set) var buttonActions: [String: HorizonAction]

    @ObservationIgnored private let store: LayoutStore
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored let hotKeys = HotKeys()
    @ObservationIgnored private var control: GlassesControl?
    @ObservationIgnored private var borrowed: Borrowed!
    @ObservationIgnored private(set) var recorder: Recorder!
    @ObservationIgnored private let wayOut = WayOut()
    /// Tests put a simulator here before `connectGlasses`.
    @ObservationIgnored var controlEndpoint = ControlEndpoint.glasses
    @ObservationIgnored private var calibration: GlassesCalibration?

    init(directory: URL, defaults: UserDefaults) throws {
        self.defaults = defaults
        store = LayoutStore(directory: directory)
        layouts = store.layouts
        layout = store.selected
        session = try Session(layout: store.selected)
        companion = Companion(session: session)
        clearsWhenLookingAway = defaults.object(forKey: "lookAway") as? Bool ?? true
        runsCool = defaults.bool(forKey: "cool")
        sharp = defaults.object(forKey: "sharp") as? Bool ?? true
        enhancesText = defaults.object(forKey: "enhancesText") as? Bool ?? true
        softensWhite = defaults.bool(forKey: "softWhite")
        rowCorrection = defaults.object(forKey: "rowCorrection") as? Int ?? 1
        displayLead = defaults.object(forKey: "displayLead") as? Double ?? 12
        movesPointer = defaults.object(forKey: "movesPointer") as? Bool ?? true
        showsMusic = defaults.bool(forKey: "music")
        usesGestures = defaults.bool(forKey: "gestures")
        usesAirPods = defaults.bool(forKey: "airPods")
        usesVoice = defaults.bool(forKey: "voice")
        usesButtons = defaults.bool(forKey: "buttons")
        buttonActions = (defaults.dictionary(forKey: "buttonActions") as? [String: String] ?? [:]).compactMapValues(HorizonAction.init)
        session.sharp = sharp
        func kept(_ key: String, _ most: Double) -> Double { let v = defaults.double(forKey: key); return v.isFinite ? min(max(v, 0), most) : 0 }
        settledTransparency = kept("transparency", Comfort.clearest)
        transparency = settledTransparency
        // Until 28 December 2026 one curve held for all monitors. It goes over to each of them, and is kept until that is written down.
        if case let old = kept("curve", 1), old > 0 {
            store.bendAll(old)
            (layouts, layout) = (store.layouts, store.selected)
            if (try? store.save()) != nil { defaults.removeObject(forKey: "curve") }
        }
        session.scene.setTransparency(transparency)
        session.scene.enhancesText = enhancesText
        session.scene.rowCorrection = Double(rowCorrection)
        applyComfort()
        session.movesPointer = movesPointer
        session.pose.displayLead = displayLead / 1000
        // Who holds the picture still is no longer a choice.
        defaults.removeObject(forKey: "mode")
        // Written by an earlier version, from the pose of the head. It made monitors swing.
        defaults.removeObject(forKey: "mountPitch")
        session.chosenGlasses = defaults.string(forKey: "chosenGlasses")
        session.refreshGlasses()
        if store.isBlocked { saveProblem = "Your saved layouts cannot be read, so changes will not be saved. The file was left alone." }
        if store.recoveredFrom != nil { saveProblem = "Your saved layouts could not be read. They were set aside and the built-in ones are shown." }
        session.onEnded = { [weak self] in self?.sessionEnded() }
        borrowed = Borrowed(panel)
        recorder = Recorder(self)
        borrowed.onFollow = { [weak self] in self?.session.followsHead = $0; Events.note("the wearer chose", ["mode": $0 ? "Follow" : "their own"]) }
        session.onTick = { [weak self] now in
            guard let self else { return }
            self.borrowed.tick(away: self.session.isAway, at: now)
            self.borrowed.track(self.session.wantsToTrack, self.glassesState)
            self.recorder.look()
            // With Ultrawide or 3D their display goes and comes back. Asked at once, not at the next round, or one flat monitor would stay for five seconds.
            let shown = self.session.glasses.map { [Int($0.id), $0.pixelsWide] }
            if shown != self.shownOn { self.shownOn = shown; if shown != nil { self.control?.lookAgain() } }
        }
        session.onStopping = { [weak self] in self?.bar.close(); self?.borrowed.giveBackComfort(); self?.wayOut.stopping() }
        bar.attach(self)
        // What is being used would move from under the pointer, since both hang on displays themselves.
        session.waitsToArrange = { [bar, menu] in bar.isOpen || menu.isOpen }
        for n in [Notification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: nil) { [weak self] _ in
                guard Thread.isMainThread else { return }
                MainActor.assumeIsolated { if let self, case let can = self.undo?.canUndo ?? false, can != self.canUndo { self.canUndo = can } }
            }
        }
        bar.onOpen = { [weak self] isOpen in
            let escape = HotKeys.Key(code: kVK_Escape, isBare: true)
            if isOpen { self?.hotKeys.add(escape) { [weak self] in self?.bar.close() } } else { self?.hotKeys.remove(escape) }
        }
        session.apply(layout: shown)
        session.clearsWhenLookingAway = clearsWhenLookingAway
        applyCool()
        // It could not be said when it happened: the interface no longer answered.
        if let why = defaults.string(forKey: "endedBecause") {
            defaults.removeObject(forKey: "endedBecause")
            session.say(why)
        }
        nonisolated(unsafe) let notes = defaults
        session.onStuck = {
            notes.set("macOS's display service stopped answering, so Horizon ended itself. Your displays are back as they were.", forKey: "endedBecause")
            notes.synchronize()
            Events.note("ending itself, the main thread is stuck")
            Events.log?.flush()
            // Not `exit`, which would wait for the main thread. macOS and `horizon-guardian` put back what is theirs.
            _exit(1)
        }
    }

    private func applyComfort() { session.scene.comfort = Comfort(white: softensWhite ? 0.6 : 1) }

    private func applyCool() {
        session.runsCool = runsCool
        borrowed.runsCool = runsCool
    }

    // MARK: Layouts

    func selectLayout(_ id: UUID) {
        store.select(id)
        (isEditing, held) = (false, nil)
        layout = store.selected
        keepSelection()
        session.apply(layout: shown)
        if session.isActive { registerHotKeys() }
        save()
    }

    /// For drawings, which do not wait.
    func forgetTidying() { tidying = nil }

    // MARK: What is chosen

    /// Lights its edge in the glasses for a moment, so that nobody has to count.
    func choose(_ slot: Int?) {
        selected = slot
        session.scene.mark(slot.map { [$0] } ?? Set(layout.placements.map(\.slot)))
        bar.touch()
    }

    /// All of them stay all of them; one that is gone gives way to the first.
    private func keepSelection() {
        if let slot = selected, !layout.placements.contains(where: { $0.slot == slot }) { selected = layout.placements.first?.slot }
    }

    /// Those chosen, as they hang.
    var chosen: [Placement] { selected.map { slot in shown.placements.filter { $0.slot == slot } } ?? shown.placements }

    /// While dragging: the picture follows at once, the file is written at the end.
    func update(_ p: Placement) { var l = shown; if let i = l.placements.firstIndex(where: { $0.slot == p.slot }) { l.placements[i] = p; update(l) } }

    /// The same for several, because a monitor that grows pushes the others aside.
    func update(_ l: MonitorLayout) {
        // Where they hang is where the user took hold of them.
        if !isEditing { layout = shown; isEditing = true }
        let before = layout
        for p in l.placements { if let i = layout.placements.firstIndex(where: { $0.slot == p.slot }) { layout.placements[i] = p.clamped() } }
        if layout != before { session.apply(layout: layout, live: true) }
    }

    /// Changes one monitor under a moving slider, and makes room for it.
    func adjust(_ slot: Int, _ change: (inout Placement) -> Void) {
        let start = held ?? shown
        guard var l = Optional(start), let i = l.placements.firstIndex(where: { $0.slot == slot }) else { return }
        held = start
        // A focused monitor hangs in front, where neither its size nor its height shows.
        if session.scene.trackingMode == .around, session.scene.focusedSlot == slot { session.scene.clearFocus() }
        change(&l.placements[i])
        update(l.makingRoom(for: slot))
        bar.touch()
    }

    /// Changes all of them together, under a moving slider.
    func adjustAll(_ change: (MonitorLayout) -> MonitorLayout) {
        let start = held ?? shown
        held = start
        if session.scene.trackingMode == .around { session.scene.clearFocus() }
        update(change(start))
        bar.touch()
    }

    /// Bends one, or all. Only its curve is changed: how far its neighbours make way follows from that (`hung`), so flat again all is as before.
    func setCurve(_ v: Double, _ slot: Int?) { shape(slot) { $0.curve = v } }
    /// The same for how its top is tipped.
    func setLean(_ v: Double, _ slot: Int?) { shape(slot) { $0.lean = v } }

    private func shape(_ slot: Int?, _ change: (inout Placement) -> Void) {
        (isEditing, held) = (false, nil)
        for i in layout.placements.indices where slot == nil || layout.placements[i].slot == slot {
            change(&layout.placements[i])
            layout.placements[i] = layout.placements[i].clamped()
        }
        if session.scene.layout != shown { session.apply(layout: shown, live: true) }
        bar.touch()
    }

    /// Hangs everything neatly, and says so in a word when it already does.
    func tidyUp() {
        let before = shown, tidy = before.tidied(), isTidy = tidy == before
        if !isTidy {
            if session.scene.trackingMode == .around { session.scene.clearFocus() }
            layout.placements = tidy.placements
            changed("Tidy up")
        }
        tidying = isTidy ? .nothing : .done
        AccessibilityNotification.Announcement(isTidy ? "Nothing to tidy" : "Tidied").post()
        bar.touch()
        tidyingEnds?.cancel()
        tidyingEnds = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { self?.tidying = nil }
        }
    }

    func setTransparency(_ v: Double) {
        transparency = min(max(v, 0), Comfort.clearest)
        session.scene.setTransparency(transparency)
        bar.touch()
    }

    /// Saves it, as `commit` does the layout.
    func commitPicture(_ change: String) {
        let before = settledTransparency
        guard before != transparency else { return }
        settledTransparency = transparency
        defaults.set(transparency, forKey: "transparency")
        undo?.registerUndo(withTarget: self) { m in
            MainActor.assumeIsolated {
                m.setTransparency(before)
                m.commitPicture(change)
            }
        }
        undo?.setActionName(change)
        canUndo = undo?.canUndo ?? false
    }

    func commit(_ change: String = "Change monitors") {
        // By its own number: undoing may lead back to a layout that is not shown now.
        let before = store.layouts.first { $0.id == layout.id } ?? store.selected
        (isEditing, held) = (false, nil)
        store.selected = layout
        layouts = store.layouts
        if session.scene.layout != shown { session.apply(layout: shown, live: true) }
        save()
        rememberForUndo(before, change)
    }

    private func rememberForUndo(_ before: MonitorLayout, _ change: String) {
        guard let undo, before != layout else { return }
        undo.registerUndo(withTarget: self) { m in
            MainActor.assumeIsolated {
                // A layout deleted since then stays deleted, and one renamed keeps its new name.
                guard let now = m.layouts.first(where: { $0.id == before.id }) else { return }
                m.layout = before
                m.layout.name = now.name
                m.changed(change)
            }
        }
        undo.setActionName(change)
        canUndo = undo.canUndo
    }

    func saveCopy(named name: String) {
        guard !name.isBlank else { return }
        store.selected = layout
        layout = store.duplicateSelected(name: name)
        layouts = store.layouts
        save()
    }

    func renameLayout(_ id: UUID, to name: String) {
        guard !name.isBlank else { return }
        store.rename(id, to: name)
        layouts = store.layouts
        if layout.id == id { layout.name = store.selected.name }
        save()
    }

    /// Only the user's own; the built-in ones stay.
    func deleteLayout(_ id: UUID) {
        store.delete(id)
        layouts = store.layouts
        selectLayout(store.selectedID)
    }

    /// A built-in layout the user changed, as it came.
    func putLayoutBack() {
        guard let original = MonitorLayout.gallery.first(where: { $0.id == layout.id }) else { return }
        layout = original
        changed("Put layout back")
    }

    /// Also while running: the session makes the real monitor follow.
    func addMonitor() {
        guard let p = layout.next else { return }
        layout.placements.append(p)
        changed("Add monitor")
        choose(p.slot)
    }

    func removeMonitor(_ slot: Int) {
        guard layout.placements.count > 1 else { return }
        layout.placements.removeAll { $0.slot == slot }
        changed("Remove monitor")
    }

    private func changed(_ what: String) {
        keepSelection()
        (isEditing, held) = (false, nil)
        session.apply(layout: shown)
        commit(what)
        // Each monitor has its own.
        if session.isActive { registerHotKeys() }
    }

    private func save() {
        do { try store.save(); saveProblem = nil } catch { saveProblem = "Layouts could not be saved: \(error.localizedDescription)" }
    }

    // MARK: Session

    /// By name, because macOS gives a display a new number when it is plugged in again.
    func chooseGlasses(_ name: String?) {
        defaults.set(name, forKey: "chosenGlasses")
        session.chosenGlasses = name
        session.refreshGlasses()
    }

    func start() {
        isPaused = false
        session.start(layout: shown, mode: .around)
        guard session.isActive else { return }
        recorder.started()
        openWayOut()
        registerHotKeys()
        connectGlasses()
        if let calibration { session.use(calibration) }
        // Before there is a picture, or it would be turned twice at first.
        borrowed.track(session.wantsToTrack, glassesState)
        tellWhoHolds()
        applyButtons()
    }

    func stop() {
        if session.isActive { Events.note("asked to stop") }
        session.stop()
    }

    private func openWayOut() {
        // It holds a real shortcut and kills its parent.
        if isStandIn { return }
        nonisolated(unsafe) let notes = defaults
        wayOut.open(executable: GlassesControl.bundledGuardian, stop: { [weak self] in self?.session.stop() }) {
            notes.set($0, forKey: "endedBecause")
            notes.synchronize()
        }
    }

    /// Marks the moment in the log, for whoever looks into it afterwards.
    func somethingWentWrong() {
        recorder.wentWrong()
        companion.say("Noted", "Horizon wrote down this moment and what led to it.")
    }

    private func sessionEnded() {
        bar.close()
        hotKeys.unregister()
        borrowed.giveAllBack()
        isPaused = false
        Events.note("over")
        wayOut.close()
        // The connection stays, for the glasses' settings.
        control?.giveBackButtons()
        control?.giveBackAll()
    }

    /// Returns once displays, buttons and streams are all as they were.
    func quit() async {
        if session.isActive { await session.stopAndWait() }
        companion.stopAll()
        // Waits for the glasses to take back what is theirs, so not on the main thread.
        if let control { await Task.detached { control.stop() }.value }
        Events.note("quit")
        Events.log?.flush()
    }

    /// From launch to quit: the settings can be changed without a session. Without glasses it only looks for their network link
    /// every few seconds.
    func connectGlasses() {
        guard control == nil else { return }
        // In the order they happened, which separate tasks would not promise.
        let c = GlassesControl(endpoint: controlEndpoint,
                               onState: { [weak self] s in DispatchQueue.main.async { MainActor.assumeIsolated { self?.controlChanged(s) } } },
                               onButton: { [weak self] p in DispatchQueue.main.async { MainActor.assumeIsolated { self?.pressed(p) } } })
        control = c
        panel.connect(c)
        c.start()
    }

    /// Silence says nothing new: they answer again once they are back.
    private func tellWhoHolds() {
        let s = glassesState
        if let holds = s.holdsPicture { session.glassesHold = holds }
        if let size = s.settings[.screenSize], s.isUltrawide != true { session.screenSize = size }
    }

    /// The size in 2D cannot be put back when Horizon ends while the glasses are in Ultrawide. So it is written down, and put back the next
    /// time they are seen in 2D, if they still have what Horizon left.
    private func keepSize(_ s: GlassesControl.State) {
        let key = "owedScreenSize", noted = defaults.object(forKey: key) as? Int
        if let owed = s.owedSize { if owed != noted { defaults.set(owed, forKey: key) }; return }
        guard let noted, s.link == .connected, s.isUltrawide == false, s.is3D != true, s.isSizeFresh, let size = s.settings[.screenSize] else { return }
        // Written down until they have it: asked for once on each connection, since it may be lost with that.
        guard size == 100, noted != 100 else { return defaults.removeObject(forKey: key) }
        if sizeAskedOn != panel.losses { sizeAskedOn = panel.losses; panel.set(.screenSize, to: noted) }
    }
    @ObservationIgnored private var sizeAskedOn = -1
    /// The glasses' display, and how wide it is.
    @ObservationIgnored private var shownOn: [Int]?

    /// The glasses take their buttons back whenever the connection drops, so ask again on each new one.
    private func controlChanged(_ s: GlassesControl.State) {
        let isNew = s.link == .connected && glassesState.link != .connected
        recorder.glasses(s, before: glassesState)
        if glassesState != s { glassesState = s }
        panel.update(s)
        keepSize(s)
        // Only when it is another one: using it starts the prediction of the head over.
        if let c = s.calibration, c != calibration { calibration = c; session.use(c) }
        // Also while the glasses are unplugged, or they would come back in Anchor for a moment.
        if session.isActive, session.phase != .stopping { borrowed.track(session.wantsToTrack, s) }
        tellWhoHolds()
        if isNew { applyButtons() }
    }

    // MARK: Inputs

    func start(at launch: Bool) {
        recorder.begin()
        connectGlasses()
        panel.followSound()
        companion.start(hasMachines: defaults.bool(forKey: "hasMachines"), music: showsMusic)
        applyGestures()
        if usesVoice { Task { if await !companion.enableVoice(true) { usesVoice = false } } }
    }

    func setVoice(_ on: Bool) async {
        usesVoice = await companion.enableVoice(on) && on
        defaults.set(usesVoice, forKey: "voice")
    }

    private func applyGestures() { companion.setGestures(usesGestures, airPods: usesAirPods) }

    static let pressKinds: [(id: String, title: String, button: GlassesButton, kind: ButtonGesture.Kind)] = [
        ("top.short", "Top button", .top, .short), ("top.long", "Top button, held", .top, .long),
        ("bottom.short", "Bottom button", .bottom, .short), ("bottom.long", "Bottom button, held", .bottom, .long),
        ("front.short", "Rocker, front", .frontRocker, .short), ("back.short", "Rocker, back", .backRocker, .short),
    ]

    func setButton(_ id: String, _ action: HorizonAction) {
        buttonActions[id] = action
        defaults.set(buttonActions.mapValues(\.rawValue), forKey: "buttonActions")
    }

    /// Without a session the buttons do what they always do.
    private func applyButtons() { usesButtons && session.isActive && session.glasses != nil ? control?.takeOverButtons() : control?.giveBackButtons() }

    private func pressed(_ press: ButtonGesture) {
        guard session.isActive else { return }
        Events.note("glasses button", ["button": .init(press.button)])
        if let id = Self.pressKinds.first(where: { $0.button == press.button && $0.kind == press.kind })?.id { run(buttonActions[id] ?? .none) }
    }

    func run(_ action: HorizonAction) {
        if action != .none { Events.note("action", ["is": .init(action)]) }
        switch action {
        case .none: break
        case .recenter: session.recenter()
        case .pause: if session.isActive { isPaused.toggle() }
        case .focus: session.toggleFocus()
        case .nextMonitor: session.focusNext()
        case .bar: toggleBar()
        case .glance: companion.glance()
        case .quiet: companion.setQuiet(!companion.isQuiet)
        case .talk: companion.talk()
        case .playPause: companion.perform(.playPause)
        case .nextTrack: companion.perform(.next)
        }
    }

    /// On the monitor under the pointer, else the one in focus or looked at.
    func toggleBar() {
        if bar.isOpen { return bar.close() }
        guard session.phase == .running, !isPaused else { return }
        let slots = layout.placements.map(\.slot)
        if let slot = [session.slotUnderPointer(), session.scene.focusedSlot, session.scene.gazedSlot(), selected].compactMap({ $0 }).first(where: slots.contains) { selected = slot; bar.show(on: slot) }
    }

    static let standardLead = 12.0
    static func leadInWords(_ ms: Double) -> String {
        let steps = Int(((ms - standardLead) / 3).rounded())
        return steps == 0 ? "standard" : "\(abs(steps)) \(abs(steps) == 1 ? "step" : "steps") \(steps > 0 ? "more" : "less")"
    }

    private func changeLead(by step: Double) {
        displayLead = min(max(displayLead + step, 0), 48)
        companion.say("Look-ahead: \(Self.leadInWords(displayLead))", "More if monitors trail behind your head, less if they run ahead.")
    }

    /// Only held while a session runs, so Horizon takes nothing from other apps the rest of the time.
    private func registerHotKeys() {
        let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4]
        var keys: [HotKeys.Key: () -> Void] = [
            .init(code: kVK_Escape): { [weak self] in self?.stop() },
            .init(code: kVK_ANSI_R): { [weak self] in self?.run(.recenter) },
            .init(code: kVK_ANSI_R, shift: true): { [weak self] in self?.session.recenter(level: true) },
            .init(code: kVK_ANSI_F): { [weak self] in self?.run(.focus) },
            .init(code: kVK_Tab): { [weak self] in self?.run(.nextMonitor) },
            .init(code: kVK_ANSI_B): { [weak self] in self?.run(.bar) },
            .init(code: kVK_ANSI_G): { [weak self] in self?.run(.glance) },
            .init(code: kVK_ANSI_H): { [weak self] in self?.run(.pause) },
            .init(code: kVK_ANSI_E): { [weak self] in self?.enhancesText.toggle() },
            .init(code: kVK_ANSI_Minus): { [weak self] in self?.changeLead(by: -3) },
            .init(code: kVK_ANSI_Equal): { [weak self] in self?.changeLead(by: 3) },
            .init(code: kVK_ANSI_P): { [weak self] in if let s = self?.session, let slot = s.scene.gazedSlot() { s.movePointer(to: slot) } },
            .init(code: kVK_ANSI_W): { [weak self] in self?.somethingWentWrong() },
            .init(code: kVK_ANSI_0, shift: true): { [weak self] in self?.session.moveFrontWindow(to: nil) },
        ]
        if usesVoice { keys[.init(code: kVK_ANSI_V)] = { [weak self] in self?.run(.talk) } }
        for p in layout.placements {
            keys[.init(code: digits[p.slot])] = { [weak self] in self?.session.focus(p.slot, toggles: true) }
            keys[.init(code: digits[p.slot], shift: true)] = { [weak self] in self?.session.moveFrontWindow(to: p.slot) }
        }
        if bar.isOpen { keys[.init(code: kVK_Escape, isBare: true)] = { [weak self] in self?.bar.close() } }
        hotKeys.register(keys)
        refusedShortcuts = hotKeys.refused.count
    }
}
