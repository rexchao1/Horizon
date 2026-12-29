import Foundation

/// Hangs a layout as a careful person would. The neat arrangements of these monitors are few: rows and stacks, one inside the other, with
/// one gap between neighbours and one between rows. All that keep who is left of and above whom are tried, and the one nearest to what
/// hangs is taken. So a neat layout is its own nearest, and doing it twice does nothing more.
///
/// The rules, where a hand leaves open what was meant:
/// - Sizes within 15% of each other become one. Curve, lean, text and shape are never touched.
/// - A monitor off to a corner is beside, unless it hangs over or under the other. One far away comes back to the end of its row. Two that cover
///   each other part in the direction in which they are already further apart.
/// - In a row all middles are level, or all upper or lower edges if that is clearly nearer.
/// - Above or below a row: over the whole, over one monitor, between two, or flush with an edge, whichever is nearest.
/// - The main monitor is the largest, and is straight ahead. Without one the row with the most is level and centred, and two rows alike are
///   half above and half below. Of two alike side by side the one already ahead stays there. Nothing is put further round than 66° for this.
extension MonitorLayout {
    public func tidied() -> MonitorLayout {
        guard placements.count > 1, placements.count <= Slots.maximum else { return self }
        // Built-in layouts hang to the half degree, which is close to these rules but not the same.
        if let ours = builtInLike(within: 0.05), isLike(ours, by: 0.05) { return self }
        var now = self
        now.matchSizes()
        // Leaning towards the simpler arrangement, one that is hardly different can win over the last result: then once more.
        for _ in 0..<8 {
            guard let next = now.neatest() else { return self }
            let isDone = next.isLike(now, by: 1e-6)
            now = next
            if isDone { break }
        }
        return isLike(now, by: 0.05) ? self : now
    }

    private static let farthest = 66.0, highest = 45.0

    private func isLike(_ o: MonitorLayout, by degrees: Double) -> Bool {
        zip(placements, o.placements).allSatisfy { abs($0.yaw - $1.yaw) < degrees && abs($0.pitch - $1.pitch) < degrees && abs($0.size - $1.size) < degrees }
    }

    /// Again until nothing joins, since those that became one may now be close to the next.
    private mutating func matchSizes() {
        for _ in placements.indices {
            var groups: [[Int]] = []
            for i in placements.indices.sorted(by: { (placements[$0].size, $0) < (placements[$1].size, $1) }) {
                if let first = groups.last?.first, placements[i].size < placements[first].size * 1.15 { groups[groups.count - 1].append(i) } else { groups.append([i]) }
            }
            for g in groups where g.count > 1 {
                let mine = g.map { placements[$0].size }, fitting = g.map { Placement.fittingSize(curve: placements[$0].curve, lean: placements[$0].lean) }.filter { mine[0] - 0.01 <= $0 && $0 <= mine.last! + 0.01 }.min()
                let one = fitting ?? (mine[(mine.count - 1) / 2] + mine[mine.count / 2]) / 2
                for i in g where abs(placements[i].size - one) > 1e-6 { placements[i] = placements[i].sized(one) }
            }
        }
    }

    // MARK: The neat arrangements

    private enum Level: CaseIterable { case middle, top, bottom }
    /// Which line of a monitor or row lies over which of the row it belongs to: see `Hanging.marks`. Below zero its left or right edge.
    private struct Fit { var mine: Int, theirs: Int }
    private indirect enum Node {
        case one(Int)
        case row([Node], Level)
        /// From the top down; all but `anchor` are hung by it.
        case stack([Node], anchor: Int, [Fit])

        var leaves: [Int] { switch self { case .one(let i): [i]; case .row(let c, _): c.flatMap(\.leaves); case .stack(let c, _, _): c.flatMap(\.leaves) } }
        var marks: Int { if case .row(let c, _) = self { return 2 * c.count } else { return 1 } }
        /// Over the middle of everything is what most people mean, then over one, then between two.
        private static func price(_ f: Fit, over n: Node) -> Double {
            if f.mine < 0 { return 0.04 }
            let items = n.marks / 2
            return f.mine == 0 && f.theirs == 0 ? 0 : f.theirs == 0 || f.theirs <= items ? 0.12 : 0.25
        }
        /// How much nearer than a simpler arrangement it must be.
        var price: Double {
            switch self {
            case .one: 0
            case .row(let c, let l): c.map(\.price).reduce(l == .middle ? 0 : 0.03, +) + 0.2 * Double(c.filter { $0.leaves.count > 1 }.count)
            case .stack(let c, let a, let f): c.map(\.price).reduce(0.2 * Double(c.count) - 0.25, +) + f.map { Self.price($0, over: c[a]) }.reduce(0, +)
            }
        }
    }

