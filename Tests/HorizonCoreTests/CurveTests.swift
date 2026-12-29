import simd
import XCTest
@testable import HorizonCore

final class CurveTests: XCTestCase {
    let optics = Optics.xreal1S
    let strengths = [0.0, 0.25, 0.5, 0.85, 1]

    private func panels(_ l: MonitorLayout, _ curve: Double, focus: Int? = nil) -> [PanelState] {
        var s = SpatialScene(layout: l, optics: optics)
        s.curve = curve
        if let focus { s.setFocus(focus, head: Angles.orientation(yawDegrees: 0, pitchDegrees: 0), at: 0) }
        return s.panels(at: 5)
    }

    func testTheMiddleStaysAndAtFullCurveEveryColumnIsEquallyFarAndWide() {
        for l in [MonitorLayout.one, .ultrawide, .four] {
            for c in strengths { for (p, flat) in zip(panels(l, c), panels(l, 0)) {
                XCTAssertLessThan(simd_distance(p.point(0, 0), flat.point(0, 0)), 1e-12)
                XCTAssertEqual(simd_distance(p.point(0, 0.5), p.point(0, -0.5)), flat.height, accuracy: 1e-12)
                // The length along the arc stays: a hundredth of the width is as long at the edge as in the middle.
                XCTAssertEqual(simd_distance(p.point(0.49, 0), p.point(0.5, 0)), flat.width / 100, accuracy: 1e-5)
            } }
            for p in panels(l, 1) { for x in stride(from: -0.5, through: 0.5, by: 0.1) { XCTAssertEqual(simd_length(p.point(x, 0)), p.distance, accuracy: 1e-9) } }
        }
        let wide = MonitorLayout.ultrawide.placements[0]
        XCTAssertEqual(Curve.edgeLetters(width: wide.width, distance: wide.distance, curve: 1), 1, accuracy: 1e-4)
        XCTAssertLessThan(Curve.edgeLetters(width: wide.width, distance: wide.distance, curve: 0), 0.66)
        XCTAssertEqual(MonitorLayout.one.suggestedCurve, 0.5)
        XCTAssertEqual(MonitorLayout.ultrawide.suggestedCurve, 0.85)
    }

    func testALookMeetsTheMonitorWhereItIsDrawn() {
        for l in MonitorLayout.gallery { for c in strengths { for p in panels(l, c) {
            for x in [-0.49, -0.2, 0, 0.3, 0.49] { for y in [-0.49, 0.0, 0.49] {
                guard let h = p.hit(p.point(x, y)) else { XCTFail("\(l.name) \(c) \(x) \(y)"); continue }
                XCTAssertEqual(h.x, x, accuracy: 1e-9)
                XCTAssertEqual(h.y, y, accuracy: 1e-9)
            } }
            XCTAssertNil(p.hit(p.point(0.51, 0)))
            XCTAssertNil(p.hit(p.point(0, -0.51)))
        } } }
    }

    /// As the eye sees it, by a net of looks through each monitor.
    private func coverEachOther(_ l: MonitorLayout, _ c: Double) -> Bool {
        let all = panels(l, c)
        return all.contains { a in all.contains { b in
            b.slot != a.slot && (0...40).contains { i in (0...40).contains { j in b.hit(a.point(Double(i) / 40 - 0.5, Double(j) / 40 - 0.5)) != nil } }
        } }
    }

    func testBentMonitorsNeverCoverEachOther() {
        for l in MonitorLayout.gallery { for c in strengths {
            let hung = l.hung(curve: c)
            XCTAssertFalse(coverEachOther(hung, c), "\(l.name) at \(c)")
            // Hanging again what hangs changes nothing, or every edit would push them further.
            for (a, b) in zip(hung.placements, hung.hung(curve: c).placements) { XCTAssertEqual(a.yaw, b.yaw, accuracy: 1e-5, l.name); XCTAssertEqual(a.pitch, b.pitch, accuracy: 1e-5, l.name) }
            for p in l.placements { for size in [20.0, 41, 70] {
                var m = hung
                m.placements[m.placements.firstIndex { $0.slot == p.slot }!] = p.sized(size)
                XCTAssertFalse(coverEachOther(m.makingRoom(for: p.slot, curve: c), c), "\(l.name), monitor \(p.slot + 1) at \(size), curve \(c)")
                // Made while flat, then bent.
                var f = l
                f.placements[f.placements.firstIndex { $0.slot == p.slot }!] = p.sized(size)
                XCTAssertFalse(coverEachOther(f.makingRoom(for: p.slot).hung(curve: c), c), "\(l.name), monitor \(p.slot + 1) at \(size), then curve \(c)")
            } }
        } }
        for l in MonitorLayout.gallery { XCTAssertEqual(l.hung(curve: 0), l) }
    }

    func testNothingInViewIsCalledHidden() {
        for l in [MonitorLayout.three, .four, .ultrawide] { for c in [0.5, 1] { for p in panels(l, c) {
            for yaw in stride(from: -180.0, to: 180, by: 9) { for pitch in [-40.0, -15, 0, 15, 40] {
                let head = Angles.orientation(yawDegrees: yaw, pitchDegrees: pitch)
                let isSeen = (-8...8).contains { i in (-8...8).contains { j in
                    p.hit(head.act(SIMD3(Double(i) / 8 * optics.halfTangents.x, Double(j) / 8 * optics.halfTangents.y, -1))) != nil
                } }
                if isSeen { XCTAssertEqual(SpatialScene.visibility(of: p, head: head, optics: optics), .visible, "\(l.name) \(c) \(yaw) \(pitch)") }
            } }
        } } }
    }

    func testAFocusedMonitorFitsTheViewAtAnyCurve() {
        for c in strengths {
            let p = panels(.one, c, focus: 0)[0]
            for q in p.corners {
                XCTAssertLessThanOrEqual(abs(q.x / -q.z), optics.halfTangents.x + 1e-6, "curve \(c)")
                XCTAssertLessThanOrEqual(abs(q.y / -q.z), optics.halfTangents.y + 1e-6, "curve \(c)")
            }
        }
    }
}
