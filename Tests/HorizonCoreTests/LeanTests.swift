import simd
import XCTest
@testable import HorizonCore

final class LeanTests: XCTestCase {
    private let optics = Optics.xreal1S
    private let ways: [(lean: Double, curve: Double)] = [-20.0, -7, 7, 20].flatMap { l in [0, 0.5, 1].map { (l, $0) } }
    private func panels(_ l: MonitorLayout) -> [PanelState] { SpatialScene(layout: l, optics: optics).panels(at: 5) }
    private func look(_ p: SIMD3<Double>) -> (yaw: Double, pitch: Double) { (atan2(p.x, -p.z) * 180 / .pi, atan2(p.y, hypot(p.x, p.z)) * 180 / .pi) }

    func testTheTopTipsAboutTheMiddleAndNothingElseChanges() {
        for l in MonitorLayout.gallery { for (lean, curve) in ways {
            for (p, plain) in zip(panels(l.bent(curve).leaning(lean)), panels(l.bent(curve))) {
                XCTAssertLessThan(simd_distance(p.point(0, 0), plain.point(0, 0)), 1e-12)
                for x in [-0.5, 0.2, 0.5] { XCTAssertEqual(simd_distance(p.point(x, 0.5), p.point(x, -0.5)), plain.height, accuracy: 1e-12) }
                XCTAssertEqual(simd_distance(p.point(0.5, 0), p.point(-0.5, 0)), simd_distance(plain.point(0.5, 0), plain.point(-0.5, 0)), accuracy: 1e-12)
                // Back is away, and both sides alike: never crooked.
                let far = simd_length(p.point(0, 0.5)) - simd_length(p.point(0, -0.5))
                XCTAssertTrue(lean > 0 ? far > 0.05 : far < -0.05)
                let (a, b) = (p.point(-0.5, 0.5), p.point(0.5, 0.5))
                XCTAssertEqual(simd_length(a), simd_length(b), accuracy: 1e-9)
                XCTAssertEqual(a.y, b.y, accuracy: 1e-9)
                // The drawing's own way there, for a flat one.
                if curve == 0 { let q = p.model * SIMD4(0.5, 0.5, 0, 1); XCTAssertLessThan(simd_distance(SIMD3(q.x, q.y, q.z), b), 1e-12) }
            }
            XCTAssertEqual(panels(l.leaning(0)), panels(l))
        } }
    }

    func testALookMeetsItWhereItIsDrawn() {
        for l in MonitorLayout.gallery { for (lean, curve) in ways { for p in panels(l.bent(curve).leaning(lean)) {
            for x in [-0.49, 0, 0.3, 0.49] { for y in [-0.49, 0.0, 0.49] {
                guard let h = p.hit(p.point(x, y)) else { XCTFail("\(l.name) \(lean) \(curve) \(x) \(y)"); continue }
                XCTAssertEqual(h.x, x, accuracy: 1e-9)
                XCTAssertEqual(h.y, y, accuracy: 1e-9)
            } }
            for q in [(0.51, 0.0), (-0.51, 0.4), (0, 0.51), (0.3, -0.51)] { XCTAssertNil(p.hit(p.point(q.0, q.1))) }
        } } }
    }

    /// What the map, the gaps and looking away go by, against the outline that is drawn.
    func testFootprintIsTheOutline() {
        for shape in Shape.allCases { for pitch in [-25.0, 0, 29] { for (lean, curve) in ways {
            let l = MonitorLayout(name: "", placements: [Placement(slot: 0, yaw: 10, pitch: pitch, shape: shape, curve: curve, lean: lean)]), p = l.placements[0], q = panels(l)[0], f = p.footprint, what = "\(shape) \(pitch) \(lean) \(curve)"
            let top = look(q.point(0, 0.5)).pitch, bottom = look(q.point(0, -0.5)).pitch
            XCTAssertEqual(f.pitch + f.halfHeight, top, accuracy: 1e-6, what)
            XCTAssertEqual(f.pitch - f.halfHeight, bottom, accuracy: 1e-6, what)
            XCTAssertEqual(f.halfWidth, max(look(q.point(0.5, 0.5)).yaw, look(q.point(0.5, -0.5)).yaw) - 10, accuracy: 1e-6, what)
            let d = SpatialScene(layout: l, optics: optics).directions[0]
            XCTAssertEqual(d.pitch - d.halfHeight, bottom, accuracy: 1e-6, what)
            XCTAssertEqual(d.pitch + d.halfHeight, top, accuracy: 1e-6, what)
        } } }
    }

    private func coverEachOther(_ l: MonitorLayout) -> Bool {
        let all = panels(l), edge = (0...30).flatMap { i -> [(Double, Double)] in let x = Double(i) / 30 - 0.5; return [(x, -0.5), (x, 0.5), (-0.5, x), (0.5, x)] }
        return all.contains { a in all.contains { b in b.slot != a.slot && edge.contains { b.hit(a.point($0.0, $0.1)) != nil } } }
    }

