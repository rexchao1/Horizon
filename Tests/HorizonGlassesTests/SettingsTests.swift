import XCTest
@testable import HorizonGlasses
import HorizonGlassesSimulator

/// Settings against a simulated 1S: what the user sets stays, what Horizon borrows is put back.
final class SettingsTests: XCTestCase {
    private var glasses: FakeGlasses!
    private var control: GlassesControl!
    private static let products = Bundle(for: SettingsTests.self).bundleURL.deletingLastPathComponent()
    private static let guardian = products.appendingPathComponent("horizon-guardian")
    private let tint = Int(ControlWire.Setting.tint.rawValue), brightness = Int(ControlWire.Setting.brightness.rawValue)
    private let ultrawide = Int(ControlWire.Setting.ultrawide.rawValue)

    override func setUp() {
        glasses = FakeGlasses()
        glasses.use(FakeGlasses.settings1S)
        glasses.turn(tint, to: 2)
        control = make()
    }

    override func tearDown() {
        control.stop()
        let never = [10079, 10325, 10326, 10327, 10328, 10001, 10034, 10035, 10234, 10235, 10092]
        XCTAssertTrue(Set(glasses.calls.map(\.type)).isDisjoint(with: never))
        glasses.shutDown()
    }

    private func make() -> GlassesControl {
        let c = GlassesControl(endpoint: .init(host: "127.0.0.1", port: glasses.port), guardian: Self.guardian)
        c.timing.answer = 0.3
        c.timing.refresh = 0.3
        c.timing.giveBackAgain = 0.2
        c.timing.busy = 0.05
        c.timing.moving = 0.1
        return c
    }

    private func wait(_ what: String, _ seconds: Double = 10, line: UInt = #line, until ok: () -> Bool) {
        let end = Date() + seconds
        while !ok() {
            guard Date() < end else { return XCTFail("Never happened: \(what)", line: line) }
            usleep(2000)
        }
    }

    private func connect() {
        control.start()
        wait("every setting") { control.state.settings.count == ControlWire.Setting.allCases.count && control.state.ranges.count == 2 }
    }
    private func written(_ type: Int) -> Int { glasses.calls.filter { $0.type == type }.count }

    func testReadsEverything() {
        connect()
        let s = control.state
        XCTAssertEqual(s.settings, [.brightness: 5, .tint: 2, .colourTemperature: 4, .ultrawide: 0, .stabilizer: 0, .autoOff: 2,
                                    .sleepsWhenTakenOff: 1, .sideBySide: 0, .spaceMode: 1, .screenSize: 100, .screenDistance: 40])
        XCTAssertEqual(s.ranges, [.screenSize: 80...130, .screenDistance: 10...100])
        XCTAssertEqual([s.chipTemperature, s.speakerVolume], [46, 100])
        glasses.turn(0, to: 58)
        wait("a new temperature") { control.state.chipTemperature == 58 }
        glasses.turn(brightness, to: 9)
        wait("a change in the glasses' menu") { control.state.settings[.brightness] == 9 }
    }

    func testSliderSendsOnlyTheLatestOneAtATime() {
        connect()
        var last = 0
        for i in 0..<2000 { last = control.set(.brightness, to: i % 10) }
        wait("the last one") { control.state.settled[.brightness] == last }
        XCTAssertEqual(control.state.settings[.brightness], 9)
        XCTAssertEqual(glasses.value(brightness), 9)
        XCTAssertLessThan(written(brightness), 1000)
        control.stop()
        XCTAssertEqual(glasses.value(brightness), 9, "what the user sets stays")
    }

    func testRefusedAndUnknownSettingsSettle() {
        connect()
        glasses.on(brightness, .refuse)
        let a = control.set(.brightness, to: 1)
        wait("correction") { control.state.settled[.brightness] == a }
        XCTAssertEqual(control.state.settings[.brightness], 5)
        // Older firmware has no screen size.
        glasses.on(0x289D, .refuse)
        wait("gone") { control.state.settings[.screenSize] == nil }
        let b = control.set(.screenSize, to: 110)
        wait("settled") { control.state.settled[.screenSize] == b }
        XCTAssertEqual(written(0x289E), 0)
    }

