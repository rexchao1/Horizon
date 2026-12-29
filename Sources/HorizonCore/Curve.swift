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
    /// The same for a bent or leaning monitor, whose sides or upper or lower edge come nearer and so would stick out of the view at the corners.
    public func fillingWidth(distance: Double, curve: Double, lean: Double = 0) -> Double {
        let flat = fillingWidth(distance: distance)
        if abs(lean) > Lean.least {
            var low = flat / 2, high = flat
            for _ in 0..<40 {
                let w = (low + high) / 2, p = Placement(slot: 0, yaw: 0, pitch: 0, distance: distance, width: w, curve: curve, lean: lean)
                let fits = [-0.5, 0.5].allSatisfy { y in [0, w / 2].allSatisfy { x in let q = p.place(x, y * p.height); return q.aside <= halfTangents.x * q.ahead && abs(q.high) <= halfTangents.y * q.ahead } }
                if fits { low = w } else { high = w }
            }
            return low
        }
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
    /// How wide it looks from where the wearer sits, bent as it is.
    public var widthInView: Double {
        let edge = Curve.place(width / 2, distance: distance, curve: curve)
        return atan2(edge.aside, edge.ahead) * 360 / .pi
    }

    /// The size that just fits in the view with a little sky around it. A bent monitor must be up to 6% smaller for that, a leaning one 8%.
    public static func fittingSize(curve: Double, lean: Double = 0) -> Double {
        let o = Optics.xreal1S, d = comfortableDistance
        var p = Placement(slot: 0, yaw: 0, pitch: 0)
        p.width *= o.fillingWidth(distance: d, curve: curve, lean: lean) / o.fillingWidth(distance: d)
        return p.size
    }

    public var suggestedCurve: Double { Curve.suggested(width: width, distance: distance) }
    /// Neither bent nor leaning.
    var flat: Placement { var p = self; (p.curve, p.lean) = (0, 0); return p }
}

extension MonitorLayout {
    /// What the widest monitor asks for.
    public var suggestedCurve: Double { placements.map(\.suggestedCurve).max() ?? 0 }
    public var isBent: Bool { placements.contains { $0.curve > Curve.least } }
    var isLeaning: Bool { placements.contains(where: \.isLeaning) }

    /// Every monitor bent this much.
    public func bent(_ curve: Double) -> MonitorLayout {
        var copy = self
        for i in placements.indices { copy.placements[i].curve = curve }
        return copy
    }

    private var flat: MonitorLayout { var copy = self; copy.placements = placements.map(\.flat); return copy }

    /// As it hangs when bent. Bent monitors reach a little further round, 1° each side for an ordinary one and 6° for an ultrawide one, and large
    /// ones above each other come together at the corners. Where that would close the gap to a neighbour, all move apart in proportion, so the
    /// one ahead stays and no gap differs from another. Never saved: flat again, all hang where they were. Leaning does the same with the nearer edge.
    public func hung() -> MonitorLayout {
        guard isBent || isLeaning, placements.count > 1 else { return self }
        let apart = apart(as: flat)
        return placements.allSatisfy { $0.curve == placements[0].curve && $0.lean == placements[0].lean } ? apart : evened(or: apart)
    }

    /// Moves all apart in proportion until those that were free of each other in `before` are so again. It holds the same monitors in the same order.
    func apart(as before: MonitorLayout) -> MonitorLayout {
        var copy = self
        let was = before.placements
        func pairs(_ act: (Int, Int) -> Void) { for a in placements.indices { for b in placements.indices where b > a { act(a, b) } } }
        // Again and again, because each depends on the other: a higher one sags more and reaches further to the sides. It settles in a few rounds.
        for _ in 0..<12 {
            var higher = 1.0, wider = 1.0
            pairs { a, b in
                let (low, high) = was[a].pitch < was[b].pitch ? (a, b) : (b, a), p = was[high].footprint, q = was[low].footprint
                // Without a clearance before they were diagonal, and may meet once they reach further round.
                let free = was[high].clearance(over: was[low]) ?? Self.cornerGap
                guard p.pitch - q.pitch >= p.halfHeight + q.halfHeight, free >= 0, let now = copy.placements[high].clearance(over: copy.placements[low]) else { return }
                higher = max(higher, 1 + (min(free, Self.cornerGap) - now) / (copy.placements[high].pitch - copy.placements[low].pitch))
            }
            let highest = copy.placements.map { abs($0.pitch) }.max() ?? 0
            if highest > 0 { higher = min(higher, max(1, 60 / highest)) }
            for i in placements.indices { copy.placements[i].pitch *= higher }
            pairs { a, b in
                let p = was[a].footprint, q = was[b].footprint, gap = abs(p.yaw - q.yaw) - p.halfWidth - q.halfWidth
                guard gap >= 0, abs(p.pitch - q.pitch) < p.halfHeight + q.halfHeight else { return }
                let reach = copy.placements[a].footprint.halfWidth + copy.placements[b].footprint.halfWidth
                wider = max(wider, (reach + min(gap, Self.bentGap)) / abs(copy.placements[a].yaw - copy.placements[b].yaw))
            }
            let furthest = copy.placements.map { abs($0.yaw) }.max() ?? 0
            if furthest > 0 { wider = min(wider, max(1, 175 / furthest)) }
            for i in placements.indices { copy.placements[i].yaw *= wider }
            if higher < 1 + 1e-9, wider < 1 + 1e-9 { break }
        }
        return copy
    }

