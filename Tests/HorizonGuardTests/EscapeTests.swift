import Carbon.HIToolbox
import XCTest
@testable import HorizonGuard

final class EscapeRulesTests: XCTestCase {
    func testAsksThenForces() {
        var r = EscapeRules()
        XCTAssertNil(r.tick(at: 100))
        XCTAssertEqual(r.pressed(at: 100), .ask)
        XCTAssertNil(r.pressed(at: 100.3), "one press, heard twice")
        XCTAssertNil(r.tick(at: 101.9))
        XCTAssertEqual(r.tick(at: 102), .force(.noAnswer))
    }

    func testAnOrderlyStopGetsItsTimeButNotForEver() {
        var r = EscapeRules()
        _ = r.pressed(at: 100)
        r.stopping(at: 100.5)
        XCTAssertNil(r.tick(at: 107.4))
        XCTAssertEqual(r.tick(at: 107.5), .force(.tooSlow))
        // Stop was pressed long before and hangs: the shortcut still gives it a chance, once.
        r = EscapeRules()
        r.stopping(at: 10)
        XCTAssertNil(r.tick(at: 90), "nobody asked")
        XCTAssertEqual(r.pressed(at: 100), .ask)
        XCTAssertNil(r.tick(at: 106.9))
        XCTAssertEqual(r.tick(at: 107), .force(.tooSlow))
    }

    func testASecondPressDoesNotWait() {
        var r = EscapeRules()
        _ = r.pressed(at: 100)
        r.stopping(at: 100.1)
        XCTAssertEqual(r.pressed(at: 101), .force(.pressedAgain))
    }

    private func run(_ r: inout EscapeRules, from: Double, seconds: Double, isHeld: Bool = false) -> Double? {
        for i in 1...Int(seconds * 4) { if r.tick(at: from + Double(i) / 4, isHeld: isHeld) == .force(.stuck) { return Double(i) / 4 } }
        return nil
    }

    func testAStuckHorizonIsEndedWithoutAPress() {
        var r = EscapeRules()
        XCTAssertNil(run(&r, from: 0, seconds: 100), "never heard from: still starting")
        r.beat()
        XCTAssertEqual(run(&r, from: 100, seconds: 100)!, 25, accuracy: 0.5)
    }

    func testNoFalseAlarms() {
        var r = EscapeRules()
        r.beat()
        XCTAssertNil(run(&r, from: 0, seconds: 24), "a very long display change")
        r.beat()
        XCTAssertNil(run(&r, from: 24, seconds: 24))
        // The Mac slept, or everything stood still: this process did not run either.
        XCTAssertNil(r.tick(at: 3000))
        XCTAssertNil(run(&r, from: 3000, seconds: 24), "counted from the start again")
        // Someone looks at Horizon in a debugger.
        r.beat()
        XCTAssertNil(run(&r, from: 3024, seconds: 500, isHeld: true))
        XCTAssertNil(run(&r, from: 3524, seconds: 24))
    }
}

/// With the real guardian and a stand-in for Horizon, both started here.
final class EscapeTests: XCTestCase {
    private static let products = Bundle(for: EscapeTests.self).bundleURL.deletingLastPathComponent()
    private var folder: URL!, host: Process!, output = Pipe()
    private let lock = NSLock()
    private var said = ""

    override func setUp() { folder = FileManager.default.temporaryDirectory.appending(path: "horizon-escape-\(UUID().uuidString)", directoryHint: .isDirectory) }
    override func tearDown() {
        if host?.isRunning == true { kill(host.processIdentifier, SIGKILL) }
        try? FileManager.default.removeItem(at: folder)
    }