    func testLeaningNeighboursNeverCoverEachOther() {
        for l in MonitorLayout.gallery { for (lean, curve) in ways {
            for pattern in 1..<(1 << l.placements.count) {
                var m = l.bent(curve)
                for i in m.placements.indices where pattern & (1 << i) != 0 { m.placements[i].lean = pattern % 3 == 0 && i % 2 == 1 ? -lean : lean }
                let h = m.hung(), what = "\(l.name) \(lean) \(curve) \(pattern)"
                XCTAssertFalse(coverEachOther(h), what)
                for (a, b) in zip(h.placements, h.hung().placements) { XCTAssertEqual(a.yaw, b.yaw, accuracy: 1e-5, what); XCTAssertEqual(a.pitch, b.pitch, accuracy: 1e-5, what) }
                XCTAssertEqual(h.placements.map(\.lean), m.placements.map(\.lean))
                // Tidy up keeps it, and has nothing to do.
                let t = h.tidied()
                XCTAssertEqual(t.placements.map(\.lean), m.placements.map(\.lean))
                XCTAssertTrue(t == h, "tidied, \(what)")
                for p in h.placements { for size in [25.0, 60] {
                    var g = h
                    g.placements[g.placements.firstIndex { $0.slot == p.slot }!] = p.sized(size)
                    XCTAssertFalse(coverEachOther(g.makingRoom(for: p.slot)), "\(what), monitor \(p.slot + 1) at \(size)")
                } }
            }
        } }
    }

    func testMessesWithLeaningMonitorsBecomeNeat() {
        let messes = TidySheet.messes, lock = NSLock()
        nonisolated(unsafe) var wrong: [String] = []
        DispatchQueue.concurrentPerform(iterations: messes.count) { n in
            var l = messes[n].1
            for i in l.placements.indices { l.placements[i].lean = [20.0, -15, 0, 8][(i + n) % 4] }
            l = l.hung()
            let t = l.tidied()
            var why: [String] = []
            if t == l { why.append("left alone") }
            if t.tidied() != t { why.append("not settled") }
            if coverEachOther(t) { why.append("covers") }
            if zip(t.placements, l.placements).contains(where: { $0.lean != $1.lean || $0.curve != $1.curve }) { why.append("lean lost") }
            if !why.isEmpty { lock.withLock { wrong.append("\(messes[n].0): \(why) \(t.placements)") } }
        }
        XCTAssertEqual(wrong, [])
    }

    func testNothingInViewIsCalledHidden() {
        for l in [MonitorLayout.three, .four, .ultrawide] { for (lean, curve) in ways where abs(lean) == 20 { for p in panels(l.bent(curve).leaning(lean)) {
            for yaw in stride(from: -180.0, to: 180, by: 18) { for pitch in [-40.0, -15, 0, 15, 40] {
                let head = Angles.orientation(yawDegrees: yaw, pitchDegrees: pitch)
                let isSeen = (-8...8).contains { i in (-8...8).contains { j in
                    p.hit(head.act(SIMD3(Double(i) / 8 * optics.halfTangents.x, Double(j) / 8 * optics.halfTangents.y, -1))) != nil
                } }
                if isSeen { XCTAssertEqual(SpatialScene.visibility(of: p, head: head, optics: optics), .visible, "\(l.name) \(lean) \(curve) \(yaw) \(pitch)") }
            } }
        } } }
    }

    func testFocusFacesTheWearerAndTheMarkFits() {
        var s = SpatialScene(layout: MonitorLayout.three.leaning(20), optics: optics)
        s.setFocus(1, head: Angles.orientation(yawDegrees: 0, pitchDegrees: 0), at: 10)
        XCTAssertEqual(s.panels(at: 12).last!.slot, 1)
        XCTAssertEqual(s.panels(at: 12).last!.lean, 0)
        XCTAssertTrue((1...19).contains(s.panels(at: 10.12).last { $0.slot == 1 }!.lean))
        s.clearFocus(at: 13)
        XCTAssertTrue(s.panels(at: 15).allSatisfy { $0.lean == 20 })
        for (lean, curve) in ways {
            let p = Placement(slot: 0, yaw: 0, pitch: 0, curve: curve, lean: lean).sized(Placement.fittingSize(curve: curve, lean: lean))
            let q = panels(MonitorLayout(name: "", placements: [p]))[0]
            for c in q.corners { XCTAssertTrue(abs(c.x / -c.z) <= optics.halfTangents.x + 1e-6 && abs(c.y / -c.z) <= optics.halfTangents.y + 1e-6, "\(lean) \(curve)") }
            XCTAssertGreaterThan(p.size, 35)
        }
    }

    func testItGlidesAndFollowsASlider() {
        var s = SpatialScene(layout: .one, optics: optics)
        s.show(MonitorLayout.one.leaning(1), .live, havePictures: false, at: 10)
        XCTAssertEqual(s.panels(at: 10)[0].lean, 1, "a small step at once")
        s.show(MonitorLayout.one.leaning(-15), .calm, havePictures: false, at: 11)
        XCTAssertTrue((-14 ... -1).contains(s.panels(at: 11.2)[0].lean))
        XCTAssertTrue(s.isAnimating(at: 11.2))
        XCTAssertEqual(s.panels(at: 12)[0].lean, -15)
    }

    func testFiles() throws {
        let old = #"{"slot":1,"yaw":44,"pitch":0,"distance":1.6,"width":1.2,"resolution":"large","shape":"normal","curve":0.5}"#
        XCTAssertEqual(try JSONDecoder().decode(Placement.self, from: Data(old.utf8)).lean, 0)
        var p = Placement(slot: 0, yaw: 0, pitch: 0, lean: -12)
        XCTAssertEqual(try JSONDecoder().decode(Placement.self, from: JSONEncoder().encode(p)), p)
        p.lean = 90
        XCTAssertEqual(p.clamped().lean, 20)
        p.lean = .nan
        XCTAssertEqual(p.clamped().lean, 0)
    }
}
