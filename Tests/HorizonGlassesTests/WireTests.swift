import XCTest
@testable import HorizonGlasses
import HorizonGlassesSimulator

final class ControlWireTests: XCTestCase {
    private let writes: [ControlWire.Write] = [.sceneMode(.glasses), .sceneMode(.host), .follow, .recentreCanvas]

    func testOnlyTheAllowedCommandsCanBeMade() {
        let frames = ControlWire.Query.allCases.map { ControlWire.frame($0, id: 1) } + writes.map { ControlWire.frame($0, id: 1) }
            + [ControlWire.heartbeat(nanoseconds: 1)]
        let types = Set(frames.map { Int($0.bytes[0]) << 8 | Int($0.bytes[1]) })
        XCTAssertEqual(types, [10000, 0x271D, 0x271F, 10273, 10277, 10404, 10421, 0x2829, 10284, 10279, 10011, 10022, 10271, 0x28A6, 10246, 10008, 10121, 10218, 0x289C, 0x289D, 0x289F, 0x28A0])
        // A setting takes one small number in its own range, whatever is asked for.
        XCTAssertEqual(Set(ControlWire.Setting.allCases.map(\.rawValue)), [10012, 10023, 10272, 10278, 0x28A7, 10247, 10009, 10274, 10284, 0x289E, 0x28A1])
        for s in ControlWire.Setting.allCases where s.scale == nil {
            XCTAssertEqual(ControlWire.frame(.setting(s, 99), id: 1).bytes.suffix(4), [0x1A, 2, 8, UInt8(s.range.upperBound)])
            XCTAssertEqual(ControlWire.frame(.setting(s, -1), id: 1).bytes.suffix(4), [0x1A, 2, 8, 0])
        }
        XCTAssertEqual(ControlWire.frame(.setting(.screenDistance, 40), id: 1).bytes.suffix(7), [0x1A, 5, 0x0D, 0, 0, 0x80, 0x40])
        XCTAssertEqual(ControlWire.frame(.setting(.screenDistance, 9999), id: 1).bytes, ControlWire.frame(.setting(.screenDistance, 100), id: 1).bytes)
        XCTAssertEqual(ControlWire.frame(.setting(.screenSize, 0), id: 1).bytes, ControlWire.frame(.setting(.screenSize, 80), id: 1).bytes)
        for never: UInt16 in [10079, 10325, 10326, 10327, 10328, 10001, 10034, 10035, 10234, 10235, 10092] {
            XCTAssertNil(ControlWire.Query(rawValue: never))
            XCTAssertNil(ControlWire.Setting(rawValue: never))
        }
        for forbidden: UInt16 in [10079, 10325, 10326, 10327, 10328, 10274, 10278, 10405] {
            XCTAssertNil(ControlWire.Query(rawValue: forbidden))
            XCTAssertFalse(types.contains(Int(forbidden)))
        }
    }

    func testFrameBytes() {
        XCTAssertEqual(ControlWire.frame(.sceneMode(.host), id: 5).bytes, [0x28, 0x29, 0, 0, 0, 8, 0x80, 0, 0, 5, 0x1A, 2, 8, 1])
        XCTAssertEqual(ControlWire.frame(.sceneMode(.glasses), id: 5).bytes, [0x28, 0x29, 0, 0, 0, 8, 0x80, 0, 0, 5, 0x1A, 2, 8, 0])
        XCTAssertEqual(ControlWire.frame(.firmwareVersion, id: 1).bytes, [0x27, 0x1D, 0, 0, 0, 6, 0x80, 0, 0, 1, 0x18, 0])
        XCTAssertEqual(ControlWire.frame(.stereo, id: 1).bytes, [0x28, 0x21, 0, 0, 0, 6, 0x80, 0, 0, 1, 0x1A, 0])
        XCTAssertEqual(ControlWire.frame(.spaceMode, id: 1).bytes, [0x28, 0xB5, 0, 0, 0, 6, 0x80, 0, 0, 1, 0x18, 0])
        XCTAssertEqual(ControlWire.frame(.setting(.spaceMode, 1), id: 1), ControlWire.frame(.follow, id: 1))
        XCTAssertEqual(ControlWire.heartbeat(nanoseconds: 0x0102).bytes, [0x27, 0x10, 0, 0, 0, 33, 1, 2, 1] + [UInt8](repeating: 0, count: 30))
    }

