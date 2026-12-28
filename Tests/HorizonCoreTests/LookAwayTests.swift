import XCTest
@testable import HorizonCore

final class LookAwayTests: XCTestCase {
    /// Runs a path of the head, 100 steps a second, and returns when it was away.
    func away(_ detector: inout LookAway, _ monitors: [LookAway.Monitor]?, usesMac: Bool = false, seconds: Double, from: Double = 0, _ path: (Double) -> (yaw: Double, pitch: Double)) -> [(Double, Bool)] {
        var result: [(Double, Bool)] = []
        for i in 0..<Int(seconds * 100) {
            let t = Double(i) / 100, p = path(t), speed = (path(t + 0.005).pitch - path(t - 0.005).pitch) / 0.01
            result.append((t, detector.update(yaw: p.yaw, pitch: p.pitch, pitchSpeed: speed, monitors: monitors, usesMac: usesMac, at: from + t)))
        }
        return result
    }
    func monitors(_ layout: MonitorLayout, pitch: Double = 0) -> [LookAway.Monitor] {
        var s = SpatialScene(layout: layout, optics: .xreal1S)
        s.place(yaw: 0, pitch: pitch)
        return s.directions
    }
    /// Eased from one pitch to another in 0.4 s, starting at 1 s.
    func nod(_ a: Double, _ b: Double, _ t: Double) -> Double { let x = min(max((t - 1) / 0.4, 0), 1); return a + (b - a) * x * x * (3 - 2 * x) }

    func testLooksDownAtTheMacAndUpAgain() {
        for held in [false, true] {
            var d = LookAway()
            let m = held ? nil : monitors(MonitorLayout.presets[1])
            let down = away(&d, m, seconds: 3) { (0, self.nod(0, -32, $0)) }
            let first = down.first { $0.1 }?.0 ?? 99
            XCTAssertGreaterThan(first, 1.6)
            XCTAssertLessThan(first, 2.1, "held \(held)")
            XCTAssertTrue(down.last!.1)
            // Back before the head has arrived.
            let up = away(&d, m, seconds: 3, from: 3) { (0, self.nod(-32, 0, $0)) }
            XCTAssertLessThan(up.first { !$0.1 }!.0, 1.25, "held \(held)")
            XCTAssertFalse(up.contains { $0.0 > 1.3 && $0.1 })
        }
    }

    func testReadingLowOnTheMonitorsOrTurningBetweenThemIsNotLookingAway() {
        var low = MonitorLayout.presets[1]
        low.placements[2].pitch = -29
        low.placements[3].pitch = -29
        for layout in MonitorLayout.presets + [low] {
            for lift in [-20.0, 0, 15] {
                let m = monitors(layout, pitch: lift)
                // To every monitor's lower edge and from each to each, by the straight way, with a tremor.
                for a in m { for b in m {
                    var d = LookAway()
                    let r = away(&d, m, seconds: 3) { t in
                        let x = min(max((t - 1) / 0.5, 0), 1)
                        return (a.yaw + (b.yaw - a.yaw) * x, a.pitch - a.halfHeight + (b.pitch - b.halfHeight - a.pitch + a.halfHeight) * x + sin(t * 40) * 0.5)
                    }
                    XCTAssertFalse(r.contains { $0.1 }, "\(layout.name) \(lift)")
                } }
            }
        }
        // Reading and nodding while the glasses hold the picture.
        var d = LookAway()
        XCTAssertFalse(away(&d, nil, seconds: 60) { (0, 9 * sin($0)) }.contains { $0.1 })
    }

    func testDoesNotFlickerAtTheEdge() {
        var d = LookAway()
        let r = away(&d, monitors(MonitorLayout.presets[0]), seconds: 20) { (0, -13.6 - 9 - 2 * sin($0 * 5)) }.map(\.1)
        XCTAssertLessThanOrEqual(zip(r, r.dropFirst()).filter { $0 != $1 }.count, 1)
    }

    func testLearnsWhereTheMacIsFromThePointer() {
        let m = monitors(MonitorLayout.presets[0])
        var d = LookAway()
        // Seven degrees under the edge is not clearly away, unless the Mac is known to be there.
        XCTAssertFalse(away(&d, m, seconds: 2) { _ in (0, -21) }.last!.1)
        _ = away(&d, m, usesMac: true, seconds: 4, from: 2) { _ in (0, -23) }
        XCTAssertEqual(try XCTUnwrap(d.macPitch), -23, accuracy: 0.1)
        XCTAssertTrue(away(&d, m, seconds: 2, from: 6) { _ in (0, -21) }.last!.1)
    }

    func testAGlanceDownChangesNothing() {
        for held in [false, true] { for layout in MonitorLayout.presets {
            var d = LookAway()
            // Down in 0.4 s, 0.3 s there, and up again.
            let r = away(&d, held ? nil : monitors(layout), seconds: 4) { t in (0, t < 1.7 ? self.nod(0, -32, t) : self.nod(-32, 0, t - 0.7)) }
            XCTAssertFalse(r.contains { $0.1 }, "\(layout.name) held \(held)")
        } }
        // With the pointer on the Mac it is no glance.
        var d = LookAway()
        XCTAssertLessThan(away(&d, monitors(MonitorLayout.presets[1]), usesMac: true, seconds: 3) { (0, self.nod(0, -32, $0)) }.first { $0.1 }?.0 ?? 99, 1.5)
    }

    func testAMonitorBroughtUpBelowIsNotTheMac() {
        var s = SpatialScene(layout: MonitorLayout.presets[1], optics: .xreal1S), d = LookAway()
        s.place(yaw: 0, pitch: 0)
        s.setFocus(0, head: Angles.orientation(yawDegrees: 0, pitchDegrees: -28), at: 0)
        XCTAssertFalse(away(&d, s.directions, seconds: 5) { _ in (0, -28) }.contains { $0.1 })
        XCTAssertTrue(away(&d, s.directions, seconds: 5, from: 5) { _ in (0, -58) }.last!.1)
        s.clearFocus(at: 1)
        d = LookAway()
        XCTAssertTrue(away(&d, s.directions, seconds: 5) { _ in (0, -40) }.last!.1)
    }
}
