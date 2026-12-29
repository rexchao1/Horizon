import XCTest
@testable import HorizonCore

/// Tidy up, and monitors bent differently side by side.
final class TidyTests: XCTestCase {
    private struct Dice: RandomNumberGenerator { var state: UInt64; mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state ^ (state >> 29) } }

    private func mon(_ slot: Int, _ yaw: Double, _ pitch: Double, _ size: Double = 41.1, _ curve: Double = 0, wide: Bool = false) -> Placement {
        var p = Placement(slot: slot, yaw: yaw, pitch: pitch, shape: wide ? .ultrawide : .normal, curve: curve)
        if size != 41.1 { p = p.sized(size) }
        return p
    }
    private func layout(_ p: Placement...) -> MonitorLayout { MonitorLayout(name: "", placements: p) }

    /// Arrangements a person could want, for the tests of curve and size. Tidy or not.
    private var meant: [(String, MonitorLayout)] {
        let low = mon(0, 0, 0, 58).footprint.halfHeight - mon(0, 0, 0, 31).footprint.halfHeight
        var all = MonitorLayout.gallery.map { ($0.name, $0) }
        all += [
            ("one large, two small", layout(mon(0, 0, 0, 58), mon(1, -48, 0, 31), mon(2, 48, 0, 31))),
            ("small ones on the lower edge", layout(mon(0, 0, 0, 58), mon(1, -49, -low, 31), mon(2, 49, -low, 31))),
            ("one on top, off the row", layout(mon(0, -22, 0), mon(1, 22, 0), mon(2, 0, 29))),
            ("ultrawide between two", layout(mon(0, 0, 0, wide: true), mon(1, -61, 0), mon(2, 61, 0))),
            ("ultrawide with two on top", layout(mon(0, 0, 0, wide: true), mon(1, -27.7, 29), mon(2, 27.7, 29))),
            ("four in a row", layout(mon(0, -22, 0), mon(1, 22, 0), mon(2, -66, 0), mon(3, 66, 0))),
        ]
        for c in [0.5, 1] { all += all.prefix(14).map { ("\($0.0), curve \(c)", $0.1.bent(c).hung()) } }
        return all
    }

    /// As the eye sees it, by looks along the edges of each monitor: where two cover each other, an edge of one lies on the other.
    private func coverEachOther(_ l: MonitorLayout) -> Bool {
        let all = SpatialScene(layout: l, optics: .xreal1S).panels(at: 5)
        let edge = (0...24).flatMap { i -> [(Double, Double)] in let x = Double(i) / 24 - 0.5; return [(x, -0.5), (x, 0.5), (-0.5, x), (0.5, x)] }
        return all.contains { a in
            let looks = edge.map { a.point($0.0, $0.1) }
            return all.contains { b in b.slot != a.slot && looks.contains { b.hit($0) != nil } }
        }
    }
    private func text(_ l: MonitorLayout) -> String { l.placements.map { String(format: "%.2f %.2f %.1f %.1f\($0.shape == .ultrawide ? "w" : "")", $0.yaw, $0.pitch, $0.size, $0.curve) }.joined(separator: " | ") }
    private func gaps(_ l: MonitorLayout) -> [Double] {
        let r = l.placements.sorted { $0.yaw < $1.yaw }.map(\.footprint)
        return zip(r, r.dropFirst()).map { $1.yaw - $0.yaw - $0.halfWidth - $1.halfWidth }
    }

    /// Who is beside, above and below whom, for those of whom that can be said: side by side or one over the other, and not just off to a corner.
    private func order(_ l: MonitorLayout) -> [String: String] {
        var all: [String: String] = [:]
        for a in l.placements { for b in l.placements where b.slot > a.slot {
            let p = a.footprint, q = b.footprint, x = (a.yaw - b.yaw) / (p.halfWidth + q.halfWidth), y = (a.pitch - b.pitch) / (p.halfHeight + q.halfHeight)
            if abs(x) > 0.75, abs(y) < 0.45 { all["\(a.slot)\(b.slot)"] = x > 0 ? "right of" : "left of" }
            if abs(y) > 0.75, abs(x) < 0.45 { all["\(a.slot)\(b.slot)"] = y > 0 ? "above" : "below" }
        } }
        return all
    }
    private func keepsTheRest(_ l: MonitorLayout, _ t: MonitorLayout, _ what: String) {
        for (a, b) in zip(l.placements, t.placements) {
            XCTAssertEqual([a.curve, Double(a.slot), Double(a.pointsWide)], [b.curve, Double(b.slot), Double(b.pointsWide)], what)
            XCTAssertEqual(a.size, b.size, accuracy: a.size * 0.25, what)
        }
    }

    func testBuiltInLayoutsStayAtAnyCurve() {
        for l in MonitorLayout.gallery {
            for c in [0, 0.3, 0.5, 0.85, 1] { let h = l.bent(c).hung(); XCTAssertEqual(h.tidied(), h, "\(l.name) \(c)") }
            for pattern in 1..<(1 << l.placements.count) {
                var m = l
                for i in m.placements.indices where pattern & (1 << i) != 0 { m.placements[i].curve = [1, 0.5, 0.85, 0.3][i] }
                XCTAssertEqual(m.hung().tidied(), m.hung(), "\(l.name) \(pattern)")
            }
        }
    }

    /// On all cores, because it takes long.
    private func tidiedTwice(_ all: [MonitorLayout]) -> [(MonitorLayout, MonitorLayout)] {
        nonisolated(unsafe) var tidy = all.map { ($0, $0) }
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: all.count) { i in
            let t = all[i].tidied(), again = t.tidied()
            lock.withLock { tidy[i] = (t, again) }
        }
        return tidy
    }

    /// However unevenly a built-in layout was pulled about, it is that layout again.
    func testBuiltInLayoutsComeBack() {
        var dice = Dice(state: 7), all: [(name: String, made: MonitorLayout, wanted: MonitorLayout)] = []
        for l in MonitorLayout.gallery where l.placements.count > 1 { for c in [0.0, 0.5, 1] { for round in 0..<40 {
            var m = l.bent(c).hung()
            for i in m.placements.indices {
                m.placements[i] = m.placements[i].sized(m.placements[i].size * Double.random(in: 0.97...1.03, using: &dice))
                m.placements[i].yaw += Double.random(in: -5...5, using: &dice)
                m.placements[i].pitch += Double.random(in: -4...4, using: &dice)
            }
            all.append(("\(l.name) \(c) \(round)", m, l.bent(c).hung()))
        } } }
        for (a, (t, again)) in zip(all, tidiedTwice(all.map(\.made))) {
            XCTAssertTrue(t == again, a.name)
            for (p, q) in zip(t.placements, a.wanted.placements) {
                XCTAssertEqual(p.yaw, q.yaw, accuracy: 0.3, "\(a.name): \(text(a.made)) to \(text(t))")
                XCTAssertEqual(p.pitch, q.pitch, accuracy: 0.3, "\(a.name): \(text(a.made)) to \(text(t))")
            }
        }
    }

    func testMessesBecomeNeatAndStayTheSameLayout() {
        for (name, mess) in TidySheet.messes {
            let l = mess.hung(), t = l.tidied(), what = "\(name): \(text(l)) to \(text(t))"
            XCTAssertNotEqual(t, l, what)
            XCTAssertEqual(t.tidied(), t, "twice, \(what)")
            XCTAssertTrue(zip(t.hung().placements, t.placements).allSatisfy { abs($0.yaw - $1.yaw) < 0.01 && abs($0.pitch - $1.pitch) < 0.01 }, "hangs as tidied, \(what)")
            XCTAssertFalse(coverEachOther(t), "covers, \(what)")
            XCTAssertTrue(t.placements.allSatisfy { abs($0.yaw) <= 66.5 && abs($0.pitch) <= 45 }, "in reach, \(what)")
            keepsTheRest(l, t, what)
            let now = order(t)
            for (pair, was) in order(l) where !l.hasCovered { XCTAssertEqual(now[pair] ?? was, was, "\(pair), \(what)") }
            if order(l).count == l.placements.count * (l.placements.count - 1) / 2, order(l).values.allSatisfy({ $0.hasSuffix("of") }) {
                let g = gaps(t)
                XCTAssertLessThan(g.max()! - g.min()!, 0.05, "gaps, \(what)")
            }
        }
    }

    /// Whatever someone made: it settles, hides nothing, and nobody changes sides.
    func testAnythingSettles() {
        var dice = Dice(state: 99)
        func some(_ a: Double, _ b: Double) -> Double { Double.random(in: a...b, using: &dice) }
        let made = (0..<600).map { _ -> MonitorLayout in
            let n = Int.random(in: 2...4, using: &dice)
            let l = MonitorLayout(name: "", placements: (0..<n).map { i in
                mon(i, some(-90, 90), some(-25, 35), some(20, 70), [0, 0, 0.5, 1].randomElement(using: &dice)!, wide: Int.random(in: 0..<6, using: &dice) == 0)
            })
            // As after dragging in the app, where the last one touched makes room.
            return l.makingRoom(for: Int.random(in: 0..<n, using: &dice)).hung()
        }
        let tidy = tidiedTwice(made)
        var left = 0
        for (round, l) in made.enumerated() {
            let (t, again) = tidy[round], what = "round \(round): \(text(l)) to \(text(t)) to \(text(again))"
            XCTAssertTrue(again == t, what)
            if t == l { left += 1; continue }
            XCTAssertFalse(coverEachOther(t), what)
            keepsTheRest(l, t, what)
            let now = order(t)
            for (pair, was) in order(l) { if let new = now[pair] {
                let opposite = ["left of": "right of", "right of": "left of", "above": "below", "below": "above"][was]
                XCTAssertNotEqual(new, opposite, "\(pair), \(what)")
            } }
        }
        // Too large to hang neatly at all.
        XCTAssertLessThan(left, 12)
    }

    func testTheRulesWhereAHandLeavesItOpen() {
        func places(_ p: Placement...) -> [[Double]] { MonitorLayout(name: "", placements: p).tidied().placements.map { [$0.yaw.rounded(), $0.pitch.rounded()] } }
        XCTAssertEqual(places(mon(0, 0, 0), mon(1, 42, 24)), [[0, 0], [44, 0]], "off to a corner is beside")
        XCTAssertEqual(places(mon(0, 0, 0), mon(1, 24, 27)), [[0, 0], [0, 29]], "hanging over is above")
        XCTAssertEqual(places(mon(0, 0, 0), mon(1, 120, 5)), [[0, 0], [44, 0]], "far away comes back")
        XCTAssertEqual(places(mon(0, 3, 0), mon(1, 21, 5)), [[0, 0], [44, 0]], "covering parts sideways")
        XCTAssertEqual(places(mon(0, 3, 0), mon(1, 5, 12)), [[0, 0], [0, 29]], "covering parts upwards")
        XCTAssertEqual(places(mon(0, -18, 3), mon(1, 30, 0)), [[-22, 0], [22, 0]], "neither is ahead")
        XCTAssertEqual(places(mon(0, 1, -3), mon(1, 50, 0)), [[0, 0], [44, 0]], "one is ahead, as Add monitor leaves them")
    }

    // MARK: Mixed curves

    func testFlatBesideBentKeepsItsMiddleAndEvenGaps() {
        for base in [MonitorLayout.three, layout(mon(0, 0, 0), mon(1, 44, 0), mon(2, 88, 0)), meant.first { $0.0 == "four in a row" }!.1, meant.first { $0.0 == "ultrawide between two" }!.1] {
            for pattern in 1..<(1 << base.placements.count) - 1 { for c in [0.25, 0.5, 1] {
                var l = base
                for i in l.placements.indices where pattern & (1 << i) != 0 { l.placements[i].curve = c }
                let h = l.hung(), what = "\(l.placements.map(\.curve)) \(h.placements.map(\.yaw))"
                XCTAssertFalse(coverEachOther(h), what)
                let g = gaps(h)
                XCTAssertLessThan(g.max()! - g.min()!, 0.01, what)
                XCTAssertGreaterThan(g.min()!, 0.99, what)
                // The one ahead stays, and ordinary neighbours move less than anyone minds.
                let ahead = l.placements.indices.min { abs(l.placements[$0].yaw) < abs(l.placements[$1].yaw) }!
                XCTAssertEqual(h.placements[ahead].yaw, l.placements[ahead].yaw, accuracy: 1e-9, what)
                if !l.placements.contains(where: { $0.shape == .ultrawide }) { for (p, q) in zip(h.placements, l.placements) { XCTAssertEqual(p.yaw, q.yaw, accuracy: 1.5, what) } }
                for (p, q) in zip(h.placements, h.hung().placements) { XCTAssertEqual(p.yaw, q.yaw, accuracy: 1e-5, what) }
            } }
        }
        for l in MonitorLayout.gallery { for pattern in 1..<(1 << l.placements.count) {
            var m = l
            for i in m.placements.indices where pattern & (1 << i) != 0 { m.placements[i].curve = [1, 0.5, 0.85, 0.3][i] }
            XCTAssertFalse(coverEachOther(m.hung()), "\(l.name) \(pattern)")
        } }
    }

    func testBendingWhileItRunsGlidesOnlyThatOne() {
        var s = SpatialScene(layout: .three, optics: .xreal1S), l = MonitorLayout.three
        l.placements[2].curve = 1
        s.show(l, .live, havePictures: false, at: 10)
        let half = s.panels(at: 10.15)
        XCTAssertEqual(half.first { $0.slot == 0 }!.curve, 0)
        XCTAssertTrue((0.2...0.8).contains(half.first { $0.slot == 2 }!.curve))
        XCTAssertEqual(s.panels(at: 11).map(\.curve).max(), 1)
        XCTAssertTrue(s.isAnimating(at: 10.15) && !s.isAnimating(at: 11))
    }

    func testAllTogetherGrowInProportion() {
        for (name, l) in meant { for size in [20.0, 30, 60, 85] {
            let z = l.zoomed(to: size), k = z.placements[0].size / l.placements[0].size
            for (a, b) in zip(l.placements, z.placements) {
                XCTAssertEqual(b.size / a.size, k, accuracy: 1e-6, name)
                XCTAssertTrue((19.99...85.01).contains(b.size), name)
            }
            XCTAssertFalse(coverEachOther(z), "\(name) at \(size)")
        } }
    }

    func testOldFilesAndTheOldCurveForAll() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("""
        {"gallery":1,"version":2,"selected":"00000000-0000-4000-8000-0000000000AA","layouts":[{"id":"00000000-0000-4000-8000-0000000000AA","name":"Mine","placements":[
        {"slot":0,"yaw":0,"pitch":0,"distance":1.6,"width":1.2,"resolution":"large","shape":"normal"},{"slot":1,"yaw":44,"pitch":0,"distance":1.6,"width":1.2,"resolution":"large","shape":"normal"}]}]}
        """.utf8).write(to: folder.appending(path: "layouts.json"))
        let store = LayoutStore(directory: folder)
        XCTAssertNil(store.recoveredFrom)
        XCTAssertEqual(store.selected.placements.map(\.curve), [0, 0])
        store.bendAll(0.5)
        try store.save()
        let again = LayoutStore(directory: folder)
        XCTAssertTrue(again.layouts.allSatisfy { $0.placements.allSatisfy { $0.curve == 0.5 } })
        XCTAssertEqual(again.layouts.count, MonitorLayout.gallery.count + 1)
    }
}
