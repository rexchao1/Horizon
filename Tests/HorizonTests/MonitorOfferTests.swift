import CVirtualDisplay
import HorizonCore
import HorizonSystem
import XCTest

/// A wrong answer here crashes WindowServer and ends the user's login session. Only asks, never makes a display.
final class MonitorOfferTests: XCTestCase {
    private func refusal(_ sizes: [(Int, Int)], hiDPI: Bool) -> String? {
        HZVirtualDisplay.refusal(forSizes: sizes.map { NSValue(size: NSSize(width: $0.0, height: $0.1)) }, hiDPI: hiDPI)
    }

    func testWhatCrashedMacOSIsRefused() {
        XCTAssertNotNil(refusal([(3840, 1080), (1920, 1200)], hiDPI: false))
        XCTAssertNotNil(refusal([(3840, 1080)], hiDPI: false))
        XCTAssertNotNil(refusal([(1920, 1200), (3840, 1080)], hiDPI: true))
        XCTAssertNotNil(refusal([(1920, 1200), (16, 10)], hiDPI: true))
        XCTAssertNotNil(refusal([(1920, 1200), (19200, 12000)], hiDPI: true))
        XCTAssertNotNil(refusal([], hiDPI: true))
    }

    func testEveryMonitorTheAppCanAskForIsAllowed() {
        for resolution in Resolution.allCases { for shape in Shape.allCases { for sharp in [true, false] {
            let r = VirtualMonitors.Request(slot: 0, resolution: resolution, shape: shape, sharp: sharp), offer = VirtualMonitors.offer(r)
            XCTAssertNil(HZVirtualDisplay.refusal(forSizes: offer.sizes, hiDPI: offer.hiDPI), "\(r)")
            XCTAssertEqual(offer.sizes.count, Resolution.allCases.count)
        } } }
    }
}