    private let id: [UInt8] = [0, 0, 0, 9]
    private var stream: [UInt8] {
        FakeGlasses.frame(10000, [UInt8](repeating: 0, count: 33)) + FakeGlasses.answer(10273, id: id, [0x10, 1])
            + FakeGlasses.key(4, down: true) + FakeGlasses.answer(0x2829, id: id, [0x08, 3])
            + FakeGlasses.answer(0x271D, id: id, [0x12, 2, 0x68, 0x69]) + FakeGlasses.answer(10404, id: id, [])
    }
    private let expected: [ControlWire.Message] = [
        .answer(.init(type: 10273, id: 9, accepted: true, number: 1)), .button(.top, down: true),
        .answer(.init(type: 0x2829, id: 9, accepted: false)), .answer(.init(type: 0x271D, id: 9, accepted: true, text: "hi")),
        .answer(.init(type: 10404, id: 9, accepted: true)),
    ]

    func testAnyChunkingGivesTheSameMessages() {
        for size in [1, 2, 5, 7, 64, 10000] {
            var f = ControlWire.Framer()
            var got: [ControlWire.Message] = []
            for i in stride(from: 0, to: stream.count, by: size) { got += f.append(stream[i..<min(i + size, stream.count)], at: 0) }
            XCTAssertEqual(got, expected, "chunks of \(size)")
        }
    }

    func testGarbageIsSkipped() {
        var f = ControlWire.Framer()
        XCTAssertEqual(f.append([0xFF, 0x00, 0x27, 0xFF, 0xFF, 0xFF, 0xFF, 0x13] + stream, at: 0), expected)
        // Looks like the start of a large frame that never comes.
        XCTAssertEqual(f.append([0x27, 0x10, 0, 0x0F, 0, 0] + stream, at: 0), [])
        XCTAssertEqual(f.append([], at: 1), [])
        XCTAssertEqual(f.append([], at: 3), expected)
    }

    func testMalformedBodies() {
        var f = ControlWire.Framer()
        XCTAssertEqual(f.append(FakeGlasses.frame(10273, id + [0x22, 9, 1]), at: 0), [.answer(.init(type: 10273, id: 9, accepted: false))])
        XCTAssertEqual(f.append(FakeGlasses.frame(10273, id), at: 0), [.answer(.init(type: 10273, id: 9, accepted: false))])
        XCTAssertEqual(f.append(FakeGlasses.frame(10273, [1]), at: 0), [])
        XCTAssertEqual(f.append(FakeGlasses.frame(10273, [0x80, 0, 0, 1]), at: 0), [], "the glasses' own request")
        XCTAssertEqual(f.append(FakeGlasses.key(9, down: true), at: 0), [])
        XCTAssertEqual(f.append(FakeGlasses.frame(0x272E, [1, 0, 0, 0]), at: 0), [])
    }

    /// The chip's temperature as a 1S with firmware 1.8.1 sent it, a range, and "busy".
    func testFloatsAndBusy() {
        var f = ControlWire.Framer()
        XCTAssertEqual(f.append(FakeGlasses.answer(10121, id: id, [0x15, 0, 0, 0x38, 0x42]), at: 0), [.answer(.init(type: 10121, id: 9, accepted: true, real: 46))])
        let range = f.append(FakeGlasses.answer(0x289F, id: id, [0x15, 0, 0, 0x80, 0x3F, 0x1D, 0, 0, 0x20, 0x41]), at: 0)
        XCTAssertEqual(range, [.answer(.init(type: 0x289F, id: 9, accepted: true, real: 1, secondReal: 10))])
        if case .answer(let a)? = range.first { XCTAssertEqual(ControlWire.Setting.screenDistance.range(in: a), 10...100) }
        XCTAssertEqual(f.append(FakeGlasses.answer(10278, id: id, [0x08, 0x89, 0x27]), at: 0), [.answer(.init(type: 10278, id: 9, accepted: false, isBusy: true))])
        XCTAssertNil(ControlWire.Setting.screenSize.value(in: .init(type: 1, id: 1, accepted: true, real: .nan)))
    }

