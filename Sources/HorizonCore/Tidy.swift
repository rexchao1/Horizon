import Foundation

/// Puts right what hangs slightly off, and leaves alone whatever is clearly meant: a monitor twice as large, a quarter of its height lower, or a
/// wide gap stays as it is. Works on what hangs (`hung`), so bent monitors are judged by where their edges are.
///
/// Each step brings values that nearly agree to one value and touches nothing else. The steps change each other's ground, so they are
/// repeated until nothing moves; that is also why doing it twice does nothing more.
extension MonitorLayout {
    public func tidied() -> MonitorLayout {
        guard placements.count > 1 else { return self }
        var now = self, isDone = false
        for _ in 0..<200 where !isDone {
            let next = now.straightened().hung()
            isDone = next.isLike(now, by: 1e-7)
            now = next
        }
        // Less than anyone can see is no repair, and one that hides something is none either.
        guard isDone, !isLike(now, by: 0.05), hasCovered || !now.hasCovered, now.placements.allSatisfy({ abs($0.yaw) < 180 && abs($0.pitch) <= 60 }) else { return self }
        return now
    }

    /// What counts as nearly the same. Degrees, or parts of the size of the smaller one.
    private enum Slack {
        static let size = 0.10
        static let level = 0.23, edge = 3.0
        static let column = 0.12
        /// Monitors a little too large or small add to it on both sides: 2° and 6° still look like one slip.
        static let gap = 6.0
        static let ahead = 3.5, horizon = 3.0
        /// Closer than this side by side, or one above the other, looks like touching. Bent monitors are hung closer by `hung`.
        static func beside(_ a: Placement, _ b: Placement) -> Double { a.curve > Curve.least || b.curve > Curve.least ? MonitorLayout.bentGap - 0.05 : 1.4 }
        static func above(_ a: Placement, _ b: Placement) -> Double { a.curve > Curve.least || b.curve > Curve.least ? MonitorLayout.cornerGap - 0.05 : 1.2 }
    }

    private func isLike(_ o: MonitorLayout, by degrees: Double) -> Bool {
        zip(placements, o.placements).allSatisfy { abs($0.yaw - $1.yaw) < degrees && abs($0.pitch - $1.pitch) < degrees && abs($0.size - $1.size) < degrees }
    }

    private func straightened() -> MonitorLayout {
        var copy = self
        copy.matchSizes()
        let levels = copy.level()
        let lines = copy.lines(levels)
        for line in lines { copy.evenGaps(line) }
        // The others hang by the row with the most monitors, or the one with the more ordinary gap.
        func rank(_ l: [Int]) -> (Int, Double, Double) { (-l.count, copy.gaps(l).map { abs($0 - Self.sideGap) }.max() ?? 0, abs(copy.placements[l[0]].pitch)) }
        let main = lines.min { rank($0) < rank($1) }!
        for line in lines where line != main { copy.align(line, to: main) }
        for line in lines.filter({ $0 != main }).sorted(by: { copy.distance($0, main) < copy.distance($1, main) }) { copy.separate(line, main) }
        copy.centre(main, levels)
        if copy.hasCovered { copy = copy.makingRoom(for: copy.placements[main.min { abs(copy.placements[$0].yaw) < abs(copy.placements[$1].yaw) }!].slot) }
        return copy
    }

    /// Groups whose values lie close together, the closest joined first. `fits` judges a whole group, so that a long chain of small steps is not one.
    private static func groups(_ indices: [Int], by value: (Int) -> Double, fits: ([Int]) -> Bool) -> [[Int]] {
        var all = indices.sorted { (value($0), $0) < (value($1), $1) }.map { [$0] }
        while let i = all.indices.dropLast().filter({ fits(all[$0] + all[$0 + 1]) }).min(by: { value(all[$0 + 1].last!) - value(all[$0][0]) < value(all[$1 + 1].last!) - value(all[$1][0]) }) {
            all[i] += all.remove(at: i + 1)
        }
        return all
    }

    private static func median(_ v: [Double]) -> Double { let s = v.sorted(), n = s.count; return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2 }
    /// The value a group agrees on: the usual one if it lies among them, else the one in the middle.
    private static func common(_ v: [Double], usual: Double?) -> Double {
        if let usual, v.min()! - 1e-6 <= usual, usual <= v.max()! + 1e-6 { return usual }
        return median(v)
    }

    private mutating func matchSizes() {
        let sizes = placements.map(\.size)
        for g in Self.groups(Array(placements.indices), by: { sizes[$0] }, fits: { g in g.map { sizes[$0] }.max()! < g.map { sizes[$0] }.min()! * (1 + Slack.size) }) where g.count > 1 {
            let mine = g.map { sizes[$0] }, fitting = g.map { Placement.fittingSize(curve: placements[$0].curve) }.filter { mine.min()! - 0.01 <= $0 && $0 <= mine.max()! + 0.01 }.min()
            let one = fitting ?? Self.median(mine)
            for i in g where abs(sizes[i] - one) > 1e-6 { placements[i] = placements[i].sized(one) }
        }
    }

