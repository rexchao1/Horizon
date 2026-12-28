import Foundation
import simd

/// A monitor as it should be drawn right now.
public struct PanelState: Equatable, Sendable {
    public var slot: Int
    public var orientation: simd_quatd
    public var distance: Double
    public var width: Double
    public var brightness: Double
    /// Metres to the right within the monitor's own plane.
    public var aside = 0.0
    public var aspect = Slots.aspect
    /// 0 lets everything behind it through.
    public var opacity = 1.0
    public var height: Double { width / aspect }

    /// Panel space (unit square centred on zero) to world.
    public var model: simd_double4x4 {
        let scale = simd_double4x4(diagonal: SIMD4(width, height, 1, 1))
        var translate = matrix_identity_double4x4
        translate.columns.3 = SIMD4(aside, 0, -distance, 1)
        return simd_double4x4(orientation) * translate * scale
    }

    public var corners: [SIMD3<Double>] {
        [(-0.5, -0.5), (0.5, -0.5), (-0.5, 0.5), (0.5, 0.5)].map { x, y in
            let p = model * SIMD4(x, y, 0, 1)
            return SIMD3(p.x, p.y, p.z)
        }
    }
}

public enum Visibility: Int, Comparable, Sendable {
    /// Far outside the view: capture is stopped down to a trickle.
    case hidden
    /// Just outside the view, or about to enter it.
    case near
    case visible
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Where the head will be while a stream is being raised, from its speed and how that is changing.
/// Speed alone is too late: neighbours are about 2.4° outside the view, reached 60 ms into a fast glance.
public struct HeadForecast: Sendable {
    public struct Pose: Sendable {
        public var head: simd_quatd
        public var ahead: TimeInterval
    }

    /// Raising a stream took 59 to 109 ms (docs/status.md); the rest is margin.
    public var lead: TimeInterval = 0.16
    private var acceleration = SIMD3<Double>.zero
    private var last: (velocity: SIMD3<Double>, time: TimeInterval)?

    public init() {}

    /// `velocity` in rad/s about the head's own axes. Call it regularly, about every 8 ms.
    public mutating func poses(head: simd_quatd, velocity: SIMD3<Double>, at time: TimeInterval) -> [Pose] {
        if let last, time > last.time, time - last.time < 0.05 {
            // Smoothed over about two calls, or the sensor's noise alone would reach a neighbour now and then.
            let dt = time - last.time
            acceleration += ((velocity - last.velocity) / dt - acceleration) * min(1, dt / 0.016)
        } else { acceleration = .zero }
        last = (velocity, time)
        // Steps small enough that no monitor is jumped over on the way.
        return (1...4).map { i in
            let t = lead * Double(i) / 4
            let turn = velocity * t + acceleration * t * t / 2, angle = simd_length(turn)
            guard angle > 1e-6 else { return Pose(head: head, ahead: t) }
            return Pose(head: head * simd_quatd(angle: min(angle, .pi / 2), axis: turn / angle), ahead: t)
        }
    }
}

/// Focus brings one monitor to where the wearer is looking at pixel-exact size.
/// The layout itself is never modified.
public struct SpatialScene: Sendable {
    public var layout: MonitorLayout
    public var optics: Optics
    public static let transition: TimeInterval = 0.18
    /// Where the layout's own zero hangs in the world: set by recentring, in degrees.
    public private(set) var origin = (yaw: 0.0, pitch: 0.0)

    private struct Focus: Sendable {
        var slot: Int
        var orientation: simd_quatd
        var began: TimeInterval
        var ended: TimeInterval?
        var amountAtEnd: Double = 1
    }
    private var focus: Focus?

    public init(layout: MonitorLayout, optics: Optics) {
        self.layout = layout
        self.optics = optics
    }