    func testEmptyIsZeroAndUnknownIsNothing() {
        XCTAssertEqual(ControlWire.Answer(type: 1, id: 1, accepted: true).flag, false)
        XCTAssertEqual(ControlWire.Answer(type: 1, id: 1, accepted: true, number: 1).flag, true)
        XCTAssertNil(ControlWire.Answer(type: 1, id: 1, accepted: true, number: 2).flag)
        XCTAssertNil(ControlWire.Answer(type: 1, id: 1, accepted: true, text: "x").flag)
        XCTAssertNil(ControlWire.Answer(type: 1, id: 1, accepted: false, number: 1).flag)
    }
}

final class GlassesUSBTests: XCTestCase {
    func testMatcher() {
        let keyboard = USBDevice(vendor: 0x05AC, product: 0x043D, name: "Keyboard")
        for (product, name) in [(0x043D, "XREAL 1S"), (0x043E, "XREAL 1S"), (0x0437, "XREAL One"), (0x0438, "XREAL One"),
                                (0x0435, "XREAL One Pro"), (0x0436, "XREAL One Pro"), (0x0443, "XREAL One Pro+"), (0x0444, "XREAL One Pro+")] {
            XCTAssertEqual(GlassesUSB.find(in: [keyboard, .init(vendor: 0x3318, product: product)])?.name, name)
        }
        XCTAssertNil(GlassesUSB.find(in: [keyboard, .init(vendor: 0x3318, product: 0x0424)]))
    }

    func testReadingTheRegistryDoesNotCrash() { _ = GlassesUSB.devices() }
}

final class ButtonGesturesTests: XCTestCase {
    func testShortIsInstantWithoutADoubleAction() {
        var g = ButtonGestures()
        XCTAssertEqual(g.handle(.top, down: true, at: 0), [])
        XCTAssertEqual(g.handle(.top, down: false, at: 0.1), [.init(.top, .short)])
        XCTAssertNil(g.deadline)
    }

    func testLongIsReportedWhileHeldAndOnlyOnce() {
        var g = ButtonGestures()
        _ = g.handle(.top, down: true, at: 0)
        XCTAssertEqual(g.deadline, 0.6)
        XCTAssertEqual(g.tick(0.59), [])
        XCTAssertEqual(g.tick(0.6), [.init(.top, .long)])
        XCTAssertEqual(g.handle(.top, down: false, at: 2), [])
        // A release that arrives before any tick still counts as long.
        _ = g.handle(.top, down: true, at: 3)
        XCTAssertEqual(g.handle(.top, down: false, at: 4), [.init(.top, .long)])
    }

    func testDouble() {
        var g = ButtonGestures()
        g.doubleButtons = [.bottom]
        _ = g.handle(.bottom, down: true, at: 0)
        XCTAssertEqual(g.handle(.bottom, down: false, at: 0.1), [])
        XCTAssertEqual(g.handle(.bottom, down: true, at: 0.3), [.init(.bottom, .double)])
        XCTAssertEqual(g.handle(.bottom, down: false, at: 2), [])
        // Alone, it is a short press once the wait is over.
        _ = g.handle(.bottom, down: true, at: 3)
        _ = g.handle(.bottom, down: false, at: 3.1)
        XCTAssertEqual(g.tick(3.3), [])
        XCTAssertEqual(g.tick(3.41), [.init(.bottom, .short)])
    }

    func testButtonsAreIndependentAndStrayEventsIgnored() {
        var g = ButtonGestures()
        XCTAssertEqual(g.handle(.top, down: false, at: 0), [])
        _ = g.handle(.frontRocker, down: true, at: 0)
        _ = g.handle(.backRocker, down: true, at: 0.1)
        XCTAssertEqual(g.handle(.frontRocker, down: true, at: 0.15), [])
        XCTAssertEqual(g.handle(.frontRocker, down: false, at: 0.2), [.init(.frontRocker, .short)])
        XCTAssertEqual(g.tick(0.7), [.init(.backRocker, .long)])
        _ = g.handle(.top, down: true, at: 1)
        g.reset()
        XCTAssertEqual(g.handle(.top, down: false, at: 1.1), [])
    }
}
