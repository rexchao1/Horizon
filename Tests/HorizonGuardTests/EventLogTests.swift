import XCTest
@testable import HorizonGuard

final class EventLogTests: XCTestCase {
    private var folder: URL!
    override func setUp() { folder = FileManager.default.temporaryDirectory.appending(path: "horizon-events-\(UUID().uuidString)", directoryHint: .isDirectory) }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }
    private func mode(_ u: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions] as? Int) ?? 0 }

    func testWritesAndReadsBack() throws {
        let log = EventLog(directory: folder, by: "app", version: "1.2.3 (someone's \"Mac\")")
        log.note("opened")
        log.note("start", ["glasses": true, "monitors": 3, "turn": .init(12.3456), "because": .init(EscapeRules.Reason.noAnswer), "text": "in \"quotes\""])
        log.note("over")
        log.flush(within: 5)
        let read = EventReader(folder)
        XCTAssertEqual(read.events.map(\.name), ["opened", "start", "over"])
        XCTAssertEqual(read.events[1].version, "1.2.3")
        XCTAssertEqual(read.events[1].values.map { "\($0.key)=\($0.value)" }, ["because=noAnswer", "glasses=yes", "monitors=3", "text=in \"quotes\"", "turn=12.35"])
        XCTAssertLessThan(abs(read.events[1].time - Date().timeIntervalSince1970), 10)
        XCTAssertEqual(read.sessions.map { $0.map(\.name) }, [["start", "over"]])
        XCTAssertTrue(EventReader.text(read.events).contains("start: because noAnswer, glasses yes"))
    }

    /// Both processes hear the shortcut, but the app does not when it is stuck.
    func testAMarkCountsOnceAndAlsoFromTheGuardianAlone() {
        let app = EventLog(directory: folder, by: "app", version: "1"), guardian = EventLog(directory: folder, by: "guardian", version: "1")
        guardian.note("went wrong"); guardian.flush(within: 5)
        XCTAssertEqual(EventReader(folder).marks().count, 1)
        app.note("went wrong"); app.flush(within: 5)
        XCTAssertEqual(EventReader(folder).marks().count, 1)
    }

    func testOnlyItsOwnerCanReadIt() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let log = EventLog(directory: folder, by: "app", version: "1")
        log.note("opened")
        log.flush(within: 5)
        XCTAssertEqual(mode(folder), 0o700)
        XCTAssertEqual(mode(try XCTUnwrap(EventLog.files(in: folder).first)), 0o600)
    }

    func testStaysSmallAndKeepsTheNewest() throws {
        var limits = EventLog.Limits()
        (limits.fileBytes, limits.files, limits.burst) = (4000, 3, .max)
        for part in 0..<4 {
            // As after opening Horizon again: it goes on in the last file.
            let log = EventLog(directory: folder, by: "app", version: "1", limits: limits)
            for i in 0..<100 { log.note("tick", ["n": .init(part * 100 + i)]) }
            log.flush(within: 5)
        }
        let files = EventLog.files(in: folder)
        XCTAssertLessThanOrEqual(files.count, 3)
        for f in files { XCTAssertLessThanOrEqual(try Data(contentsOf: f).count, 4000) }
        let numbers = EventReader(folder).events.compactMap { Int($0.values[0].value) }
        XCTAssertEqual(numbers, Array((400 - numbers.count)..<400), "the newest, without a gap")
        XCTAssertGreaterThan(numbers.count, 50)
    }

    func testAFloodIsCutShortAndSaidSo() {
        let log = EventLog(directory: folder, by: "app", version: "1")
        for _ in 0..<5000 { log.note("again") }
        log.flush(within: 5)
        XCTAssertEqual(EventReader(folder).events.count, 200)
    }

    /// Two processes write to one file.
    func testLinesOfTwoWritersDoNotMix() {
        var limits = EventLog.Limits()
        limits.burst = .max
        let logs = [EventLog(directory: folder, by: "app", version: "1", limits: limits), EventLog(directory: folder, by: "guardian", version: "1", limits: limits)]
        logs[0].note("first"); logs[0].flush(within: 5)
        DispatchQueue.concurrentPerform(iterations: 2) { i in for n in 0..<1000 { logs[i].note("line", ["n": .init(n)]) } }
        logs.forEach { $0.flush(within: 5) }
        XCTAssertEqual(EventReader(folder).events.count, 2001)
        XCTAssertEqual(EventLog.files(in: folder).count, 1)
    }

    /// Writing takes place elsewhere: even with a folder that cannot be written the caller does not wait, and nothing breaks.
    func testCostsTheCallerNextToNothing() {
        var limits = EventLog.Limits()
        limits.burst = .max
        for f in [folder!, URL(fileURLWithPath: "/dev/null/no")] {
            let log = EventLog(directory: f, by: "app", version: "1", limits: limits), began = upSeconds()
            for i in 0..<2000 { log.note("tick", ["n": .init(i)]) }
            let each = (upSeconds() - began) / 2000
            print("one note: \(Int(each * 1e9)) ns")
            XCTAssertLessThan(each, 0.0002)
            log.flush(within: 5)
        }
    }

    func testAStallIsNoticedWhileItLastsAndMeasuredAfterwards() {
        final class Heard: @unchecked Sendable { let lock = NSLock(); var stuck = 0, back: [Double] = [], beats = 0 }
        let h = Heard()
        let watch = StallWatch(onStuck: { h.lock.withLock { h.stuck += 1 } }, onBack: { s in h.lock.withLock { h.back.append(s) } }, onBeat: { h.lock.withLock { h.beats += 1 } })
        RunLoop.main.run(until: Date() + 1.5)
        h.lock.withLock { XCTAssertEqual(h.stuck, 0); XCTAssertGreaterThanOrEqual(h.beats, 1) }
        Thread.sleep(forTimeInterval: 1.5)
        h.lock.withLock { XCTAssertEqual(h.stuck, 1, "before it is over"); XCTAssertEqual(h.back, []) }
        RunLoop.main.run(until: Date() + 0.8)
        h.lock.withLock { XCTAssertEqual(h.stuck, 1); XCTAssertEqual(h.back.count, 1); XCTAssertEqual(h.back.first ?? 0, 1.4, accuracy: 0.4) }
        watch.stop()
    }
}