    func testBusyAfterUltrawide() {
        glasses.busyFor = 0.6
        connect()
        control.set(.ultrawide, to: 1)
        let size = control.set(.screenSize, to: 130), bright = control.set(.brightness, to: 8)
        wait("brightness, which need not wait") { control.state.settled[.brightness] == bright }
        XCTAssertNotEqual(control.state.settled[.screenSize], size)
        wait("size") { control.state.settled[.screenSize] == size }
        XCTAssertEqual(control.state.settings[.ultrawide], 1)
        wait("the limits of Ultrawide") { control.state.ranges[.screenSize] == 85...120 }
        control.set(.screenSize, to: 130)
        wait("held to them") { control.state.settings[.screenSize] == 120 }

        let times = written(ultrawide)
        let again = control.set(.ultrawide, to: 1)
        wait("settled") { control.state.settled[.ultrawide] == again }
        XCTAssertEqual(written(ultrawide), times, "already on: sending it again would change its shape")
    }

    func testBusyForeverIsGivenUp() {
        glasses.busyFor = 60
        control.timing.busyLimit = 0.5
        connect()
        control.set(.ultrawide, to: 1)
        wait("on") { control.state.settings[.ultrawide] == 1 }
        let t = control.set(.ultrawide, to: 0)
        wait("given up") { control.state.settled[.ultrawide] == t }
        XCTAssertEqual(control.state.settings[.ultrawide], 1)
    }

    func testDistanceChangesSizeIn2D() {
        connect()
        control.set(.screenDistance, to: 80)
        wait("both") { control.state.settings[.screenDistance] == 80 && control.state.settings[.screenSize] == 50 }
    }

    func testBorrowAndGiveBack() {
        control.start()
        control.borrow(.tint, to: 0) // Before the glasses have said anything.
        wait("borrowed") { control.state.settings[.tint] == 0 }
        XCTAssertEqual(control.state.borrowed, [.tint: 2])
        control.borrow(.tint, to: 1)
        wait("changed") { control.state.settings[.tint] == 1 }
        control.giveBack(.tint)
        wait("given back") { control.state.settings[.tint] == 2 && control.state.borrowed.isEmpty }
        for _ in 0..<20 { control.borrow(.tint, to: 0); control.giveBack(.tint) }
        control.borrow(.brightness, to: 2)
        wait("brightness") { control.state.settings[.brightness] == 2 }
        XCTAssertEqual(glasses.value(tint), 2)
        control.stop()
        XCTAssertEqual([glasses.value(tint), glasses.value(brightness)], [2, 5], "stop puts it back")
        XCTAssertEqual(glasses.connections, 1, "without the guardian")
    }

    private let mode = Int(ControlWire.Setting.spaceMode.rawValue), size = Int(ControlWire.Setting.screenSize.rawValue)

    func testFollowAtFullSizeAndBack() {
        glasses.turn(mode, to: 0)
        glasses.turn(size, to: 0.96)
        connect()
        XCTAssertEqual(control.state.holdsPicture, true)
        control.borrow(.spaceMode, to: 1)
        control.borrow(.screenSize, to: 100)
        wait("both") { control.state.settings[.spaceMode] == 1 && control.state.settings[.screenSize] == 100 }
        XCTAssertEqual(control.state.holdsPicture, false)
        control.stop()
        XCTAssertEqual(glasses.value(mode), 0)
        XCTAssertEqual(glasses.value(size)!, 0.96, accuracy: 0.001)
    }

    func testAPressBackToAnchorIsSeenSoonAndStands() {
        glasses.turn(mode, to: 0)
        control.timing.refresh = 60
        connect()
        control.borrow(.spaceMode, to: 1)
        wait("Follow") { control.state.settings[.spaceMode] == 1 }
        glasses.turn(mode, to: 0)
        glasses.press(1, down: true); glasses.press(1, down: false)
        wait("Anchor", 2) { control.state.settings[.spaceMode] == 0 && control.state.borrowed.isEmpty }
        control.stop()
        XCTAssertEqual(glasses.value(mode), 0)
    }

