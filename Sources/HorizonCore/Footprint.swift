import Foundation

/// The part of the space around the wearer that a monitor covers, in degrees.
public struct Footprint: Equatable, Sendable {
    public var yaw: Double
    public var pitch: Double
    public var halfWidth: Double
    public var halfHeight: Double

    public func overlaps(_ o: Footprint, gap: Double = 0) -> Bool {
        abs(yaw - o.yaw) < halfWidth + o.halfWidth + gap - 1e-6 && abs(pitch - o.pitch) < halfHeight + o.halfHeight + gap - 1e-6
    }
}

extension Placement {
    /// The picture is the same at any distance if the size grows with it, so there is one control: how large a monitor looks.
    public static let comfortableDistance = 1.6
    /// Degrees across for an ordinary monitor, from a small one at the side to twice the view.
    public static let sizes = 20.0...85.0

    /// A monitor above or below the horizon reaches further to the sides than its width says: its edge away from the horizon is
    /// closer to the pole. Two that would just fit side by side at the horizon cover each other 29° up.
    /// Bent, its edges reach further round. Leaning, its nearer edge does, and it is no longer as high above its middle as below.
    public var footprint: Footprint {
        if isLeaning {
            let up = pitch * .pi / 180, high = heightInView
            let wide = [-0.5, 0.5].map { y -> Double in let p = place(width / 2, y * height); return atan2(p.aside, max(0, p.ahead * cos(up) - p.high * sin(up))) * 180 / .pi }.max()!
            return Footprint(yaw: yaw, pitch: pitch + (high.up - high.down) / 2, halfWidth: wide, halfHeight: (high.up + high.down) / 2)
        }
        let up = abs(pitch) * .pi / 180
        let edge = Curve.place(width / 2, distance: distance, curve: curve), nearest = edge.ahead * cos(up) - height / 2 * sin(up)
        return Footprint(yaw: yaw, pitch: pitch, halfWidth: nearest > 0.01 || curve > Curve.least ? atan2(edge.aside, nearest) * 180 / .pi : 90, halfHeight: atan(height / 2 / distance) * 180 / .pi)
    }

    /// How large it looks: the width in degrees, for an ultrawide one that of an ordinary monitor of its height.
    public var size: Double { atan(height * Slots.aspect / 2 / distance) * 360 / .pi }

    /// Grows or shrinks about its own centre.
    public func sized(_ degrees: Double) -> Placement {
        var p = self
        p.distance = Self.comfortableDistance
        p.width = shape.aspect / Slots.aspect * 2 * p.distance * tan(min(max(degrees, Self.sizes.lowerBound), Self.sizes.upperBound) * .pi / 360)
        return p
    }
}

/// A line that something was lined up with, to be shown while dragging.
public enum SnapGuide: Equatable, Hashable, Sendable { case yaw(Double), pitch(Double) }

extension MonitorLayout {
    /// Between neighbours when Horizon places them.
    static let sideGap = 2.9, stackGap = 2.6

    /// Level with the horizon, straight ahead, in line with another monitor's middle or edges, or beside it with the gap the
    /// others have. Only within `reach` degrees, so it never fights the hand.
    public func snapped(_ p: Placement, reach: Double) -> (placement: Placement, guides: [SnapGuide]) {
        let others = placements.filter { $0.slot != p.slot }.map(\.footprint)
        var q = p, guides: [SnapGuide] = []
        func nearest(_ value: Double, _ choices: [(to: Double, guide: Double)]) -> (to: Double, guide: Double)? {
            choices.filter { abs($0.to - value) <= reach }.min { abs($0.to - value) < abs($1.to - value) }
        }
        // From its middle to its edges.
        let mine = p.footprint, high = mine.pitch - p.pitch + mine.halfHeight, low = p.pitch - mine.pitch + mine.halfHeight
        var pitches = [(to: 0.0, guide: 0.0)]
        for (o, middle) in zip(others, placements.filter { $0.slot != p.slot }.map(\.pitch)) {
            let top = o.pitch + o.halfHeight, bottom = o.pitch - o.halfHeight
            pitches += [(middle, middle), (top - high, top), (bottom + low, bottom), (top + Self.stackGap + low, top), (bottom - Self.stackGap - high, bottom)]
        }
        if let s = nearest(p.pitch, pitches) { q.pitch = s.to; guides.append(.pitch(s.guide)) }
        // After the height is known, because that decides how far it reaches to the sides.
        let wide = q.footprint.halfWidth
        var yaws = [(to: 0.0, guide: 0.0)]
        for o in others {
            let right = o.yaw + o.halfWidth, left = o.yaw - o.halfWidth
            yaws += [(o.yaw, o.yaw), (right - wide, right), (left + wide, left), (right + Self.sideGap + wide, right), (left - Self.sideGap - wide, left)]
            // In the middle between two, or as far from one as that one is from the next.
            for r in others where r.yaw > o.yaw && abs(r.pitch - o.pitch) < o.halfHeight {
                let gap = r.yaw - r.halfWidth - right
                guard gap >= 0 else { continue }
                if gap > 2 * wide { yaws.append((right + gap / 2, right + gap / 2)) }
                if gap < 15 { yaws += [(r.yaw + r.halfWidth + gap + wide, r.yaw + r.halfWidth), (left - gap - wide, left)] }
            }
        }
        if let s = nearest(p.yaw, yaws) { q.yaw = s.to; guides.append(.yaw(s.guide)) }
        return (q, guides)
    }