    // MARK: Rows

    private func high(_ i: Int) -> Double { placements[i].footprint.halfHeight * 2 }

    /// How far two are from having their middles or, if one is clearly larger, their upper or lower edges on one line. Whichever is closest. With
    /// little difference nobody could say which was meant, so it is the middles unless the edges are in line exactly, as snapping leaves them.
    private func offLevel(_ a: Int, _ b: Int) -> (off: Double, isMiddle: Bool) {
        let middle = placements[a].pitch - placements[b].pitch, more = (high(a) - high(b)) / 2
        guard abs(more) > 0.03 * high(a) else { return (middle, true) }
        let edge = [middle + more, middle - more].min { abs($0) < abs($1) }!
        return abs(edge) < 0.05 || (abs(more) > 4 && abs(edge) < abs(middle)) ? (edge, false) : (middle, true)
    }

    private func isBeside(_ a: Int, _ b: Int) -> Bool {
        let p = placements[a].footprint, q = placements[b].footprint
        return abs(p.yaw - q.yaw) / (p.halfWidth + q.halfWidth) >= abs(p.pitch - q.pitch) / (p.halfHeight + q.halfHeight)
    }

    /// Those with their middles on one line, after bringing them there.
    private mutating func level() -> [[Int]] {
        let was = self
        let levels = Self.groups(Array(placements.indices), by: { was.placements[$0].pitch }) { g in
            let pitches = g.map { was.placements[$0].pitch }
            return pitches.max()! - pitches.min()! < Slack.level * g.map { was.high($0) }.min()! && g.allSatisfy { a in g.allSatisfy { b in a == b || (was.offLevel(a, b).isMiddle && was.isBeside(a, b)) } }
        }
        for g in levels where g.count > 1 {
            let one = Self.common(g.map { placements[$0].pitch }, usual: 0)
            for i in g { placements[i].pitch = one }
        }
        // Then smaller ones whose edge is nearly in line with that of a larger one beside them.
        func largest(_ g: [Int]) -> Double { g.map { high($0) }.max()! }
        let bySize = levels.indices.sorted { (largest(levels[$0]), Double(-$0)) > (largest(levels[$1]), Double(-$1)) }
        for (n, j) in bySize.enumerated() {
            let near = bySize[..<n].flatMap { levels[$0] }.flatMap { a in levels[j].map { (a, $0) } }.filter { a, b in isBeside(a, b) && !offLevel(a, b).isMiddle }
            guard let (a, b) = near.min(by: { abs(placements[$0.0].yaw - placements[$0.1].yaw) < abs(placements[$1.0].yaw - placements[$1.1].yaw) }), case let off = offLevel(a, b).off, abs(off) < Slack.edge else { continue }
            for i in levels[j] { placements[i].pitch += off }
        }
        return levels
    }

    /// Which hang side by side, each from left to right. More than the levels: also those clearly higher or lower that still stand beside each other.
    private func lines(_ levels: [[Int]]) -> [[Int]] {
        var all = levels
        func overlap(_ a: Int, _ b: Int) -> Double {
            let p = placements[a].footprint, q = placements[b].footprint
            return (min(p.pitch + p.halfHeight, q.pitch + q.halfHeight) - max(p.pitch - p.halfHeight, q.pitch - q.halfHeight)) / (2 * min(p.halfHeight, q.halfHeight))
        }
        func worst(_ a: [Int], _ b: [Int]) -> Double { a.flatMap { x in b.map { isBeside(x, $0) ? overlap(x, $0) : 0 } }.min()! }
        while true {
            let pairs = all.indices.flatMap { a in all.indices.filter { $0 > a }.map { (a, $0) } }
            guard let (a, b) = pairs.max(by: { worst(all[$0.0], all[$0.1]) < worst(all[$1.0], all[$1.1]) }), worst(all[a], all[b]) > 0.4 else { break }
            all[a] += all.remove(at: b)
        }
        return all.map { $0.sorted { (placements[$0].yaw, $0) < (placements[$1].yaw, $1) } }
    }

    private func gaps(_ line: [Int]) -> [Double] {
        zip(line, line.dropFirst()).map { a, b in placements[b].yaw - placements[a].yaw - placements[a].footprint.halfWidth - placements[b].footprint.halfWidth }
    }

