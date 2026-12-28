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
    /// The glasses' own chip holds one full-size monitor. Glasses in Anchor mode.
    case steady
}

/// Everything a frame needs, shared between the main thread and the render threads.
final class SceneState: @unchecked Sendable {
    let pose: PoseStore
    private let lock = NSLock()
    private var scene: SpatialScene
    private var forecast = HeadForecast()
    private var mode = TrackingMode.around
    private var steadySlot = 0
    private var enhances = true
    private var live = false
    private var placing = false
    private var rehearsalHead = (yaw: 0.0, pitch: 0.0)
    private var note: (from: CFTimeInterval, until: CFTimeInterval)?

    init(layout: MonitorLayout, pose: PoseStore) {
        scene = SpatialScene(layout: layout, optics: .xreal1S)
        self.pose = pose
    }

    var layout: MonitorLayout {
        get { lock.withLock { scene.layout } }
        set {
            lock.withLock {
                scene.layout = newValue
                if !newValue.placements.contains(where: { $0.slot == steadySlot }) { steadySlot = newValue.placements.first?.slot ?? 0 }
            }
        }
    }
    var trackingMode: TrackingMode {
        get { lock.withLock { mode } }
        set { lock.withLock { mode = newValue; scene.clearFocus(at: CACurrentMediaTime()) } }
    }
    /// Not used in steady mode, which already shows the monitor pixel for pixel.
    var enhancesText: Bool {
        get { lock.withLock { enhances } }
        set { lock.withLock { enhances = newValue } }
    }
    /// True once real head motion drives the view.
    var usesGlassesMotion: Bool {
        get { lock.withLock { live } }
        set { lock.withLock { live = newValue } }
    }
    var currentSteadySlot: Int { lock.withLock { steadySlot } }
    var focusedSlot: Int? { lock.withLock { mode == .steady ? steadySlot : scene.focusedSlot } }
    var optics: Optics {
        get { lock.withLock { scene.optics } }
        set { lock.withLock { scene.optics = newValue } }
    }

    /// While true the monitors stay in front of the head, so the wearer can choose where they will hang.
    var isPlacing: Bool {
        get { lock.withLock { placing } }
        set { lock.withLock { placing = newValue; if newValue { scene.place(yaw: 0, pitch: 0) } } }
    }

    /// Hangs the monitors where the head looks, or with `level` straight ahead at the height of the horizon.
    func place(level: Bool = false) {
        pose.recenter()
        let pitch = level ? 0 : Angles.yawPitch(of: pose.orientation(at: CACurrentMediaTime())).pitch
        lock.withLock {
            placing = false
            scene.place(yaw: 0, pitch: pitch)
        }
    }

    /// The head as the layout counts it, for the map.
    func headInLayout(at time: CFTimeInterval) -> (yaw: Double, pitch: Double) {
        let q = Angles.yawPitch(of: head(at: time))
        return lock.withLock { (Angles.wrap(q.yaw - scene.origin.yaw), q.pitch - scene.origin.pitch) }
    }

    func turnRehearsal(yaw: Double, pitch: Double) {
        lock.withLock { rehearsalHead = (Angles.wrap(yaw), min(max(pitch, -60), 60)) }
    }
    var rehearsal: (yaw: Double, pitch: Double) { lock.withLock { rehearsalHead } }

    func head(at time: CFTimeInterval) -> simd_quatd {
        let (live, placing, r) = lock.withLock { (self.live, self.placing, rehearsalHead) }
        if live, placing { return simd_quatd(ix: 0, iy: 0, iz: 0, r: 1) }
        return live ? pose.orientation(at: time) : Angles.orientation(yawDegrees: r.yaw, pitchDegrees: r.pitch)
    }

    func focus(_ slot: Int) {
        let now = CACurrentMediaTime(), h = head(at: now)
        lock.withLock {
            guard scene.layout.placements.contains(where: { $0.slot == slot }) else { return }
            if mode == .steady { steadySlot = slot } else { scene.setFocus(slot, head: h, at: now) }
        }
    }

    func clearFocus() { lock.withLock { scene.clearFocus(at: CACurrentMediaTime()) } }

    func gazedSlot() -> Int? {
        let now = CACurrentMediaTime(), h = head(at: now)
        return lock.withLock { mode == .steady ? steadySlot : scene.gazedSlot(head: h, at: now) }
    }

    func showNote(for seconds: Double) {
        let now = CACurrentMediaTime()
        lock.withLock { note = (now, now + seconds) }
    }
    func hideNote() { lock.withLock { if let n = note { note = (n.from, min(n.until, CACurrentMediaTime() + 0.25)) } } }

    /// Runs on a render thread. `time` is when the frame will be seen.
    func frame(at time: CFTimeInterval) -> FrameInput {
        let h = head(at: time)
        return lock.withLock {
            var opacity = 0.0, fading = false
            if let n = note {
                if time >= n.until { note = nil } else {
                    opacity = min(1, max(0, (time - n.from) / 0.25), (n.until - time) / 0.25)
                    fading = opacity < 1
                }
            }
            if mode == .steady {
                return FrameInput(panels: scene.steadyPanel(steadySlot), head: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), optics: scene.optics,
                                  highlighted: nil, animating: fading, noteOpacity: opacity)
            }
            let highlighted = scene.focusedSlot == nil ? scene.gazedSlot(head: h, at: time) : nil
            return FrameInput(panels: scene.panels(at: time), head: h, optics: scene.optics, highlighted: highlighted,
                              animating: fading || scene.isAnimating(at: time), noteOpacity: opacity, enhance: enhances ? 1 : 0)
        }
    }

    /// Which way to turn when no monitor is in view, else nil.
    func wayToNearest(at now: CFTimeInterval) -> String? {
        let h = head(at: now)
        return lock.withLock {
            let panels = scene.panels(at: now)
            guard !panels.contains(where: { SpatialScene.visibility(of: $0, head: h, optics: scene.optics) == .visible }) else { return nil }
            let directions = panels.map { h.inverse.act($0.orientation.act(SIMD3(0, 0, -1))) }
            guard let d = directions.min(by: { $0.z < $1.z }) else { return nil }
            return abs(d.x) > abs(d.y) ? (d.x > 0 ? "right" : "left") : (d.y > 0 ? "up" : "down")
        }
    }

    /// For capture: also counts what the head is about to reach. Call it regularly, about every 8 ms.
    func visibility() -> [Int: Visibility] {
        let now = CACurrentMediaTime(), h = head(at: now), velocity = usesGlassesMotion ? pose.angularVelocity : .zero
        return lock.withLock {
            if mode == .steady {
                return Dictionary(uniqueKeysWithValues: scene.layout.placements.map { ($0.slot, $0.slot == steadySlot ? .visible : .hidden) })
            }
            return scene.visibility(head: h, forecast: forecast.poses(head: h, velocity: velocity, at: now), at: now)
        }
    }
}
