import XCTest
@testable import HorizonGlasses
import HorizonGlassesSimulator

private final class Gestures: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [ButtonGesture] = []
    func add(_ g: ButtonGesture) { lock.withLock { list.append(g) } }
    var all: [ButtonGesture] { lock.withLock { list } }
}

final class GlassesControlTests: XCTestCase {
    private var glasses: FakeGlasses!
    private var control: GlassesControl!
    private let gestures = Gestures()
    private static let products = Bundle(for: GlassesControlTests.self).bundleURL.deletingLastPathComponent()
    private static let guardian = products.appendingPathComponent("horizon-guardian")

    override func setUp() {
        glasses = FakeGlasses()
        control = make()
    }

    override func tearDown() {
        control.stop()
        glasses.shutDown()
    }

    private func make(guardian: URL? = GlassesControlTests.guardian) -> GlassesControl {
        let c = GlassesControl(endpoint: .init(host: "127.0.0.1", port: glasses.port), guardian: guardian, onButton: { [gestures] in gestures.add($0) })
        c.timing.answer = 0.3
        c.timing.refresh = 0.3
        c.timing.giveBackAgain = 0.2
        return c
    }

    private func wait(_ what: String, _ seconds: Double = 10, line: UInt = #line, until ok: () -> Bool) {
        let end = Date() + seconds
        while !ok() {
            guard Date() < end else { return XCTFail("Never happened: \(what)", line: line) }
            usleep(5000)
        }
    }

    private func takeOver() {
        control.start()
        control.takeOverButtons()
        wait("takeover") { control.state.buttons == .horizon }
    }

    func testReadsStateAndChangesNothing() {
        control.start()
        wait("a second round of questions") { glasses.calls.filter { $0.type == 10421 }.count >= 2 }
        let s = control.state
        XCTAssertEqual(s.link, .connected)
        XCTAssertEqual(s.firmware, "1.2.3")
        XCTAssertEqual([s.is3D, s.isUltrawide, s.anchorOn, s.follow], [false, false, false, true])
        XCTAssertNil(s.trackingConflict)
        XCTAssertGreaterThan(glasses.heartbeats, 2)
        control.stop()
        XCTAssertEqual(control.state, .init())
        XCTAssertTrue(Set(glasses.calls.map(\.type)).isSubset(of: [0x271D, 0x271F, 10273, 10277, 10404, 10421, 10011, 10022, 10271, 0x28A6, 10246, 10008, 10121, 10218, 0x289C, 0x289D, 0x289F, 0x28A0]))
    }

    func testDeadConnectionIsReplaced() {
        control.timing.answer = 0.1
        control.start()
        wait("answers") { control.state.follow == true }
        glasses.silence()
        wait("a second connection") { glasses.connections >= 2 }
    }

    func testTrackingConflictFollowsTheGlasses() {
        glasses.split(into: 1)
        glasses.on(10404, .value([0x10, 1]))
        control.start()
        // Spatial Anchor says nothing about the glasses' mode, which here is Follow.
        wait("both") { control.state.anchorOn == true && control.state.follow == true }
        XCTAssertNil(control.state.trackingConflict)
        XCTAssertEqual(control.state.holdsPicture, false)
        // It counts only if they do not name the mode, as a 1S did when asked the wrong way.
        glasses.on(10421, .refuse)
        wait("spatial anchor") { control.state.trackingConflict?.contains("anchor") == true && control.state.holdsPicture == true }
        glasses.on(10421, .value([0x10, 1]))
        glasses.on(10404, .value([]))
        glasses.on(10277, .value([0x10, 1]))
        wait("ultrawide conflict") { control.state.trackingConflict?.contains("Ultrawide") == true }
        glasses.on(10277, .value([]))
        glasses.on(10421, .value([]))
        wait("Anchor") { control.state.trackingConflict?.contains("anchor") == true && control.state.holdsPicture == true && control.state.follow == false }
        glasses.on(10421, .value([0x10, 2]))
        wait("Side View") { control.state.trackingConflict?.contains("Side View") == true && control.state.holdsPicture == false }
    }

    func testRefusedAndUnansweredBecomeNil() {
        control.timing.answer = 0.1
        glasses.on(10404, .refuse)
        glasses.on(10277, .silent)
        control.start()
        wait("the last question") { control.state.follow == true }
        XCTAssertNil(control.state.anchorOn)
        XCTAssertNil(control.state.isUltrawide)
        XCTAssertEqual(control.state.is3D, false)
        XCTAssertEqual(control.state.link, .connected)
        XCTAssertEqual(glasses.connections, 1)
    }

    func testSilentGlassesKeepTheirButtons() {
        control.timing.answer = 0.1
        glasses.silence()
        control.start()
        control.takeOverButtons()
        wait("giving up") { control.state.buttonsProblem != nil }
        XCTAssertEqual(control.state.link, .connected)
        XCTAssertEqual(control.state.buttons, .glasses)
        XCTAssertEqual(glasses.sceneModes, [])
    }

    func testReconnectsAfterADrop() {
        control.start()
        wait("firmware") { control.state.firmware != nil }
        glasses.drop()
        wait("loss") { control.state.firmware == nil }
        wait("second connection") { control.state.firmware != nil }
        XCTAssertEqual(glasses.connections, 2)
    }

