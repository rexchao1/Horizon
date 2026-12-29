import Foundation
import HorizonCore
import HorizonRender
import HorizonSystem
import QuartzCore
import simd

/// Who keeps the picture still when the head moves.
enum TrackingMode: String, CaseIterable {
    /// Horizon places all four monitors around you. Glasses in Follow mode.
    case around
    /// The glasses' own chip holds the picture: one full-size monitor, or two in Ultrawide. Glasses in Anchor mode.
    case steady
}

/// Everything a frame needs, shared between the main thread and the render threads.
final class SceneState: @unchecked Sendable {
    /// Why the glasses show nothing. They are clear again when no reason is left.
    enum Dark: Hashable { case closed, stopping, paused, away, changing }

    let pose: PoseStore
    /// Taken before the pose's own, never the other way round.
    private let lock = NSLock()
    private var scene: SpatialScene
    private var forecast = HeadForecast()
    private var chosenMode = TrackingMode.around
    /// In Ultrawide the chip always tracks, so Horizon must not.
    private var mode: TrackingMode { wide == nil ? chosenMode : .steady }
    private var wide: Optics?
    private var pair: [Int] = []
    private var steadySlot = 0
    private var enhances = true
    private var ease = Comfort()
    private var clearing = Glide(0)
    private var rows = 0.0
    /// How long the glasses take from the first row to the last: a refresh at 120 Hz without its pause. Not measured.
    private static let scanTime = 0.008
    private var live = false
    private var placing = false
    private var rehearsalHead = (yaw: 0.0, pitch: 0.0)
    private var note: (from: CFTimeInterval, until: CFTimeInterval)?
    private var dark: Set<Dark> = []
    private var veil = Glide(1), noteVeil = Glide(1)
    /// The edge light of each monitor that has or had one.
    private var glows: [Int: Glide] = [:]
    /// Lit brightly for a moment, because someone chose them elsewhere.
    private var marked: (slots: Set<Int>, until: CFTimeInterval)?
    /// Takes the head's lean out when the monitors are let go in front of it, and gives it back slowly.
    private var lean = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), leaning = Glide(1)
    /// What the glasses' own chip held before, while the next is dissolving over it.
    private var stage: [PanelState] = [], staging = Glide(1)

    init(layout: MonitorLayout, pose: PoseStore) {
        scene = SpatialScene(layout: layout, optics: .xreal1S)
        self.pose = pose
    }

    var layout: MonitorLayout { lock.withLock { scene.layout } }

    /// `havePictures`: monitors that are new here have one already, as in the rehearsal.
    func show(_ layout: MonitorLayout, _ change: SpatialScene.Change, havePictures: Bool) {
        let now = CACurrentMediaTime()
        lock.withLock {
            let before = heldPanels(at: now)
            scene.show(layout, change, havePictures: havePictures, at: now)
            chooseHeld(from: before, at: now)
        }
    }
    /// For a new session.
    func begin(_ layout: MonitorLayout, havePictures: Bool) {
        lock.withLock {
            scene.begin(layout, havePictures: havePictures)
            stage = []
            chooseHeld(from: [], at: 0)
        }
    }
    /// The picture under this key is ready to be shown as that monitor's.
    func show(picture: Int, of slot: Int) { lock.withLock { scene.show(picture: picture, of: slot, at: CACurrentMediaTime()) } }
    var waiting: Set<Int> { lock.withLock { scene.waiting } }
    func freePictureKey(_ slot: Int) -> Int { lock.withLock { scene.freePictureKey(slot) } }
    func forgetPicture(of slot: Int) { lock.withLock { scene.forgetPicture(of: slot, at: CACurrentMediaTime()) } }
    var isAnimating: Bool { lock.withLock { let now = CACurrentMediaTime(); return veil.isMoving(at: now) || clearing.isMoving(at: now) || staging.isMoving(at: now) || scene.isAnimating(at: now) } }
    /// Pictures nobody looks at any more.
    func finishedPictures() -> [Int] { lock.withLock { staging.isMoving(at: CACurrentMediaTime()) ? [] : scene.finished(at: CACurrentMediaTime()) } }

    // MARK: Darkness

    /// Fades to black for a reason, or back when it was the last one.
    func setDark(_ reason: Dark, _ on: Bool, over seconds: Double) {
        let now = CACurrentMediaTime()
        lock.withLock {
            guard on != dark.contains(reason) else { return }
            if on { dark.insert(reason) } else { dark.remove(reason) }
            veil.go(to: dark.isEmpty ? 1 : 0, at: now, over: seconds)
            // A note may be read while looking at the Mac.
            noteVeil.go(to: dark.subtracting([.away]).isEmpty ? 1 : 0, at: now, over: seconds)
        }
    }
    func isDark(for reason: Dark) -> Bool { lock.withLock { dark.contains(reason) } }
    var isBlack: Bool { lock.withLock { let now = CACurrentMediaTime(); return veil.value(at: now) == 0 && noteVeil.value(at: now) == 0 } }

    // MARK: Who holds the picture

    var trackingMode: TrackingMode {
        get { lock.withLock { mode } }
        set { lock.withLock { chosenMode = newValue; stage = []; scene.clearFocus(at: CACurrentMediaTime()) } }
    }
    /// The glasses' ultrawide picture while they have one.
    var canvas: Optics? {
        get { lock.withLock { wide } }
        set { lock.withLock { wide = newValue; stage = []; if newValue != nil { placing = false }; pair = scene.pair(with: steadySlot) } }
    }

    private func heldPanels(at time: Double) -> [PanelState] {
        guard mode == .steady else { return [] }
        return wide.map { scene.widePanels(pair, canvas: $0, at: time) } ?? scene.steadyPanel(steadySlot, at: time)
    }

    /// After the layout or the wish changed. What was held dissolves into what is held now.
    private func chooseHeld(from before: [PanelState], wanted: Int? = nil, at time: Double) {
        let (oldSlot, oldPair) = (steadySlot, pair)
        if let wanted { steadySlot = wanted }
        if !scene.layout.placements.contains(where: { $0.slot == steadySlot }) { steadySlot = scene.layout.placements.first?.slot ?? 0 }
        pair = scene.pair(with: steadySlot, shown: pair)
        guard mode == .steady, !before.isEmpty, wide == nil ? steadySlot != oldSlot : pair != oldPair else { return }
        stage = before
        staging.restart(from: 0, to: 1, at: time, over: SpatialScene.transition)
    }

    /// Not used for one steady monitor, which is already shown pixel for pixel.
    var comfort: Comfort {
        get { lock.withLock { ease } }
        set { lock.withLock { ease = newValue } }
    }
    /// See `Comfort.transparency`.
    func setTransparency(_ v: Double) { lock.withLock { clearing.follow(v, at: CACurrentMediaTime()) } }
    /// See `ScanOut.strength`.
    var rowCorrection: Double {
        get { lock.withLock { rows } }
        set { lock.withLock { rows = newValue } }
    }
    var enhancesText: Bool {
        get { lock.withLock { enhances } }
        set { lock.withLock { enhances = newValue } }
    }
    /// True once real head motion drives the view.
    var usesGlassesMotion: Bool {
        get { lock.withLock { live } }
        set { lock.withLock { live = newValue } }
    }
    /// Frames are drawn for the measured head, so they can be judged against it.
    var drawsWithHead: Bool { lock.withLock { live && !placing && mode == .around && !leaning.isMoving(at: CACurrentMediaTime()) } }
    var currentSteadySlot: Int { lock.withLock { steadySlot } }
    var focusedSlot: Int? { lock.withLock { mode == .steady ? steadySlot : scene.focusedSlot } }
    var optics: Optics {
        get { lock.withLock { scene.optics } }
        set { lock.withLock { scene.optics = newValue } }
    }

    // MARK: Where it hangs

    /// While true the monitors stay in front of the head, so the wearer can choose where they will hang.
    var isPlacing: Bool {
        get { lock.withLock { placing } }
        set { lock.withLock { placing = newValue; if newValue { scene.place(yaw: 0, pitch: 0) } } }
    }

    /// Hangs the monitors where the head looks, or with `level` straight ahead at the height of the horizon.
    func place(level: Bool = false) {
        let now = CACurrentMediaTime()
        lock.withLock {
            // The head and the layout change together, so no frame is drawn with one old and one new.
            let h = pose.orientation(at: now), look = Angles.yawPitch(of: h)
            if placing {
                placing = false
                scene.place(yaw: look.yaw, pitch: look.pitch)
                lean = h.inverse * Angles.orientation(yawDegrees: look.yaw, pitchDegrees: look.pitch)
                leaning.restart(from: 0, to: 1, at: now, over: 0.35)
                if !level { return }
            }
            scene.place(yaw: look.yaw, pitch: level ? 0 : look.pitch, at: now, over: veil.value(at: now) == 0 ? 0 : 0.35)
        }
    }

    /// The head as the layout counts it, for the map.
    func headInLayout(at time: CFTimeInterval) -> (yaw: Double, pitch: Double) {
        let q = Angles.yawPitch(of: head(at: time))
        return lock.withLock { (Angles.wrap(q.yaw - scene.origin.yaw), q.pitch - scene.origin.pitch) }
    }

    /// The monitors as directions in the world, or nil while the glasses' chip holds them somewhere only it knows.
    var directions: [LookAway.Monitor]? { lock.withLock { mode == .steady ? nil : scene.directions } }

    func turnRehearsal(yaw: Double, pitch: Double) {
        lock.withLock { rehearsalHead = (Angles.wrap(yaw), min(max(pitch, -60), 60)) }
    }
    var rehearsal: (yaw: Double, pitch: Double) { lock.withLock { rehearsalHead } }

    func head(at time: CFTimeInterval) -> simd_quatd { lock.withLock { lockedHead(at: time) } }

    private func lockedHead(at time: CFTimeInterval) -> simd_quatd {
        if live, placing { return simd_quatd(ix: 0, iy: 0, iz: 0, r: 1) }
        guard live else { return Angles.orientation(yawDegrees: rehearsalHead.yaw, pitchDegrees: rehearsalHead.pitch) }
        let h = pose.orientation(at: time), k = leaning.value(at: time)
        return k >= 1 ? h : h * simd_slerp(lean, simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), k)
    }

    func focus(_ slot: Int) {
        let now = CACurrentMediaTime()
        lock.withLock {
            guard scene.layout.placements.contains(where: { $0.slot == slot }) else { return }
            if mode == .steady { chooseHeld(from: heldPanels(at: now), wanted: slot, at: now) } else { scene.setFocus(slot, head: lockedHead(at: now), at: now) }
        }
    }

    func mark(_ slots: Set<Int>) { lock.withLock { marked = (slots, CACurrentMediaTime() + 1.2) } }

    func clearFocus() { lock.withLock { scene.clearFocus(at: CACurrentMediaTime()) } }

    func gazedSlot() -> Int? {
        let now = CACurrentMediaTime()
        return lock.withLock { mode == .steady ? steadySlot : scene.gazedSlot(head: lockedHead(at: now), at: now) }
    }

    func showNote(for seconds: Double) {
        let now = CACurrentMediaTime()
        lock.withLock { note = (now, now + seconds) }
    }
    func hideNote() { lock.withLock { if let n = note { note = (n.from, min(n.until, CACurrentMediaTime() + 0.25)) } } }

    /// Runs on a render thread. `time` is when the frame will be seen.
    func frame(at time: CFTimeInterval) -> FrameInput {
        lock.withLock {
            var opacity = 0.0, fading = false
            if let n = note {
                if time >= n.until { note = nil } else {
                    opacity = min(1, max(0, (time - n.from) / 0.25), (n.until - time) / 0.25)
                    fading = opacity < 1
                }
            }
            let light = veil.value(at: time), still = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
            opacity *= noteVeil.value(at: time)
            // Always the same, so that nothing is drawn while the head moves in the dark.
            if light == 0 { return FrameInput(panels: [], head: still, optics: wide ?? scene.optics, highlighted: nil, animating: opacity > 0 && fading, noteOpacity: opacity) }
            var ease = ease
            ease.transparency = clearing.value(at: time)
            fading = fading || clearing.isMoving(at: time) || veil.isMoving(at: time) || scene.isAnimating(at: time)
            func finish(_ panels: [PanelState]) -> [PanelState] {
                panels.map { var p = $0; p.slot = p.picture ?? p.slot; p.opacity *= light; return p }
            }
            if mode == .steady {
                var panels = heldPanels(at: time)
                if staging.isMoving(at: time) {
                    let k = staging.value(at: time)
                    panels = stage + panels.map { var p = $0; p.opacity *= k; return p }
                    fading = true
                }
                var input = FrameInput(panels: finish(panels), head: still, optics: wide ?? scene.optics, highlighted: nil, animating: fading, noteOpacity: opacity, enhance: wide != nil && enhances ? 1 : 0)
                input.comfort = ease
                return input
            }
            let h = lockedHead(at: time), panels = scene.panels(at: time)
            let gazed = scene.focusedSlot == nil ? scene.gazedSlot(head: h, at: time) : nil
            if let gazed, glows[gazed] == nil { glows[gazed] = Glide(glows.isEmpty ? 1 : 0) }
            if let m = marked, time >= m.until { marked = nil }
            let lights = marked?.slots ?? []
            for slot in lights where glows[slot] == nil { glows[slot] = Glide(0) }
            // Many times the light of the one looked at, which is faint because it is always there.
            for slot in glows.keys { glows[slot]!.go(to: lights.contains(slot) ? 10 : slot == gazed ? 1 : 0, at: time, over: 0.2) }
            let lit = panels.map { var p = $0; p.glow = glows[p.slot]?.value(at: time) ?? 0; return p }
            var input = FrameInput(panels: finish(lit), head: h, optics: scene.optics, highlighted: nil,
                              animating: fading, noteOpacity: opacity, enhance: enhances ? 1 : 0)
            input.comfort = ease
            if live, !placing { input.headAt = { [weak self] in self?.head(at: $0) ?? h } }
            if live, rows != 0 {
                input.rows = (lockedHead(at: time - Self.scanTime / 2), ScanOut(headAtLastRow: lockedHead(at: time + Self.scanTime / 2), strength: rows))
            }
            return input
        }
    }

    /// Which way to turn when no monitor is in view, else nil.
    func wayToNearest(at now: CFTimeInterval) -> String? {
        lock.withLock {
            let panels = scene.panels(at: now), h = lockedHead(at: now)
            guard !panels.isEmpty, !panels.contains(where: { SpatialScene.visibility(of: $0, head: h, optics: scene.optics) == .visible }) else { return nil }
            let directions = panels.map { h.inverse.act($0.orientation.act(SIMD3(0, 0, -1))) }
            guard let d = directions.min(by: { $0.z < $1.z }) else { return nil }
            return abs(d.x) > abs(d.y) ? (d.x > 0 ? "right" : "left") : (d.y > 0 ? "up" : "down")
        }
    }

    /// For capture: also counts what the head is about to reach. Call it regularly, about every 8 ms.
    func visibility() -> [Int: Visibility] {
        let now = CACurrentMediaTime()
        return lock.withLock {
            let slots = scene.layout.placements.map(\.slot)
            if dark.contains(.paused), veil.value(at: now) == 0 { return Dictionary(uniqueKeysWithValues: slots.map { ($0, .asleep) }) }
            var result: [Int: Visibility]
            if mode == .steady {
                let shown = wide == nil ? [steadySlot] : pair
                result = Dictionary(uniqueKeysWithValues: slots.map { ($0, shown.contains($0) ? .visible : .hidden) })
            } else {
                let h = lockedHead(at: now)
                result = scene.visibility(head: h, forecast: forecast.poses(head: h, velocity: live ? pose.angularVelocity : .zero, at: now), at: now)
            }
            // Its first picture must not wait for a slow stream.
            for slot in scene.waiting { result[slot] = .visible }
            return result
        }
    }
}