    private mutating func evenGaps(_ line: [Int]) {
        guard line.count > 1 else { return }
        let was = gaps(line), tight = was.indices.filter { was[$0] < Slack.beside(placements[line[$0]], placements[line[$0 + 1]]) }
        var new = was
        // One that is too narrow has no say in how wide the others are.
        func value(_ i: Int) -> Double { tight.contains(i) ? Self.sideGap : was[i] }
        for g in Self.groups(Array(was.indices), by: value, fits: { g in g.map(value).max()! - g.map(value).min()! < Slack.gap }) {
            let good = g.filter { !tight.contains($0) }.map { was[$0] }
            var one = good.isEmpty ? Self.sideGap : Self.common(good, usual: Self.sideGap)
            if good.count < g.count, !good.isEmpty {
                // Slipped towards one neighbour, so there is room on the other side: back between them, and the rest stays where it is.
                let shared = g.map { was[$0] }.reduce(0, +) / Double(g.count)
                one = min(one, Self.sideGap)
                if g.allSatisfy({ shared >= Slack.beside(placements[line[$0]], placements[line[$0 + 1]]) }) { one = abs(shared - Self.sideGap) < 0.5 ? Self.sideGap : shared }
            }
            for i in g { new[i] = one }
        }
        guard zip(was, new).contains(where: { abs($0 - $1) > 1e-9 }) else { return }
        let before = line.map { placements[$0].yaw }
        space(line, new)
        // All together where it means the least way to go.
        let off = zip(line, before).map { placements[$0].yaw - $1 }.reduce(0, +) / Double(line.count)
        for i in line { placements[i].yaw -= off }
    }

    // MARK: Rows above each other

    private func distance(_ a: [Int], _ b: [Int]) -> Double { a.flatMap { x in b.map { abs(placements[x].pitch - placements[$0].pitch) } }.min()! }

    /// Over the middle of one, over the gap between two, over the middle of all, or edge over edge.
    private mutating func align(_ line: [Int], to main: [Int]) {
        let feet = main.map { placements[$0].footprint }
        func off(_ i: Int) -> Double? {
            let me = placements[i].footprint
            var to = feet.map(\.yaw) + zip(feet, feet.dropFirst()).map { ($0.yaw + $0.halfWidth + $1.yaw - $1.halfWidth) / 2 }
            to.append((feet.first!.yaw - feet.first!.halfWidth + feet.last!.yaw + feet.last!.halfWidth) / 2)
            for (f, j) in zip(feet, main) where abs(placements[j].widthInView / placements[i].widthInView - 1) > 0.03 { to += [f.yaw + f.halfWidth - me.halfWidth, f.yaw - f.halfWidth + me.halfWidth] }
            return to.map { $0 - me.yaw }.min { abs($0) < abs($1) }.flatMap { abs($0) < Slack.column * placements[i].widthInView ? $0 : nil }
        }
        let ways = line.map(off)
        if !ways.contains(where: { $0 == nil }) {
            var copy = self
            for (i, way) in zip(line, ways) { copy.placements[i].yaw += way! }
            if zip(copy.gaps(line), zip(line, line.dropFirst())).allSatisfy({ $0 >= Slack.beside(placements[$1.0], placements[$1.1]) }) { self = copy; return }
        }
        if let way = ways.compactMap({ $0 }).min(by: { abs($0) < abs($1) }) { for i in line { placements[i].yaw += way } }
    }

    private mutating func separate(_ line: [Int], _ main: [Int]) {
        for _ in 0..<8 {
            var way = 0.0
            for i in line { for j in main where !isBeside(i, j) {
                let isAbove = placements[i].pitch > placements[j].pitch, (a, b) = isAbove ? (placements[i], placements[j]) : (placements[j], placements[i])
                guard let free = a.clearance(over: b), free < Slack.above(a, b) else { continue }
                let usual = a.footprint.halfHeight + b.footprint.halfHeight + Self.stackGap - (a.pitch - b.pitch)
                let need = max(usual, Slack.above(a, b) + 0.05 - free)
                if need > abs(way) { way = isAbove ? need : -need }
            } }
            if way == 0 { return }
            for i in line { placements[i].pitch += way }
        }
    }

    // MARK: Around the wearer

    /// Everything together, so that what is nearly straight ahead or nearly symmetric is so, and what is nearly level with the horizon too.
    private mutating func centre(_ main: [Int], _ levels: [[Int]]) {
        func least(_ v: [Double], _ most: Double) -> Double { v.min { abs($0) < abs($1) }.flatMap { abs($0) < most ? $0 : nil } ?? 0 }
        // By their places as flat ones: bending one reaches a degree further, but its middle stays.
        let feet = placements.map(\.flat.footprint), first = feet[main.first!], last = feet[main.last!]
        let yaw = least(main.map { placements[$0].yaw } + [(first.yaw - first.halfWidth + last.yaw + last.halfWidth) / 2], Slack.ahead)
        let whole = (feet.map { $0.pitch + $0.halfHeight }.max()! + feet.map { $0.pitch - $0.halfHeight }.min()!) / 2
        let pitch = least(levels.map { placements[$0[0]].pitch } + [whole], Slack.horizon)
        for i in placements.indices { placements[i].yaw -= yaw; placements[i].pitch -= pitch }
    }
}
