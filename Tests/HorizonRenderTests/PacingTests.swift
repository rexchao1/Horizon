import Metal
import QuartzCore
import XCTest
@testable import HorizonRender

final class PacingTests: XCTestCase {
    func testNothingIsTriedUnlessAsked() {
        let p = Pacing([:])
        XCTAssertTrue(p.direct == .off && !p.realtime && !p.warm && !p.timed)
        // As it was before there was anything to try.
        XCTAssertEqual(p.adapted(0.005, off: 0.001, period: 1.0 / 120), 0.00501, accuracy: 1e-9)
        XCTAssertEqual(p.adapted(0.003, off: 0, period: 1.0 / 120), 0.003, accuracy: 1e-9)
    }

    /// With pictures that wait for the refresh the start must settle where one in a hundred is late, not half of them.
    func testStartSettlesWhereFewAreLate() {
        for p in [Pacing(["HORIZON_DIRECT": "sync"]), Pacing(["HORIZON_TIMED": "1"])] {
            var margin = 0.005, late = 0, random = SystemRandomNumberGenerator()
            for i in 0..<40_000 {
                let needs = 0.002 + 0.002 * Double.random(in: 0..<1, using: &random), missed = needs > margin
                margin = p.adapted(margin, off: missed ? 1.0 / 120 : 0, period: 1.0 / 120)
                if i >= 20_000, missed { late += 1 }
            }
            XCTAssertEqual(Double(late) / 20_000, 0.01, accuracy: 0.005)
            XCTAssertLessThan(margin, 0.0045)
        }
    }

    func testRealtimeThreadWakesOnTime() {
        let done = expectation(description: "done")
        let thread = Thread {
            XCTAssertTrue(Pacing.makeRealtime(period: 1.0 / 120))
            var late: [Double] = []
            for _ in 0..<50 { let t = CACurrentMediaTime() + 0.004; Pacing.wait(until: t); late.append(CACurrentMediaTime() - t) }
            XCTAssertGreaterThanOrEqual(late.min()!, 0)
            XCTAssertLessThan(late.sorted()[25], 0.001)
            done.fulfill()
        }
        thread.start()
        wait(for: [done], timeout: 5)
    }

    func testWarmerDraws() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let buffer = try XCTUnwrap(Warmer(device: device)?.run())
        buffer.waitUntilCompleted()
        XCTAssertNil(buffer.error)
    }
}
