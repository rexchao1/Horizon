import CoreGraphics
@testable import HorizonCore
import XCTest

final class SessionRulesTests: XCTestCase {
    func testWhoHoldsThePictureStill() {
        func h(_ age: Double?, _ used: Bool, chip: Bool = false, around: Bool = true) -> Holding { Holding(motionAge: age, usedMotion: used, chipHolds: chip, wantsAround: around) }
        XCTAssertTrue(h(0.01, false).isAround)
        XCTAssertFalse(h(nil, true).isAround, "no motion yet")
        XCTAssertTrue(h(1, true).isAround, "a short gap changes nothing")
        XCTAssertFalse(h(1, false).isAround, "motion that comes back must be fresh")
        XCTAssertFalse(h(2, true).usesMotion)
        XCTAssertEqual([h(0.01, true, chip: true).usesMotion, h(0.01, true, chip: true).isAround], [true, false], "never both at once")
        XCTAssertFalse(h(0.01, true, around: false).isAround)
    }

    func testAStuckProcessEndsOnlyWhenItHasTo() {
        func looks(_ gone: Bool, answers: (Int) -> Bool = { _ in false }) -> Int? {
            var w = StuckWatch()
            return (1...200).first { w.shouldEnd(answered: answers($0)) { gone } }
        }
        XCTAssertEqual(looks(true), 8, "4 s without the monitors")
        XCTAssertEqual(looks(false), 40, "20 s in any case")
        XCTAssertNil(looks(true) { $0 % 7 == 0 }, "slow is not stuck")
    }

    func testTheMacsOwnScreenIsTheMainOneAgainWhenTheLidOpens() {
        let mac = CGRect(x: -1512, y: 200, width: 1512, height: 982)
        XCTAssertEqual(Arrangement.shift(anchor: mac, main: 7, glassesAndMonitors: [7, 8]), mac.origin)
        XCTAssertEqual(Arrangement.shift(anchor: mac, main: 3, glassesAndMonitors: [7, 8]), .zero, "another real screen the user chose stays")
        XCTAssertEqual(Arrangement.shift(anchor: nil, main: 7, glassesAndMonitors: [7]), .zero, "lid closed")
    }

    /// `Session` arranges again when the plan is another one, although slots, shapes and resolutions are the same.
    func testMovedMonitorsNeedAnotherArrangement() {
        let mac = CGRect(x: 0, y: 0, width: 1512, height: 982)
        var l = MonitorLayout.presets[1].placements
        let before = Arrangement.plan(placements: l, main: mac)
        l[1].distance *= 1.01
        XCTAssertEqual(Arrangement.plan(placements: l, main: mac), before, "nothing the pointer would notice")
        (l[1].yaw, l[2].yaw) = (l[2].yaw, l[1].yaw)
        (l[1].pitch, l[2].pitch) = (l[2].pitch, l[1].pitch)
        XCTAssertNotEqual(Arrangement.plan(placements: l, main: mac), before)
    }
}