    /// Hangs the layout so that its middle is where the wearer looks. Each monitor is lifted by itself and stays
    /// level with the room. A single monitor is its own middle, wherever it stands in the layout.
    public mutating func place(yaw: Double, pitch: Double) {
        let middle = layout.placements.count == 1 ? layout.placements[0] : nil
        origin = (yaw - (middle?.yaw ?? 0), min(max(pitch, -50), 50) - (middle?.pitch ?? 0))
    }

    public var focusedSlot: Int? { focus?.ended == nil ? focus?.slot : nil }

    /// Roll is dropped on purpose: a focused monitor is always level.
    public mutating func setFocus(_ slot: Int, head: simd_quatd, at time: TimeInterval) {
        guard layout.placements.contains(where: { $0.slot == slot }) else { return }
        let look = Angles.yawPitch(of: head)
        focus = Focus(slot: slot, orientation: Angles.orientation(yawDegrees: look.yaw, pitchDegrees: look.pitch), began: time)
    }

    public mutating func clearFocus(at time: TimeInterval) {
        guard var f = focus, f.ended == nil else { return }
        f.amountAtEnd = amount(f, at: time)
        f.ended = time
        focus = f
    }

    public func isAnimating(at time: TimeInterval) -> Bool {
        guard let focus else { return false }
        return time - (focus.ended ?? focus.began) < Self.transition
    }

    private func amount(_ f: Focus, at time: TimeInterval) -> Double {
        func ease(_ x: Double) -> Double { let t = min(max(x, 0), 1); return 1 - pow(1 - t, 3) }
        if let ended = f.ended { return f.amountAtEnd * (1 - ease((time - ended) / Self.transition)) }
        return ease((time - f.began) / Self.transition)
    }

    /// Back to front, so the focused monitor covers the others.
    public func panels(at time: TimeInterval) -> [PanelState] {
        let k = focus.map { amount($0, at: time) } ?? 0
        var result: [PanelState] = []
        for p in layout.placements {
            var state = PanelState(slot: p.slot, orientation: Angles.orientation(yawDegrees: p.yaw + origin.yaw, pitchDegrees: p.pitch + origin.pitch),
                                   distance: p.distance, width: p.width, brightness: 1, aspect: p.shape.aspect)
            if let focus, k > 0 {
                if p.slot == focus.slot {
                    let exact = optics.fillingWidth(distance: p.distance) * p.shape.aspect / Slots.aspect
                    state.orientation = simd_slerp(state.orientation, focus.orientation, k)
                    state.width += (exact - state.width) * k
                } else {
                    state.brightness = 1 - 0.8 * k
                }
            }
            result.append(state)
        }
        return result.sorted { a, b in
            if a.slot == focus?.slot { return false }
            if b.slot == focus?.slot { return true }
            return a.distance > b.distance
        }
    }

    /// One monitor filling the view, fixed to the head: for when the glasses' own chip holds the picture.
    public func steadyPanel(_ slot: Int) -> [PanelState] {
        guard let p = layout.placements.first(where: { $0.slot == slot }) else { return [] }
        return [PanelState(slot: slot, orientation: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), distance: 1, width: optics.fillingWidth(distance: 1), brightness: 1, aspect: p.shape.aspect)]
    }

    /// The two monitors to show on the glasses' ultrawide picture: `slot` and its closest neighbour, left one first.
    /// Those already shown stay when `slot` is one of them, so that work between two monitors moves nothing.
    public func pair(with slot: Int, shown: [Int] = []) -> [Int] {
        let placed = layout.placements
        guard let p = placed.first(where: { $0.slot == slot }) else { return [] }
        // An ultrawide monitor fills that picture by itself.
        if p.shape == .ultrawide { return [slot] }
        let all = placed.filter { $0.shape == .normal }
        if shown.count == min(2, all.count), shown.contains(slot), shown.allSatisfy({ s in all.contains { $0.slot == s } }) { return shown }
        // Beside before above, and of two equally close the one nearer the middle.
        func cost(_ q: Placement) -> Double { abs(q.yaw - p.yaw) + 3 * abs(q.pitch - p.pitch) + abs(q.yaw) / 1000 }
        let other = all.filter { $0.slot != slot }.min { cost($0) < cost($1) }
        return ([p] + (other.map { [$0] } ?? [])).sorted { ($0.yaw, $0.slot) < ($1.yaw, $1.slot) }.map(\.slot)
    }