    /// Whatever they are in, Follow is what is needed.
    func testFollowIsSentToGlassesThatDoNotNameTheirMode() {
        glasses.on(10421, .refuse)
        control.start()
        control.borrow(.spaceMode, to: 1)
        wait("Follow") { written(mode) == 1 }
        usleep(500_000)
        XCTAssertEqual(written(mode), 1, "once")
        XCTAssertEqual(glasses.calls.first { $0.type == mode }?.body, [0x1A, 2, 8, 1])
    }

    /// There a press can bring Anchor unseen, and then both would turn the picture.
    func testAPressOnGlassesThatDoNotNameTheirModeBringsFollowBack() {
        glasses.on(10421, .refuse)
        glasses.on(10404, .value([0x10, 1])) // Spatial Anchor, which is not their mode.
        control.start()
        control.borrow(.spaceMode, to: 1)
        wait("Follow") { control.state.followSent }
        XCTAssertEqual(control.state.holdsPicture, false)
        glasses.press(1, down: true); glasses.press(1, down: false)
        wait("Follow again") { written(mode) == 2 }
        control.giveBack(.spaceMode)
        wait("over") { !control.state.followSent }
        glasses.press(1, down: true); glasses.press(1, down: false)
        usleep(400_000)
        XCTAssertEqual(written(mode), 2, "without a session they are left alone")
    }

    /// The glasses keep a size for each kind of picture.
    func testUltrawideDoesNotLoseTheSizeOf2D() {
        glasses.turn(size, to: 0.8)
        connect()
        control.borrow(.screenSize, to: 100)
        wait("borrowed") { control.state.settings[.screenSize] == 100 }
        usleep(400_000)
        glasses.turn(ultrawide, to: 1); glasses.turn(size, to: 0.96)
        wait("Ultrawide") { control.state.isUltrawide == true && control.state.settings[.screenSize] == 96 }
        control.giveBack(.screenSize)
        usleep(500_000)
        XCTAssertEqual(glasses.value(size)!, 0.96, accuracy: 0.001, "that of Ultrawide is left alone")
        glasses.turn(size, to: 1); glasses.turn(ultrawide, to: 0)
        wait("theirs again") { abs(glasses.value(size)! - 0.8) < 0.001 && control.state.borrowed.isEmpty }
    }

    /// Wanted again before the glasses are back: Anchor in between would swing every monitor.
    func testAShortDropDoesNotGoThroughAnchor() {
        glasses.turn(mode, to: 0)
        connect()
        control.borrow(.spaceMode, to: 1)
        wait("Follow") { control.state.settings[.spaceMode] == 1 }
        usleep(400_000)
        glasses.drop()
        wait("gone") { control.state.link != .connected }
        control.borrow(.spaceMode, to: 1)
        wait("back") { glasses.connections == 2 && control.state.settings[.spaceMode] == 1 }
        usleep(400_000)
        XCTAssertEqual(glasses.calls.filter { $0.type == mode }.map { $0.body.last }, [1])
        control.stop()
        XCTAssertEqual(glasses.value(mode), 0, "still put back at the end")
    }

    func testUltrawideKeepsItsSize() {
        glasses.turn(ultrawide, to: 1)
        glasses.turn(size, to: 0.9)
        connect()
        control.borrow(.screenSize, to: 100)
        usleep(500_000)
        XCTAssertEqual(written(size), 0)
    }

    func testKilledInFollow() throws {
        glasses.turn(mode, to: 0)
        glasses.turn(size, to: 0.96)
        try killed(["\(mode)=1", "\(size)=100"]) { [self] in glasses.value(mode) == 1 && glasses.value(size) == 1 }
        wait("the guardian") { glasses.value(mode) == 0 && abs(glasses.value(size)! - 0.96) < 0.001 }
    }