    /// Of a flat and a bent monitor only one reaches further, so three in a row that hung evenly would have two different gaps. The one nearest to
    /// straight ahead stays and the others share the difference. Gaps that were uneven are the wearer's own and stay so.
    private func evened(or apart: MonitorLayout) -> MonitorLayout {
        var copy = apart
        for i in placements.indices { copy.placements[i].yaw = placements[i].yaw }
        var isEvened = false
        for row in Self.rows(placements) where row.count > 2 {
            func gaps(_ p: [Placement]) -> [Double] { zip(row, row.dropFirst()).map { a, b in p[b].yaw - p[a].yaw - p[a].footprint.halfWidth - p[b].footprint.halfWidth } }
            func areEven(_ g: [Double]) -> Bool { g.max()! - g.min()! < 0.05 }
            let flat = gaps(flat.placements), now = gaps(copy.placements)
            // What was evened before is even as it hangs, not as it would be flat.
            guard flat.min()! >= 0, areEven(flat) || areEven(now) else { continue }
            let gap = max(now.reduce(0, +) / Double(now.count), min(flat.min()!, Self.bentGap))
            copy.space(row, Array(repeating: gap, count: now.count))
            isEvened = true
        }
        return isEvened && !copy.hasCovered && copy.placements.allSatisfy { abs($0.yaw) < 175 } ? copy : apart
    }

    /// Hangs a row with these gaps; the one nearest to straight ahead stays.
    mutating func space(_ row: [Int], _ gaps: [Double]) {
        let middle = row.indices.min { abs(placements[row[$0]].yaw) < abs(placements[row[$1]].yaw) }!
        func step(_ i: Int) -> Double { placements[row[i]].footprint.halfWidth + placements[row[i + 1]].footprint.halfWidth + gaps[i] }
        for i in stride(from: middle + 1, to: row.count, by: 1) { placements[row[i]].yaw = placements[row[i - 1]].yaw + step(i - 1) }
        for i in stride(from: middle - 1, through: 0, by: -1) { placements[row[i]].yaw = placements[row[i + 1]].yaw - step(i) }
    }

    /// Which hang at about the same height, each row from left to right.
    static func rows(_ all: [Placement], within degrees: Double = 3) -> [[Int]] {
        var rows: [[Int]] = []
        for i in all.indices.sorted(by: { (all[$0].pitch, $0) < (all[$1].pitch, $1) }) {
            if let first = rows.last?.first, all[i].pitch - all[first].pitch < degrees { rows[rows.count - 1].append(i) } else { rows.append([i]) }
        }
        return rows.map { $0.sorted { (all[$0].yaw, $0) < (all[$1].yaw, $1) } }
    }

    /// Whether any monitor covers part of another.
    var hasCovered: Bool { placements.indices.contains { a in placements.indices.contains { b in b > a && placements[a].covers(placements[b]) } } }

    /// Bent monitors side by side keep at least this much between them, or what there was.
    static let bentGap = 1.0
    /// The least left between a monitor and one above it where it is closest, at the sides.
    static let cornerGap = 0.5
}