    private func start(_ way: String) throws {
        host = Process()
        host.executableURL = Self.products.appendingPathComponent("HorizonGuardTestHost")
        host.arguments = [Self.products.appendingPathComponent("horizon-guardian").path, folder.path, way]
        host.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { [self] h in let t = String(decoding: h.availableData, as: UTF8.self); lock.withLock { said += t } }
        try host.run()
        wait("ready", 15) { self.heard("ready true") }
    }
    private func heard(_ t: String) -> Bool { lock.withLock { said.contains(t) } }
    private func wait(_ what: String, _ seconds: Double, line: UInt = #line, _ ok: () -> Bool) {
        let end = Date() + seconds
        while !ok(), Date() < end { usleep(20_000) }
        XCTAssert(ok(), "never: \(what). Said: \(lock.withLock { said }) Log: \(names)", line: line)
    }
    private var names: [String] { EventReader(folder).events.map(\.name) }
    /// Only the children of the process started here.
    private var guardian: pid_t? {
        var pids = [pid_t](repeating: 0, count: 16)
        let n = proc_listchildpids(host.processIdentifier, &pids, Int32(MemoryLayout<pid_t>.stride * pids.count))
        return n > 0 ? pids.first { $0 > 0 } : nil
    }
    private func press() throws { kill(try XCTUnwrap(guardian), SIGUSR1) }

    func testAHorizonThatWorksStopsByItself() throws {
        try start("obeys")
        let g = try XCTUnwrap(guardian)
        try press()
        wait("over", 5) { self.heard("over") }
        wait("guardian gone", 5) { kill(g, 0) != 0 }
        usleep(500_000)
        XCTAssertTrue(host.isRunning, "only its session ended")
        XCTAssertFalse(names.contains("ending Horizon by force"))
    }

    func testAHangingMainThreadIsEndedByForce() throws {
        try start("hangs")
        let g = try XCTUnwrap(guardian)
        usleep(1_000_000)
        let began = Date()
        try press()
        wait("ended", 6) { !self.host.isRunning }
        XCTAssertLessThan(Date().timeIntervalSince(began), 4)
        XCTAssertEqual(host.terminationReason, .uncaughtSignal)
        XCTAssertEqual(host.terminationStatus, SIGKILL)
        XCTAssertTrue(heard("force noAnswer"), "told in time to write down why")
        XCTAssertFalse(heard("asked to stop"))
        wait("written down", 5) { self.names.contains("Horizon ended by force") }
        wait("guardian gone", 5) { kill(g, 0) != 0 }
        XCTAssertTrue(names.contains("main thread stuck") && names.contains("escape pressed"), "\(names)")
    }

    func testAStopThatNeverEndsIsEndedByForce() throws {
        try start("slow")
        try press()
        wait("asked", 2) { self.heard("asked to stop") }
        usleep(1_200_000)
        XCTAssertTrue(host.isRunning)
        try press()
        wait("ended", 3) { !self.host.isRunning }
        XCTAssertTrue(heard("force pressedAgain"))
    }

    func testAHorizonThatDiesIsWrittenDownAndTheGuardianGoes() throws {
        try start("dies")
        wait("written down", 5) { self.names.contains("Horizon ended during a session") }
    }

    func testALostGuardianIsReplaced() throws {
        try start("obeys")
        let first = try XCTUnwrap(guardian)
        kill(first, SIGKILL)
        wait("another", 6) { self.guardian.map { $0 != first } ?? false && self.lock.withLock { self.said.components(separatedBy: "ready true").count == 3 } }
        try press()
        wait("over", 5) { self.heard("over") }
    }

    /// Without pressing anything: macOS accepts a combination nobody has, and an event like the one it sends arrives.
    @MainActor func testTheShortcutIsHeldWithoutPermissionAndHeard() {
        var pressed: [Int] = []
        let rare = controlKey | optionKey | cmdKey | shiftKey
        XCTAssertTrue(Shortcuts.hold([EscapeKey(code: kVK_F19, modifiers: rare), EscapeKey(code: kVK_F18, modifiers: rare)]) { pressed.append($0) })
        for id in [UInt32(0), 1] {
            var event: EventRef?, key = EventHotKeyID(signature: Shortcuts.signature, id: id)
            CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &event)
            SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &key)
            XCTAssertEqual(SendEventToEventTarget(event, GetApplicationEventTarget()), noErr)
        }
        XCTAssertEqual(pressed, [0, 1])
        XCTAssertEqual(EscapeKey.standard, [EscapeKey(code: 53, modifiers: 0x1800), EscapeKey(code: 13, modifiers: 0x1800)])
    }
}