    /// Everything a set can be cut into, first side by side or first one above the other. Only cuts that leave the order as it is.
    private func arrangements(_ set: [Int], sideways: Bool) -> [Node] {
        if set.count == 1 { return [.one(set[0])] }
        let order = set.sorted { a, b in
            let p = placements[a], q = placements[b]
            return sideways ? (p.yaw, a) < (q.yaw, b) : (-p.pitch, a) < (-q.pitch, b)
        }
        var all: [Node] = []
        for cuts in 1..<(1 << (order.count - 1)) {
            var parts = [[order[0]]]
            for i in 1..<order.count { if cuts & (1 << (i - 1)) != 0 { parts.append([order[i]]) } else { parts[parts.count - 1].append(order[i]) } }
            let ways = Self.product(parts.map { arrangements($0, sideways: !sideways) })
            for children in ways {
                if sideways {
                    // Lines closer together than 5° nobody hangs by on purpose.
                    let heights = parts.map { p in p.count == 1 ? placements[p[0]].footprint.halfHeight : 0 }, isLevel = heights.max()! - heights.min()! < 5
                    all += (isLevel ? [.middle] : Level.allCases).map { .row(children, $0) }
                } else {
                    let anchor = children.indices.max { a, b in
                        func rank(_ i: Int) -> (Int, Double, Int) { (parts[i].count, parts[i].map { placements[$0].width }.max()!, i) }
                        return rank(a) < rank(b)
                    }!
                    let fits = children.indices.map { i in
                        i == anchor ? [Fit(mine: 0, theirs: 0)] : (0..<children[i].marks).flatMap { m in (0..<children[anchor].marks).map { Fit(mine: m, theirs: $0) } } + (isFlush(children[i], children[anchor]) ? [Fit(mine: -1, theirs: -1), Fit(mine: -2, theirs: -2)] : [])
                    }
                    all += Self.product(fits).map { .stack(children, anchor: anchor, $0) }
                }
            }
        }
        return all
    }
    /// Edges are lined up only with one much wider monitor.
    private func isFlush(_ a: Node, _ b: Node) -> Bool {
        guard case .one(let i) = a, case .one(let j) = b else { return false }
        return placements[i].widthInView < 0.75 * placements[j].widthInView
    }
    private static func product<T>(_ lists: [[T]]) -> [[T]] { lists.reduce([[]]) { all, list in all.flatMap { a in list.map { a + [$0] } } } }

    /// How differently two layouts of the same monitors look: for each pair how far one is from the other, in parts of their size. 1 is
    /// touching. Beyond 1.3 it is just far, or a monitor pushed far away would decide everything.
    private struct Look {
        private var pairs: [(a: Int, b: Int, x: Double, y: Double, wide: Double, high: Double)] = []
        private func far(_ v: Double) -> Double { min(max(v, -1.3), 1.3) }
        init(_ all: [Placement]) {
            let feet = all.map(\.footprint), wide = all.map(\.widthInView)
            for a in all.indices { for b in all.indices where b > a {
                let w = (wide[a] + wide[b]) / 2, h = feet[a].halfHeight + feet[b].halfHeight
                pairs.append((a, b, far((all[a].yaw - all[b].yaw) / w), far((all[a].pitch - all[b].pitch) / h), w, h))
            } }
        }
        func difference(_ p: [Placement]) -> Double {
            pairs.reduce(0) { sum, q in
                let x = q.x - far((p[q.a].yaw - p[q.b].yaw) / q.wide), y = q.y - far((p[q.a].pitch - p[q.b].pitch) / q.high)
                return sum + x * x + y * y
            }
        }
    }