    /// Moves the others aside where `slot` now covers them, the shortest way and no further than needed.
    public func makingRoom(for slot: Int) -> MonitorLayout {
        guard let fixed = placements.first(where: { $0.slot == slot }) else { return self }
        var settled = [fixed]
        func far(_ p: Placement) -> Double { hypot(p.yaw - fixed.yaw, p.pitch - fixed.pitch) }
        for var p in placements.filter({ $0.slot != slot }).sorted(by: { far($0) < far($1) }) {
            for _ in 0..<16 {
                let me = p.footprint
                guard let hit = settled.map({ $0.footprint }).first(where: { me.overlaps($0, gap: 1.5) }) else {
                    // Bent ones above each other come together at the corners.
                    guard isBent || isLeaning else { break }
                    let short = settled.compactMap { o -> Double? in
                        let isAbove = p.pitch > o.pitch
                        guard abs(p.pitch - o.pitch) > 1 else { return nil }
                        guard let free = isAbove ? p.clearance(over: o) : o.clearance(over: p) else { return p.cornersMeet(o) ? (isAbove ? 1 : -1) * Self.cornerGap : nil }
                        guard free < Self.cornerGap else { return nil }
                        return (isAbove ? 1 : -1) * (Self.cornerGap - free)
                    }.max { abs($0) < abs($1) }
                    guard let short, abs(short) > 1e-9 else { break }
                    p.pitch += short
                    continue
                }
                let aside = me.halfWidth + hit.halfWidth + 1.5 - abs(me.yaw - hit.yaw), up = me.halfHeight + hit.halfHeight + 1.5 - abs(me.pitch - hit.pitch)
                if aside <= up { p.yaw += (me.yaw < hit.yaw ? -1 : 1) * aside } else { p.pitch += (me.pitch < hit.pitch ? -1 : 1) * up }
            }
            settled.append(p.clamped())
        }
        var copy = self
        copy.placements = placements.map { p in settled.first { $0.slot == p.slot } ?? p }
        return copy
    }

    /// All larger or smaller together, as if one came nearer: sizes keep their proportion, and so do places and gaps as far as that covers nothing.
    /// `degrees` is for the largest. It stops where one of them has reached the smallest or largest size there is.
    public func zoomed(to degrees: Double) -> MonitorLayout {
        let sizes = placements.map(\.size), furthest = placements.map { abs($0.yaw) + $0.footprint.halfWidth }.max() ?? 0
        guard let small = sizes.min(), let large = sizes.max() else { return self }
        // Never so far round that the outermost meet behind the wearer.
        let most = min(Placement.sizes.upperBound / large, max(1, 170 / furthest)), wanted = max(min(degrees / large, most), min(1, Placement.sizes.lowerBound / small))
        // Rows above each other may not have room up there: then as far as they do.
        for part in stride(from: 1, to: 0, by: -0.05) {
            let copy = scaled(by: 1 + (wanted - 1) * part).apart(as: self)
            if hasCovered || (!copy.hasCovered && copy.placements.allSatisfy { abs($0.yaw) + $0.footprint.halfWidth < 180 }) { return copy }
        }
        return self
    }

    private func scaled(by k: Double) -> MonitorLayout {
        var copy = self
        for i in placements.indices {
            copy.placements[i] = placements[i].sized(placements[i].size * k)
            copy.placements[i].yaw *= k
            copy.placements[i].pitch = min(max(placements[i].pitch * k, -60), 60)
        }
        return copy
    }

    /// Lets go of a dragged monitor: on top of another they change places, and nothing ends up covered.
    public func dropped(_ slot: Int, from start: Placement) -> MonitorLayout {
        var copy = self
        guard let i = placements.firstIndex(where: { $0.slot == slot }) else { return self }
        let p = placements[i]
        if let j = placements.firstIndex(where: { q in
            q.slot != slot && abs(q.yaw - p.yaw) < q.flat.footprint.halfWidth / 2 && abs(q.pitch - p.pitch) < q.footprint.halfHeight / 2
        }) {
            copy.placements[i].yaw = placements[j].yaw
            copy.placements[i].pitch = placements[j].pitch
            copy.placements[j].yaw = start.yaw
            copy.placements[j].pitch = start.pitch
        }
        return copy.makingRoom(for: slot)
    }

    /// Where one more monitor goes: beside those there are, else above them. Nil when there are four.
    public var next: Placement? {
        guard let slot = (0..<Slots.maximum).first(where: { s in !placements.contains { $0.slot == s } }) else { return nil }
        guard let level = placements.min(by: { abs($0.pitch) < abs($1.pitch) }) else { return Placement(slot: slot, yaw: 0, pitch: 0) }
        var choices: [(p: Placement, cost: Double)] = []
        for o in placements {
            var q = o
            q.slot = slot
            q.reshape(.normal)
            let f = o.flat.footprint, mine = q.flat.footprint.halfWidth, offRow = abs(o.pitch - level.pitch) > 14 ? 40.0 : 0
            // To the right unless that is much further to turn.
            for (side, extra) in [(1.0, 0.0), (-1.0, 10.0)] {
                q.yaw = o.yaw + side * (f.halfWidth + mine + Self.sideGap)
                choices.append((q, abs(q.yaw) + extra + offRow))
            }
            q.yaw = o.yaw
            // Above it hangs in a place of its own, and faces the wearer.
            q.lean = 0
            q.pitch = o.pitch + 2 * f.halfHeight + Self.stackGap
            choices.append((q, abs(q.yaw) + 65 + offRow))
        }
        func isFree(_ q: Placement) -> Bool { placements.allSatisfy { !$0.flat.footprint.overlaps(q.flat.footprint, gap: 0.5) } }
        let free = choices.filter { isFree($0.p) }
        let near = free.filter { abs($0.p.yaw) < 100 && $0.p.pitch < 50 }
        return ((near.isEmpty ? free : near).min { $0.cost < $1.cost } ?? choices[0]).p.clamped()
    }
}