    /// Those monitors side by side, as large as the picture allows: 90% on 3840 × 1080. For when the chip holds it.
    public static func widePanels(_ slots: [Int], canvas: Optics, shape: Shape = .normal) -> [PanelState] {
        let perPixel = 1 / canvas.focal.x, gap = 24.0
        let wide = shape == .ultrawide ? min(Double(canvas.pixelsHigh) * shape.aspect, Double(canvas.pixelsWide)) : min(Double(canvas.pixelsHigh) * Slots.aspect, (Double(canvas.pixelsWide) - gap) / 2)
        return slots.enumerated().map { i, slot in
            var p = PanelState(slot: slot, orientation: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), distance: 1, width: wide * perPixel, brightness: 1, aspect: shape.aspect)
            p.aside = (Double(i) - Double(slots.count - 1) / 2) * (wide + gap) * perPixel
            return p
        }
    }

    /// The monitor under the centre of view.
    public func gazedSlot(head: simd_quatd, at time: TimeInterval) -> Int? {
        let ray = head.act(SIMD3(0, 0, -1))
        for panel in panels(at: time).reversed() {
            let local = panel.orientation.inverse.act(ray)
            guard local.z < 0 else { continue }
            let hit = local * (panel.distance / -local.z)
            if abs(hit.x) <= panel.width / 2, abs(hit.y) <= panel.height / 2 { return panel.slot }
        }
        return nil
    }

    /// What capture should prepare for: a monitor the head is about to reach already counts as visible.
    /// `standby` widens the view for a still head too, in tangents: 0.06 keeps the direct neighbours at full rate
    /// all the time, the only way to have them fresh in a fast glance from rest. See docs/status.md for the price.
    public func visibility(head: simd_quatd, forecast: [HeadForecast.Pose], at time: TimeInterval, standby: Double = 0) -> [Int: Visibility] {
        var result = Dictionary(uniqueKeysWithValues: panels(at: time).map { ($0.slot, Self.visibility(of: $0, head: head, optics: optics, margin: standby)) })
        for pose in forecast {
            for panel in panels(at: time + pose.ahead) where result[panel.slot] != .visible {
                if Self.visibility(of: panel, head: pose.head, optics: optics) == .visible { result[panel.slot] = .visible }
            }
        }
        return result
    }

    /// Conservative: it may call a hidden monitor visible, never the reverse.
    public static func visibility(of panel: PanelState, head: simd_quatd, optics: Optics, margin: Double = 0) -> Visibility {
        let toHead = head.inverse
        let half = optics.halfTangents
        let corners = panel.corners.map { toHead.act($0) }
        if corners.allSatisfy({ $0.z >= -1e-6 }) { return .hidden }
        // A corner beside or behind the wearer has no useful projection: fall back to angles.
        if corners.contains(where: { $0.z > -0.05 }) {
            let centre = simd_normalize(toHead.act(panel.orientation.act(SIMD3(0, 0, -1))))
            let angle = acos(max(-1, min(1, -centre.z)))
            let reach = atan((panel.width * panel.width + panel.height * panel.height).squareRoot() / 2 / panel.distance)
            let view = atan(simd_length(half))
            return angle < reach + view ? .visible : (angle < reach + view + 0.35 ? .near : .hidden)
        }
        let xs = corners.map { $0.x / -$0.z }, ys = corners.map { $0.y / -$0.z }
        func overlaps(_ margin: Double) -> Bool {
            xs.max()! > -half.x - margin && xs.min()! < half.x + margin &&
                ys.max()! > -half.y - margin && ys.min()! < half.y + margin
        }
        return overlaps(margin) ? .visible : (overlaps(0.25) ? .near : .hidden)
    }
}