    private func neatest() -> MonitorLayout? {
        let all = Array(placements.indices), look = Look(placements), blank = Hanging(self)
        // A heap says little about what was meant, so there the simplest counts for more.
        let price = hasCovered ? 3.0 : 1
        var best: (cost: Double, node: Node)?
        for node in arrangements(all, sideways: true) + arrangements(all, sideways: false) {
            var h = blank
            h.hang(node)
            let cost = look.difference(h.layout.placements) + price * node.price
            if cost < (best?.cost ?? .infinity) - 1e-9 { best = (cost, node) }
        }
        guard let node = best?.node else { return nil }
        var h = blank
        h.hangFree(node)
        var neat = h.layout
        if let ours = neat.builtInLike(within: 1.2) { neat = ours }
        neat = neat.hung()
        guard !neat.hasCovered, neat.placements.allSatisfy({ abs($0.yaw) + $0.footprint.halfWidth < 180 && abs($0.pitch) <= 60 }) else { return nil }
        return neat
    }

    /// The built-in layout this nearly is, with this one's monitors in it.
    private func builtInLike(within degrees: Double) -> MonitorLayout? {
        for l in Self.gallery where l.placements.count == placements.count {
            var copy = self, left = l.placements
            for i in placements.indices {
                let p = placements[i]
                func off(_ q: Placement) -> Double { hypot(p.yaw - q.yaw, p.pitch - q.pitch) }
                let j = left.indices.min { off(left[$0]) < off(left[$1]) }!, q = left.remove(at: j)
                guard q.shape == p.shape, abs(q.size / p.size - 1) < 0.04 else { break }
                (copy.placements[i].yaw, copy.placements[i].pitch, copy.placements[i].width, copy.placements[i].distance) = (q.yaw, q.pitch, q.width, q.distance)
            }
            guard left.isEmpty else { continue }
            copy = copy.hung()
            if zip(copy.placements, placements).allSatisfy({ abs($0.yaw - $1.yaw) < degrees && abs($0.pitch - $1.pitch) < degrees && abs($0.size / $1.size - 1) < 0.04 }) { return copy }
        }
        return nil
    }

    /// Works out the places of one arrangement: heights first, because they decide how far a monitor reaches to the sides.
    private struct Hanging {
        let was: MonitorLayout
        var layout: MonitorLayout
        /// Added above a row where corners would meet, by the first monitor of the lower row.
        var extra: [Int: Double] = [:]
        private var yaw: [Double] { layout.placements.map(\.yaw) }
        private var pitch: [Double] { layout.placements.map(\.pitch) }

        init(_ l: MonitorLayout) {
            (was, layout) = (l, l)
            let feet = l.placements.map(\.footprint)
            up = zip(feet, l.placements).map { $0.pitch - $1.pitch + $0.halfHeight }
            down = zip(feet, l.placements).map { $1.pitch - $0.pitch + $0.halfHeight }
            side = feet.map(\.halfWidth)
            let area = l.placements.map { $0.width * $0.height / ($0.distance * $0.distance) }
            largest = area.indices.filter { area[$0] > 0.97 * area.max()! }
        }