extension Placement {
    /// Degrees free between this monitor's lower edge and the upper edge of one below it, where they are closest. Below zero they cover each other.
    /// Nil when they are not above each other. The edges are not level: one that hangs high sags to its sides.
    func clearance(over low: Placement) -> Double? {
        func edge(_ p: Placement, _ side: Double) -> [(yaw: Double, pitch: Double)] {
            let up = p.pitch * .pi / 180
            return (-12...12).map { i in
                let q = p.place(Double(i) / 24 * p.width, side * p.height / 2), y = q.high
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

    func covers(_ o: Placement) -> Bool {
        guard abs(yaw - o.yaw) < footprint.halfWidth + o.footprint.halfWidth - 1e-6 else { return false }
        if let free = pitch > o.pitch ? clearance(over: o) : o.clearance(over: self) { return free < -1e-6 }
        return footprint.overlaps(o.footprint) || cornersMeet(o)
    }

    /// Neither above nor beside each other: a corner of one may still reach over the slanting side of the other, high up and bent.
    func cornersMeet(_ o: Placement) -> Bool {
        let a = panel, b = o.panel
        return a.corners.contains { b.hit($0) != nil } || b.corners.contains { a.hit($0) != nil }
    }
    private var panel: PanelState {
        var p = PanelState(slot: slot, orientation: Angles.orientation(yawDegrees: yaw, pitchDegrees: pitch), distance: distance, width: width, brightness: 1, aspect: shape.aspect)
        (p.curve, p.lean) = (curve, lean)
        return p
    }
}

extension PanelState {
    public var isCurved: Bool { curve > Curve.least }
    /// The angle it bends through from side to side, about the axis of its circle.
    public var bend: Double { isCurved ? width * curve / distance : 0 }

    /// A place on the monitor in the world, −0.5 to 0.5 from left to right and from bottom to top.
    public func point(_ x: Double, _ y: Double) -> SIMD3<Double> {
        let p = Curve.place(x * width, distance: distance, curve: curve)
        return orientation.act(leaned(p.aside + aside, y * height, -p.ahead))
    }

    public var isLeaning: Bool { abs(lean) > Lean.least }
    /// A place in front of the wearer on the monitor that faces them, on the one that leans.
    private func leaned(_ x: Double, _ y: Double, _ z: Double) -> SIMD3<Double> {
        guard isLeaning else { return SIMD3(x, y, z) }
        let t = Lean.turned(high: y, beyond: -z - distance, by: lean)
        return SIMD3(x, t.high, -distance - t.beyond)
    }

    /// Points whose hull holds the whole monitor: the corners, and for a bent one also where tangents to the arc meet.
    var outline: [SIMD3<Double>] {
        guard isCurved else { return corners }
        let n = max(2, Int((bend / 0.35).rounded(.up))), radius = distance / curve, step = bend / Double(n), out = radius / cos(step / 2)
        return corners + (0..<n).flatMap { i -> [SIMD3<Double>] in
            let angle = (Double(i) + 0.5) * step - bend / 2
            return [-0.5, 0.5].map { orientation.act(leaned(out * sin(angle), $0 * height, radius - distance - out * cos(angle))) }
        }
    }

    /// Where a look from the wearer's place meets the monitor, in the units of `point`. Nil when it goes past.
    public func hit(_ ray: SIMD3<Double>) -> SIMD2<Double>? {
        let r = orientation.inverse.act(ray)
        var x: Double, y: Double
        if isLeaning { return hitLeaning(r) }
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

    /// Turned back so that the monitor is upright and its middle is zero; then it is the wearer who sits higher or lower.
    private func hitLeaning(_ r: SIMD3<Double>) -> SIMD2<Double>? {
        let back = Lean.turned(high: 0, beyond: -distance, by: -lean), way = Lean.turned(high: r.y, beyond: -r.z, by: -lean)
        // To the side, up, and beyond the monitor's plane.
        let eye = SIMD3(0, back.high, back.beyond), look = SIMD3(r.x, way.high, way.beyond)
        var x: Double, y: Double
        if isCurved {
            // The circle's axis is one radius on the wearer's side, and they are always inside it.
            let radius = distance / curve, ahead = eye.z + radius, level = look.x * look.x + look.z * look.z
            guard level > 1e-12 else { return nil }
            let half = look.z * ahead, far = (-half + (half * half + level * (radius * radius - ahead * ahead)).squareRoot()) / level
            x = atan2(far * look.x, ahead + far * look.z) * radius
            y = eye.y + far * look.y
        } else {
            guard look.z > 1e-12 else { return nil }
            let far = -eye.z / look.z
            (x, y) = (far * look.x - aside, eye.y + far * look.y)
        }
        x /= width; y /= height
        return abs(x) <= 0.5 && abs(y) <= 0.5 ? SIMD2(x, y) : nil
    }
}
