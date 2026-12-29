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

    /// What someone could have made on purpose, before a hand slipped. All of these are tidy.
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
            ("beside, clearly lower", layout(mon(0, 0, 0), mon(1, 48, -10))),
        ]
        for c in [0.5, 1] { all += all.prefix(15).map { ("\($0.0), curve \(c)", $0.1.bent(c).hung()) } }
        // Rex: the middle one flat, the right ones bent.
        var some = MonitorLayout.three
        some.placements[2].curve = 1
        all.append(("three, right one bent", some.hung()))
        some = all.first { $0.0 == "four in a row" }!.1
        for i in [1, 3] { some.placements[i].curve = 0.5 }
        // Evening the gaps leaves its middle a degree from straight ahead, which may be put right.
        all.append(("four in a row, two bent", some.hung().tidied()))
        some = MonitorLayout.four
        for i in [0, 2] { some.placements[i].curve = 1 }
        all.append(("four, left ones bent", some.hung()))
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

    func testWhatIsTidyStays() {
        for (name, l) in meant { XCTAssertEqual(l.tidied(), l, name) }
    }

    func testSlightlyDisturbedIsRepairedForGoodAndHardlyMoved() {
        var dice = Dice(state: 7)
        func some(_ most: Double) -> Double { Double.random(in: -most...most, using: &dice) }
        for (name, l) in meant { for round in 0..<30 {
            var m = l
            // From hardly to clearly noticeable.
            let k = Double(round % 3 + 1) / 3
            for i in m.placements.indices {
                m.placements[i] = m.placements[i].sized(m.placements[i].size * (1 + some(0.03) * k))
                m.placements[i].yaw += some(1.2) * k
                m.placements[i].pitch += some(1.5) * k
            }
            let t = m.tidied(), what = "\(name), round \(round): \(text(m)) to \(text(t))"
            XCTAssertTrue(t.tidied() == t, "twice, \(what)")
            XCTAssertEqual(t.hung().placements.map(\.yaw).first!, t.placements[0].yaw, accuracy: 0.01, "hangs as tidied, \(what)")
            XCTAssertFalse(coverEachOther(t), "covers, \(what)")
            for (i, (a, b)) in zip(l.placements, t.placements).enumerated() {
                XCTAssertEqual(a.pitch, b.pitch, accuracy: 3, what)
                XCTAssertEqual(a.yaw, b.yaw, accuracy: 5.5, what)
                XCTAssertEqual(a.size, b.size, accuracy: a.size * 0.05, what)
                XCTAssertEqual([a.curve, Double(a.slot)], [b.curve, Double(b.slot)])
                // What was on one line, one above the other or equally large is so again.
                for (c, d) in zip(l.placements, t.placements).dropFirst(i + 1) {
                    if abs(a.pitch - c.pitch) < 0.01 { XCTAssertEqual(b.pitch, d.pitch, accuracy: 0.01, "level, \(what)") }
                    if abs(a.yaw - c.yaw) < 0.01 { XCTAssertEqual(b.yaw, d.yaw, accuracy: 0.01, "above each other, \(what)") }
                    if abs(a.size - c.size) < 0.01 { XCTAssertEqual(b.size, d.size, accuracy: 0.01, "size, \(what)") }
                }
            }
            let was = gaps(l)
            if was.count > 1, l.placements.allSatisfy({ abs($0.pitch - l.placements[0].pitch) < 0.01 }), was.max()! - was.min()! < 0.1 {
                let g = gaps(t)
                XCTAssertLessThan(g.max()! - g.min()!, 0.01, "gaps, \(what)")
            }
        } }
    }

    /// Whatever someone made: it settles, hides nothing and is never worse.
    func testAnythingSettles() {
        var dice = Dice(state: 99)
        func some(_ a: Double, _ b: Double) -> Double { Double.random(in: a...b, using: &dice) }
        for round in 0..<1000 {
            let n = Int.random(in: 2...4, using: &dice)
            var l = MonitorLayout(name: "", placements: (0..<n).map { i in
                mon(i, some(-90, 90), some(-25, 35), some(20, 70), [0, 0, 0.5, 1].randomElement(using: &dice)!, wide: Int.random(in: 0..<6, using: &dice) == 0)
            })
            // As after dragging in the app, where the last one touched makes room.
            l = l.makingRoom(for: Int.random(in: 0..<n, using: &dice)).hung()
            let t = l.tidied()
            XCTAssertTrue(t.tidied() == t, "round \(round): \(text(l)) to \(text(t)) to \(text(t.tidied()))")
            XCTAssertTrue(l.hasCovered || !t.hasCovered, "round \(round)")
        }
    }

    func testClearDifferencesStay() {
        // Lower, smaller and further away on purpose; only the main one is a little off.
        let l = layout(mon(0, 1.2, 0.8), mon(1, -48, -10, 31), mon(2, 55, 0.2))
        let t = l.tidied()
        XCTAssertEqual(t.placements[0].yaw, 0, accuracy: 1e-6)
        XCTAssertEqual(t.placements[0].pitch, 0, accuracy: 1e-6)
        XCTAssertEqual(t.placements[1].size, 31, accuracy: 1e-6)
        XCTAssertLessThan(t.placements[1].pitch, -9)
        XCTAssertGreaterThan(gaps(t)[1], 11)
        XCTAssertLessThan(gaps(t)[0], 13)
    }

    func testOverlapsAndTouchesAreResolved() {
        for (a, b) in [(40.0, 88.0), (43.9, 82.5), (38, 84)] {
            let l = layout(mon(0, 0, 0), mon(1, a, 1), mon(2, b, -1)), t = l.tidied()
            XCTAssertFalse(coverEachOther(t))
            for g in gaps(t) { XCTAssertEqual(g, 2.9, accuracy: 0.6, "\(a) \(b)") }
        }
        let t = layout(mon(0, 0.5, 0), mon(1, -1, 25)).tidied()
        XCTAssertFalse(coverEachOther(t))
        XCTAssertEqual(t.placements[1].pitch, 29, accuracy: 0.2)
        XCTAssertEqual(t.placements[1].yaw, 0, accuracy: 1e-6)
    }

    /// Of a drawing that looked wrong: sizes were made equal, and then two gaps stood out as different.
    func testOneSlipMaySpoilSizesAndGapsTogether() {
        let t = layout(mon(0, 0.8, -0.6), mon(1, -46, 1.8, 42.6), mon(2, 43.6, -2.2, 39.4), mon(3, 4.2, 27.5, 40)).tidied()
        for (a, b) in zip(t.placements, MonitorLayout.threeAndTop.placements) {
            XCTAssertEqual(a.size, b.size, accuracy: 0.1)
            XCTAssertEqual(a.yaw, b.yaw, accuracy: 0.1)
            XCTAssertEqual(a.pitch, b.pitch, accuracy: 1.5)
        }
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
