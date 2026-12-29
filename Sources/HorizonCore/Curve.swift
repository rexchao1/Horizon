import Foundation
import simd

/// Monitors bent around the wearer like a curved screen. The strength, 0 to 1, is the distance divided by the radius, as in Pocket XR for Mac.
/// At 1 the wearer sits in the middle of the circle: every column faces them from the same distance, so letters are equally wide everywhere, and
/// monitors side by side lie on one and the same circle.
///
/// Bent like a sheet: a monitor keeps its middle, its height and its length along the arc. So nothing moves or changes size where the wearer
/// looks, and only the sides come nearer. (Pocket XR keeps the angle to the edges instead, which makes the middle smaller.)
/// The arc is around the monitor's own upright axis: one above the horizon still faces the wearer, tilted, without squeezing its letters.
public enum Curve {
    /// Below this nobody could tell it from flat, and it is drawn as flat.
    static let least = 1e-4

    /// Where a point lies that is this far along the monitor from its middle: metres to the side, and straight ahead.
    public static func place(_ along: Double, distance: Double, curve: Double) -> (aside: Double, ahead: Double) {
        guard curve > least else { return (along, distance) }
        let radius = distance / curve, angle = along / radius, half = sin(angle / 2)
        return (radius * sin(angle), distance - 2 * radius * half * half)
    }

    /// How wide letters at the edge look to someone who turns to them, against those in the middle.
    static func edgeLetters(width: Double, distance: Double, curve: Double) -> Double {
        let step = 1e-4 * width, a = place(width / 2, distance: distance, curve: curve), b = place(width / 2 - step, distance: distance, curve: curve)
        return (atan2(a.aside, a.ahead) - atan2(b.aside, b.ahead)) / step * distance
    }

    /// The least curve at which letters at the edge look at least 95% as wide as in the middle, in steps of 5%. About half for an ordinary monitor
    /// and 85% for an ultrawide one. A flat one has 88 and 64%.
    public static func suggested(width: Double, distance: Double) -> Double {
        stride(from: 0, through: 20, by: 1).map { Double($0) / 20 }.first { edgeLetters(width: width, distance: distance, curve: $0) >= 0.95 } ?? 1
    }
}

extension Optics {
    /// The same for a bent monitor, whose sides come nearer and so would stick out of the view at the corners.
    public func fillingWidth(distance: Double, curve: Double) -> Double {
        let flat = fillingWidth(distance: distance)
        guard curve > Curve.least else { return flat }
        var low = flat / 2, high = flat
        for _ in 0..<40 {
            let w = (low + high) / 2, edge = Curve.place(w / 2, distance: distance, curve: curve)
            if edge.aside <= halfTangents.x * edge.ahead, w / Slots.aspect / 2 <= halfTangents.y * edge.ahead { low = w } else { high = w }
        }
        return low
    }
}

extension Placement {
    /// How wide it looks from where the wearer sits.
    public func apparentWidthDegrees(curve: Double) -> Double {
        let edge = Curve.place(width / 2, distance: distance, curve: curve)
        return atan2(edge.aside, edge.ahead) * 360 / .pi
    }

    /// The size that just fits in the view with a little sky around it. A bent monitor must be up to 6% smaller for that.
    public static func fittingSize(curve: Double) -> Double {
        let o = Optics.xreal1S, d = comfortableDistance
        var p = Placement(slot: 0, yaw: 0, pitch: 0)
        p.width *= o.fillingWidth(distance: d, curve: curve) / o.fillingWidth(distance: d)
        return p.size
    }
}

extension MonitorLayout {
    /// What the widest monitor asks for.
    public var suggestedCurve: Double { placements.map { Curve.suggested(width: $0.width, distance: $0.distance) }.max() ?? 0 }

    /// As it hangs when bent. Bent monitors reach a little further round, 1° each side for an ordinary one and 6° for an ultrawide one, and large
    /// ones above each other come together at the corners. Where that would close the gap to a neighbour, all move apart in proportion, so the
    /// one ahead stays and no gap differs from another. Never saved: flat again, all hang where they were.
    public func hung(curve: Double) -> MonitorLayout {
        guard curve > Curve.least, placements.count > 1 else { return self }
        var copy = self
        func pairs(_ act: (Int, Int) -> Void) { for a in placements.indices { for b in placements.indices where b > a { act(a, b) } } }
        // Again and again, because each depends on the other: a higher one sags more and reaches further to the sides. It settles in a few rounds.
        for _ in 0..<12 {
            var higher = 1.0, wider = 1.0
            pairs { a, b in
                let (low, high) = placements[a].pitch < placements[b].pitch ? (a, b) : (b, a), p = placements[high].footprint, q = placements[low].footprint
                // Without a flat clearance they were diagonal, and may meet once they reach further round.
                let flat = placements[high].clearance(over: placements[low], curve: 0) ?? Self.cornerGap
                guard p.pitch - q.pitch >= p.halfHeight + q.halfHeight, flat >= 0, let bent = copy.placements[high].clearance(over: copy.placements[low], curve: curve) else { return }
                higher = max(higher, 1 + (min(flat, Self.cornerGap) - bent) / (copy.placements[high].pitch - copy.placements[low].pitch))
            }
            let highest = copy.placements.map { abs($0.pitch) }.max() ?? 0
            if highest > 0 { higher = min(higher, max(1, 60 / highest)) }
            for i in placements.indices { copy.placements[i].pitch *= higher }
            pairs { a, b in
                let p = placements[a].footprint, q = placements[b].footprint, gap = abs(p.yaw - q.yaw) - p.halfWidth - q.halfWidth
                guard gap >= 0, abs(p.pitch - q.pitch) < p.halfHeight + q.halfHeight else { return }
                let reach = copy.placements[a].footprint(curve: curve).halfWidth + copy.placements[b].footprint(curve: curve).halfWidth
                wider = max(wider, (reach + min(gap, 1)) / abs(copy.placements[a].yaw - copy.placements[b].yaw))
            }
            let furthest = copy.placements.map { abs($0.yaw) }.max() ?? 0
            if furthest > 0 { wider = min(wider, max(1, 175 / furthest)) }
            for i in placements.indices { copy.placements[i].yaw *= wider }
            if higher < 1 + 1e-9, wider < 1 + 1e-9 { break }
        }
        return copy
    }