    func testButtonsWorkAndAreRestoredOnStop() {
        control.start()
        wait("firmware") { control.state.firmware != nil }
        glasses.press(4, down: true)
        glasses.press(4, down: false)
        control.setDoublePressButtons([.bottom])
        control.takeOverButtons()
        wait("takeover") { control.state.buttons == .horizon }
        XCTAssertEqual(gestures.all, [], "presses the glasses handle themselves are not reported")

        glasses.press(2, down: true)
        glasses.press(2, down: false)
        wait("short") { gestures.all.count == 1 }
        for down in [true, false, true, false] { glasses.press(1, down: down) }
        wait("double") { gestures.all.count == 2 }
        glasses.press(3, down: true)
        wait("long") { gestures.all.count == 3 }
        XCTAssertEqual(gestures.all, [.init(.frontRocker, .short), .init(.bottom, .double), .init(.backRocker, .long)])

        control.stop()
        XCTAssertEqual(glasses.sceneModes, [1, 0])
        usleep(500_000)
        XCTAssertEqual(glasses.sceneModes, [1, 0], "a guardian told done does nothing")
        XCTAssertEqual(glasses.connections, 1)
    }

    func testGiveBackAndTakeAgain() {
        takeOver()
        control.giveBackButtons()
        wait("give back") { control.state.buttons == .glasses }
        control.takeOverButtons()
        wait("takeover") { control.state.buttons == .horizon }
        XCTAssertEqual(glasses.sceneModes, [1, 0, 1])
    }

    func testUnconfirmedTakeoverIsUndone() {
        glasses.on(0x2829, .silent)
        control.start()
        control.takeOverButtons()
        wait("repeated give back") { glasses.sceneModes.count >= 3 }
        XCTAssertEqual(control.state.buttons, .givingBack)
        XCTAssertNotNil(control.state.buttonsProblem)
        glasses.on(0x2829, .value([]))
        wait("give back") { control.state.buttons == .glasses }
        XCTAssertEqual(glasses.sceneModes.first, 1)
        XCTAssertEqual(Set(glasses.sceneModes.dropFirst()), [0])
    }

    func testRefusedTakeoverSettles() {
        glasses.on(0x2829, .refuse)
        control.start()
        control.takeOverButtons()
        wait("refusal") { control.state.buttonsProblem != nil && control.state.buttons == .glasses }
        XCTAssertEqual(glasses.sceneModes, [1, 0])
    }

    func testLostConnectionGivesTheButtonsBackOnTheNext() {
        takeOver()
        glasses.drop()
        wait("give back") { glasses.sceneModes == [1, 0] }
        wait("settled") { control.state.buttons == .glasses && control.state.link == .connected }
        XCTAssertNotNil(control.state.buttonsProblem)
    }

    func testNoTakeoverWithoutAGuardian() {
        for bad in [nil, URL(fileURLWithPath: "/nonexistent"), URL(fileURLWithPath: "/usr/bin/true")] {
            let c = make(guardian: bad)
            c.start()
            c.takeOverButtons()
            wait("refusal") { c.state.buttonsProblem != nil }
            XCTAssertEqual(c.state.buttons, .glasses)
            c.stop()
        }
        XCTAssertEqual(glasses.sceneModes, [])
    }

    func testOneShotWrites() {
        control.start()
        wait("connected") { control.state.link == .connected }
        control.follow()
        control.recentreCanvas()
        wait("both") { glasses.calls.contains { $0.type == 10284 } && glasses.calls.contains { $0.type == 10279 } }
        XCTAssertEqual(glasses.calls.first { $0.type == 10284 }?.body, [0x1A, 2, 8, 1])
    }

    func testGuardianTakesOverWhenStopIsNotConfirmed() {
        takeOver()
        glasses.on(0x2829, .silent)
        control.stop()
        XCTAssertEqual(glasses.sceneModes, [1, 0])
        glasses.on(0x2829, .value([]))
        wait("the guardian") { glasses.sceneModes.count >= 3 }
        XCTAssertEqual(glasses.sceneModes.last, 0)
        XCTAssertGreaterThanOrEqual(glasses.connections, 2)
    }

    func testGuardianRestoresAfterItsParentIsKilled() throws {
        let app = Process()
        app.executableURL = Self.products.appendingPathComponent("HorizonGlassesTestHost")
        app.arguments = [String(glasses.port), Self.guardian.path]
        try app.run()
        defer { if app.isRunning { kill(app.processIdentifier, SIGKILL) } }
        wait("takeover") { glasses.sceneModes == [1] }
        glasses.on(0x2829, .refuse) // The guardian must not settle for a no.
        kill(app.processIdentifier, SIGKILL)
        app.waitUntilExit()
        XCTAssertEqual(app.terminationReason, .uncaughtSignal)
        wait("two tries") { glasses.sceneModes.count >= 3 }
        glasses.on(0x2829, .value([]))
        let refused = glasses.sceneModes.count
        wait("the give back") { glasses.sceneModes.count > refused }
        XCTAssertEqual(Set(glasses.sceneModes.dropFirst()), [0])
        let after = glasses.sceneModes.count
        usleep(1_200_000)
        XCTAssertEqual(glasses.sceneModes.count, after, "it stops once the glasses have said yes")
    }

    func testGuardianArguments() {
        XCTAssertEqual(GuardianMain.endpoint([]), .glasses)
        XCTAssertEqual(GuardianMain.endpoint(["--host", "127.0.0.1", "--port", "7"]), .init(host: "127.0.0.1", port: 7))
        XCTAssertNil(GuardianMain.endpoint(["--port", "x"]))
        XCTAssertNil(GuardianMain.endpoint(["--host"]))
        XCTAssertNil(GuardianMain.endpoint(["--other", "1"]))
    }
}