        /// From a monitor's middle to its upper and lower edge, and to its sides once its height is known.
        private let up: [Double], down: [Double]
        private var side: [Double]
        private func top(_ s: [Int]) -> Double { s.map { layout.placements[$0].pitch + up[$0] }.max()! }
        private func bottom(_ s: [Int]) -> Double { s.map { layout.placements[$0].pitch - down[$0] }.min()! }
        private func left(_ s: [Int]) -> Double { s.map { layout.placements[$0].yaw - side[$0] }.min()! }
        private func right(_ s: [Int]) -> Double { s.map { layout.placements[$0].yaw + side[$0] }.max()! }
        private mutating func lift(_ s: [Int], _ by: Double) { for i in s { layout.placements[i].pitch += by } }
        private mutating func turn(_ s: [Int], _ by: Double) { for i in s { layout.placements[i].yaw += by } }

        mutating func hang(_ node: Node) {
            for i in layout.placements.indices { (layout.placements[i].yaw, layout.placements[i].pitch) = (0, 0) }
            raise(node)
            level(node)
            for i in side.indices { side[i] = layout.placements[i].footprint.halfWidth }
            spread(node)
            centre(node)
        }

        /// Then moves rows apart until no corners come too near: what hangs high sags to its sides.
        mutating func hangFree(_ node: Node) {
            for _ in 0..<12 {
                hang(node)
                let before = extra
                part(node)
                if extra == before { return }
            }
        }
        private mutating func part(_ node: Node) {
            guard case .stack(let c, _, _) = node else { if case .row(let c, _) = node { for n in c { part(n) } }; return }
            for n in c { part(n) }
            for (upper, lower) in zip(c, c.dropFirst()) {
                var need = 0.0
                for i in upper.leaves { for j in lower.leaves {
                    let a = layout.placements[i], b = layout.placements[j]
                    guard let free = a.clearance(over: b) else { if a.cornersMeet(b) { need = max(need, 0.5) }; continue }
                    need = max(need, (!(a.isPlain && b.isPlain) ? MonitorLayout.cornerGap + 0.01 : 1.2) - free)
                } }
                if need > 1e-6 { extra[lower.leaves[0], default: 0] += need }
            }
        }

        // MARK: Heights

        private mutating func raise(_ node: Node) {
            switch node {
            case .one: break
            case .row(let c, let l):
                for n in c { raise(n) }
                func high(_ n: Node) -> Double { top(n.leaves) - bottom(n.leaves) }
                func middle(_ n: Node) -> Double { if case .one(let i) = n { layout.placements[i].pitch } else { (top(n.leaves) + bottom(n.leaves)) / 2 } }
                for n in c { lift(n.leaves, -middle(n)) }
                let tallest = c.max { high($0) < high($1) }!.leaves, up = top(tallest), down = bottom(tallest)
                for n in c where l != .middle { lift(n.leaves, l == .top ? up - top(n.leaves) : down - bottom(n.leaves)) }
            case .stack(let c, _, _):
                for n in c { raise(n) }
                for (upper, lower) in zip(c, c.dropFirst()) { lift(lower.leaves, bottom(upper.leaves) - MonitorLayout.stackGap - (extra[lower.leaves[0]] ?? 0) - top(lower.leaves)) }
            }
        }

        /// Those that look largest.
        private let largest: [Int]
        private func bands(_ node: Node) -> [[Int]] { if case .stack(let c, _, _) = node { c.map(\.leaves) } else { [node.leaves] } }
        /// The row that is level with the wearer; nil if none stands out. Of single monitors above each other the one that is most nearly so now.
        private func mainBand(_ node: Node) -> [Int]? {
            let all = bands(node), large = largest
            func rank(_ b: [Int]) -> (Int, Int) { (b.filter(large.contains).count, b.count) }
            let most = all.map(rank).max { $0 < $1 }!, best = all.filter { rank($0) == most }
            if best.count == 1 { return best[0] }
            guard best.allSatisfy({ $0.count == 1 }) else { return nil }
            // From the lowest up, because looking up tires.
            return best.reversed().min { abs(was.placements[$0[0]].pitch) < abs(was.placements[$1[0]].pitch) - 0.01 }
        }

