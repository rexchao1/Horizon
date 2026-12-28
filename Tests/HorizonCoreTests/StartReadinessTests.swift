import CoreGraphics
import XCTest
@testable import HorizonCore

final class StartReadinessTests: XCTestCase {
    private let tuning = StartTuning("arrangedQuiet=100,overriddenAfter=200,retries=2")!
    private func place(_ x: CGFloat, pixels: Int = 3840) -> DisplayPlace { .init(bounds: CGRect(x: x, y: 0, width: 1920, height: 1200), pixelsWide: pixels) }

    /// Looks every 10 ms at what `world` shows, arranging when told to. Returns every verdict but `wait`, with its time.
    private func run(_ check: inout ArrangementCheck, until end: Int, _ world: (Int) -> [UInt32: DisplayPlace], arrange: (Int) -> Void = { _ in }) -> [(Int, ArrangementCheck.Verdict)] {
        var seen: [(Int, ArrangementCheck.Verdict)] = []
        for ms in stride(from: 0, through: end, by: 10) {
            let v = check.look(world(ms), at: Double(ms) / 1000)
            if v != .wait, seen.last?.1 != v || v == .arrangeAgain { seen.append((ms, v)) }
            if v == .arrangeAgain {
                arrange(ms)
                check.arranged(check.plan)
            }
        }
        return seen
    }

    func testReadyOnlyOnceThePlanHasHeld() {
        var check = ArrangementCheck(tuning)
        let plan: [UInt32: DisplayPlace] = [1: place(0), 2: place(1920)]
        check.arranged(plan)
        // The change shows after 60 ms, one monitor before the other.
        let seen = run(&check, until: 400) { $0 < 40 ? [1: self.place(0, pixels: 1), 2: self.place(0)] : $0 < 60 ? [1: self.place(0), 2: self.place(0)] : plan }
        XCTAssertEqual(seen.map(\.1), [.asPlanned])
        XCTAssertEqual(seen.first?.0 ?? 0, 160, accuracy: 10)
    }

    func testLateOverrideIsPutRight() {
        var check = ArrangementCheck(tuning)
        let plan: [UInt32: DisplayPlace] = [1: place(0)]
        check.arranged(plan)
        var fixed = Int.max
        // macOS moves it 600 ms in, long after it looked ready; it obeys 50 ms after being asked again.
        let seen = run(&check, until: 1500, { $0 >= 600 && ($0 < fixed || $0 - fixed < 50) ? [1: self.place(5000)] : plan }) { fixed = $0 }
        XCTAssertEqual(seen.map(\.1), [.asPlanned, .arrangeAgain, .asPlanned])
        XCTAssertEqual(fixed, 800, accuracy: 10)
    }

    func testStubbornMacOSIsAcceptedAndMissingDisplayNeverRearranged() {
        var check = ArrangementCheck(tuning)
        check.arranged([1: place(0)])
        XCTAssertEqual(run(&check, until: 3000) { _ in [1: self.place(8)] }.map(\.1), [.arrangeAgain, .arrangeAgain, .accepted])
        // Unplugged: arranging a display that is gone would only fail.
        check = ArrangementCheck(tuning)
        check.arranged([1: place(0), 2: place(1920)])
        XCTAssertTrue(run(&check, until: 3000) { _ in [1: self.place(0)] }.isEmpty)
    }

    func testWrongSharpnessIsNotReady() {
        var check = ArrangementCheck(tuning)
        check.arranged([1: place(0)])
        XCTAssertEqual(run(&check, until: 250) { _ in [1: self.place(0, pixels: 1920)] }.map(\.1), [.arrangeAgain])
    }

    func testTuningTextIsReadWholeOrNotAtAll() {
        XCTAssertEqual(StartTuning(""), StartTuning())
        XCTAssertEqual(StartTuning(StartTuning("creation=single,watch=0")!.description)?.creation, .single)
        for bad in ["creation=fast", "quiet=3", "poll", "watch=-1", "watch=inf"] { XCTAssertNil(StartTuning(bad), bad) }
    }
}
