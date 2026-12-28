import Foundation
import simd

/// A monitor as it should be drawn right now.
public struct PanelState: Equatable, Sendable {
    public var slot: Int
    public var orientation: simd_quatd
    public var distance: Double
    public var width: Double
    public var brightness: Double
    public var height: Double { width / Slots.aspect }

    /// Panel space (unit square centred on zero) to world.
    public var model: simd_double4x4 {
        let scale = simd_double4x4(diagonal: SIMD4(width, height, 1, 1))
        var translate = matrix_identity_double4x4
        translate.columns.3 = SIMD4(0, 0, -distance, 1)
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

/// Focus brings one monitor to where the wearer is looking at pixel-exact size.
/// The layout itself is never modified.
public struct SpatialScene: Sendable {
    public var layout: MonitorLayout
    public var optics: Optics
    public static let transition: TimeInterval = 0.18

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
            var state = PanelState(slot: p.slot, orientation: Angles.orientation(yawDegrees: p.yaw, pitchDegrees: p.pitch),
                                   distance: p.distance, width: p.width, brightness: 1)
            if let focus, k > 0 {
                if p.slot == focus.slot {
                    let exact = optics.fillingWidth(distance: p.distance)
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
        guard layout.placements.contains(where: { $0.slot == slot }) else { return [] }
        return [PanelState(slot: slot, orientation: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), distance: 1, width: optics.fillingWidth(distance: 1), brightness: 1)]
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

    /// Conservative: it may call a hidden monitor visible, never the reverse.
    public static func visibility(of panel: PanelState, head: simd_quatd, optics: Optics) -> Visibility {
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
        return overlaps(0) ? .visible : (overlaps(0.25) ? .near : .hidden)
    }
}