        private mutating func level(_ node: Node) {
            let all = node.leaves
            func toMiddle() -> Double { -(top(all) + bottom(all)) / 2 }
            guard let main = mainBand(node) else { return lift(all, toMiddle()) }
            let pitches = main.filter(largest.contains).map { layout.placements[$0].pitch }
            lift(all, -(pitches.max()! + pitches.min()!) / 2)
            if pitch.contains(where: { abs($0) > MonitorLayout.highest }) { lift(all, toMiddle()) }
        }

        // MARK: Sides

        /// Lines to hang something by: the middle of all, of each monitor, and between each two.
        private func marks(_ node: Node) -> [Double] {
            let s = node.leaves, whole = (left(s) + right(s)) / 2
            guard case .row(let c, _) = node else { return [whole] }
            return [whole] + c.map { (left($0.leaves) + right($0.leaves)) / 2 } + zip(c, c.dropFirst()).map { (right($0.leaves) + left($1.leaves)) / 2 }
        }

        private mutating func spread(_ node: Node) {
            switch node {
            case .one: break
            case .row(let c, _):
                for n in c { spread(n) }
                // Bent monitors reach further round, and the gap closes by that until they join: the same as `hung` does, and the same for all.
                func reach(_ n: Node) -> Double { n.leaves.map { side[$0] - layout.placements[$0].flat.footprint.halfWidth }.max()! }
                let closing = zip(c, c.dropFirst()).map { reach($0) + reach($1) }.reduce(0, +) / Double(c.count - 1), gap = max(MonitorLayout.bentGap, MonitorLayout.sideGap - closing)
                for (a, b) in zip(c, c.dropFirst()) { turn(b.leaves, right(a.leaves) + gap - left(b.leaves)) }
            case .stack(let c, let anchor, let fits):
                for n in c { spread(n) }
                let base = c[anchor].leaves
                for (i, n) in c.enumerated() where i != anchor {
                    let f = fits[i], s = n.leaves
                    if f.mine == -1 { turn(s, left(base) - left(s)) } else if f.mine == -2 { turn(s, right(base) - right(s)) } else {
                        columns(n, c[anchor])
                        turn(s, marks(c[anchor])[f.theirs] - marks(n)[f.mine])
                    }
                }
            }
        }

        /// Two rows of equal monitors stand in columns, as wide apart as the one that needs more.
        private mutating func columns(_ a: Node, _ b: Node) {
            let p = a.leaves, q = b.leaves
            guard p.count > 1, p.count == q.count, case .row = a, case .row = b, zip(p, q).allSatisfy({ abs(layout.placements[$0].widthInView / layout.placements[$1].widthInView - 1) < 0.06 }) else { return }
            for i in 1..<p.count {
                func step(_ r: [Int]) -> Double { layout.placements[r[i]].yaw - layout.placements[r[i - 1]].yaw }
                let more = step(p) - step(q)
                turn(Array((more > 0 ? q : p)[i...]), abs(more))
            }
        }

        private mutating func centre(_ node: Node) {
            let all = node.leaves, band = mainBand(node) ?? all, large = band.filter(largest.contains)
            func isNear(_ turned: Double) -> Bool { yaw.allSatisfy { abs($0 - turned) <= MonitorLayout.farthest } }
            func isAhead(_ i: Int, _ p: Placement) -> Bool { abs(p.yaw) < layout.placements[i].widthInView / 4 }
            let now = yaw
            if large.count == 1, isNear(now[large[0]]) { return turn(all, -now[large[0]]) }
            if band.count == 2, all.count > band.count || large.count == 2, mainBand(node) != nil, let i = band.first(where: { isAhead($0, was.placements[$0]) }), isNear(now[i]) { return turn(all, -now[i]) }
            turn(all, -(left(band) + right(band)) / 2)
            // Nearly straight ahead looks like a mistake.
            if let i = band.min(by: { abs(layout.placements[$0].yaw) < abs(layout.placements[$1].yaw) }), isAhead(i, layout.placements[i]), case let off = yaw[i], isNear(off) { turn(all, -off) }
        }
    }
}