    func testTheUserWins() {
        connect()
        control.borrow(.tint, to: 0)
        control.borrow(.brightness, to: 2)
        wait("both") { control.state.settings[.tint] == 0 && control.state.settings[.brightness] == 2 }
        control.set(.tint, to: 1) // In Horizon.
        glasses.turn(brightness, to: 7) // On the glasses.
        control.giveBack(.brightness)
        wait("nothing borrowed") { control.state.borrowed.isEmpty }
        control.stop()
        XCTAssertEqual([glasses.value(tint), glasses.value(brightness)], [1, 7])
    }

    func testLostConnection() {
        connect()
        control.borrow(.tint, to: 0)
        control.borrow(.brightness, to: 2)
        wait("both") { control.state.settings[.tint] == 0 && control.state.settings[.brightness] == 2 }
        glasses.turn(brightness, to: 8)
        glasses.drop()
        wait("put back on the next") { glasses.connections == 2 && control.state.borrowed.isEmpty && control.state.settings[.tint] == 2 }
        wait("settled") { control.state.settings[.brightness] == 8 }
    }

    func testNothingIsBorrowedWithoutAGuardian() {
        let c = GlassesControl(endpoint: .init(host: "127.0.0.1", port: glasses.port), guardian: URL(fileURLWithPath: "/nonexistent"))
        c.start()
        c.borrow(.tint, to: 0)
        wait("answers") { c.state.settings.count == ControlWire.Setting.allCases.count }
        usleep(200_000)
        c.stop()
        XCTAssertEqual(written(tint), 0)
    }

    /// A real process with borrowed settings, ended by kill -9. Returns once the guardian is all that is left.
    private func killed(_ borrow: [String], user: String? = nil, before: () -> Void = {}, ready: @escaping () -> Bool) throws {
        let app = Process(), input = Pipe()
        app.executableURL = Self.products.appendingPathComponent("HorizonGlassesTestHost")
        app.arguments = [String(glasses.port), Self.guardian.path] + borrow
        app.standardInput = input
        try app.run()
        defer { if app.isRunning { kill(app.processIdentifier, SIGKILL) } }
        wait("borrowed", until: ready)
        if let user {
            let sent = glasses.calls.count
            input.fileHandleForWriting.write(Data("set \(user)\n".utf8))
            wait("the user's change") { glasses.calls.dropFirst(sent).contains { $0.type == Int(user.split(separator: "=")[0])! } }
        }
        before()
        kill(app.processIdentifier, SIGKILL)
        app.waitUntilExit()
        XCTAssertEqual(app.terminationReason, .uncaughtSignal)
    }

    func testKilledWhileUltrawideIsBusy() throws {
        glasses.busyFor = 3
        try killed(["\(tint)=0", "\(brightness)=2", "\(ultrawide)=1"]) { [self] in
            glasses.value(tint) == 0 && glasses.value(brightness) == 2 && glasses.value(ultrawide) == 1
        }
        wait("tint and brightness at once", 2) { glasses.value(tint) == 2 && glasses.value(brightness) == 5 }
        XCTAssertEqual(glasses.value(ultrawide), 1)
        wait("Ultrawide once they are ready") { glasses.value(ultrawide) == 0 }
    }

    func testKilledAfterTheUserChangedIt() throws {
        try killed(["\(tint)=0", "\(brightness)=2"], user: "\(tint)=1", before: { glasses.turn(brightness, to: 9) }) { [self] in
            glasses.value(tint) == 0 && glasses.value(brightness) == 2
        }
        wait("the guardian") { glasses.connections == 2 }
        usleep(700_000)
        XCTAssertEqual([glasses.value(tint), glasses.value(brightness)], [1, 9])
    }

    func testOwedSurvivesThePipe() {
        var o = Owed()
        o.buttons = true
        o.loans = [.tint: .init(former: 2, values: [0, 1]), .ultrawide: .init(former: 0, values: [1])]
        XCTAssertEqual(o.line, "owe buttons 10023:2:0,1 10278:0:1\n")
        XCTAssertEqual(Owed(line: o.line.dropLast()), o)
        XCTAssertEqual(Owed(line: "owe"), Owed())
        for bad in ["", "own", "owe 10079:0:1", "owe 10023:9:1", "owe x"] { XCTAssertNil(Owed(line: bad)) }
    }
}