    /// The least left between a monitor and one above it where it is closest, at the sides.
    static let cornerGap = 0.5
}

extension Placement {
    /// Degrees free between this monitor's lower edge and the upper edge of one below it, where they are closest. Below zero they cover each other.
    /// Nil when they are not above each other. The edges are not level: one that hangs high sags to its sides.
    func clearance(over low: Placement, curve: Double) -> Double? {
        func edge(_ p: Placement, _ side: Double) -> [(yaw: Double, pitch: Double)] {
            let up = p.pitch * .pi / 180, y = side * p.height / 2
            return (-12...12).map { i in
                let q = Curve.place(Double(i) / 24 * p.width, distance: p.distance, curve: curve)
                let ahead = q.ahead * cos(up) - y * sin(up), high = q.ahead * sin(up) + y * cos(up)
                return (p.yaw + atan2(q.aside, ahead) * 180 / .pi, atan2(high, hypot(q.aside, ahead)) * 180 / .pi)
            }
        }
        func pitch(_ e: [(yaw: Double, pitch: Double)], at yaw: Double) -> Double? {
            guard let i = e.indices.dropFirst().first(where: { e[$0].yaw >= yaw }), e[i - 1].yaw <= yaw else { return nil }
            let (a, b) = (e[i - 1], e[i])
            return a.pitch + (b.pitch - a.pitch) * (b.yaw > a.yaw ? (yaw - a.yaw) / (b.yaw - a.yaw) : 0)
        }
        let mine = edge(self, -1), other = edge(low, 1)
        return (mine.compactMap { m in pitch(other, at: m.yaw).map { m.pitch - $0 } } + other.compactMap { o in pitch(mine, at: o.yaw).map { $0 - o.pitch } }).min()
    }
}

extension PanelState {
    public var isCurved: Bool { curve > Curve.least }
    /// The angle it bends through from side to side, about the axis of its circle.
    public var bend: Double { isCurved ? width * curve / distance : 0 }

    /// A place on the monitor in the world, −0.5 to 0.5 from left to right and from bottom to top.
    public func point(_ x: Double, _ y: Double) -> SIMD3<Double> {
        let p = Curve.place(x * width, distance: distance, curve: curve)
        return orientation.act(SIMD3(p.aside + aside, y * height, -p.ahead))
    }

    /// Points whose hull holds the whole monitor: the corners, and for a bent one also where tangents to the arc meet.
    var outline: [SIMD3<Double>] {
        guard isCurved else { return corners }
        let n = max(2, Int((bend / 0.35).rounded(.up))), radius = distance / curve, step = bend / Double(n), out = radius / cos(step / 2)
        return corners + (0..<n).flatMap { i -> [SIMD3<Double>] in
            let angle = (Double(i) + 0.5) * step - bend / 2
            return [-0.5, 0.5].map { orientation.act(SIMD3(out * sin(angle), $0 * height, radius - distance - out * cos(angle))) }
        }
    }

    /// Where a look from the wearer's place meets the monitor, in the units of `point`. Nil when it goes past.
    public func hit(_ ray: SIMD3<Double>) -> SIMD2<Double>? {
        let r = orientation.inverse.act(ray)
        var x: Double, y: Double
        if isCurved {
            // The axis is `behind` the wearer, who is always inside the circle, so there is one way out.
            let radius = distance / curve, behind = radius - distance, level = r.x * r.x + r.z * r.z
            guard level > 1e-12 else { return nil }
            let half = r.z * behind, far = (half + (half * half + level * (radius * radius - behind * behind)).squareRoot()) / level
            x = atan2(far * r.x, behind - far * r.z) * radius
            y = far * r.y
        } else {
            guard r.z < 0 else { return nil }
            (x, y) = (r.x * distance / -r.z - aside, r.y * distance / -r.z)
        }
        x /= width; y /= height
        return abs(x) <= 0.5 && abs(y) <= 0.5 ? SIMD2(x, y) : nil
    }
}
