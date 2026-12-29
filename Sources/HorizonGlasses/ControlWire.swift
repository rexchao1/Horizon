// Adapted from Pocket XR for Mac (GPL-3.0), Sources/PocketXRCore/ControlWire.swift and SettingsControl.swift.
// https://github.com/pocket-xr/pocket-xr-mac at 1231572. Changed for Horizon, December 2026.
// Scene mode, key events, firmware version: facts from xr-tools (MIT).
import Foundation

/// The glasses' control link, TCP 169.254.2.1:52999.
///
/// Frame: u16 type, u32 body length (both big endian), body. A call's body is a u32 big endian id (top bit
/// set on requests) and a protobuf with the request in field 3 and the answer in field 4 (in the answer,
/// field 1 = result, 0 for done; field 2 = the value).
///
/// The calls were proven by others on the XREAL Aura and One Pro. That the 1S takes the same ones is a
/// hypothesis, so nothing may depend on an answer.
///
/// Only a `Query`, a `Write` or a heartbeat can become a `Frame`, and only a `Frame` can be sent. Adding a
/// case here is the only way to send anything new. Never 10079 (EDID), never 10325 to 10328 (firmware and
/// DSP update), never a guessed id.
public enum ControlWire {
    static let heartbeatType: UInt16 = 10000
    static let keyEventType: UInt16 = 0x272E

    /// Allow-list one: these only read.
    public enum Query: UInt16, CaseIterable, Sendable {
        case firmwareVersion = 0x271D
        /// About 190 KB of JSON, read once per connection. From xreal-spatial-desk (MIT), proven on the One.
        case factoryCalibration = 0x271F
        case stereo = 10273 // 0 2D, 1 side by side 3D
        case ultrawide = 10277
        /// Not the glasses' Anchor mode: Spatial Anchor on the Aura, and "get translation" in a One's firmware (GarfDev/xreal-one-control-panel, MIT).
        case anchor = 10404
        /// 0 Anchor, 1 Follow, 2 Side View. Proven on a One (GarfDev, above) and a One Pro (btolfa/xreal-deck), both asking with `18 00`.
        /// Asked with `1A 00` a 1S sends just that back.
        case spaceMode = 10421
        // From here to the temperature: ids and ranges from xreal-sense (MIT), proven there on a 1S with firmware 1.9.1.
        case brightness = 10011
        case tint = 10022
        case colourTemperature = 10271
        case stabilizer = 0x28A6
        case autoOff = 10246
        case sleepsWhenTakenOff = 10008
        case chipTemperature = 10121 // °C, a 32-bit float
        case speakerVolume = 10218 // percent; read only, so that the glasses' USB sound cannot be broken
        // The screen the glasses hang up themselves. Named in XREAL's own library, used by GarfDev/xreal-one-control-panel (MIT)
        // on a One; not seen on a 1S. 32-bit floats; a range is two of them.
        case screenSizeRange = 0x289C
        case screenSize = 0x289D
        case screenDistanceRange = 0x289F
        case screenDistance = 0x28A0

        /// Each project's own empty request, byte for byte, because each is only known to work on the
        /// calls that project makes.
        var body: [UInt8] {
            switch self {
            case .firmwareVersion, .factoryCalibration: [0x18, 0x00]
            case .stereo, .ultrawide, .anchor: [0x1A, 0x00]
            default: [0x18, 0x00]
            }
        }
    }

    /// Who handles the buttons.
    public enum SceneMode: UInt8, Sendable { case glasses = 0, host = 1 }

    /// The glasses' own settings that Horizon may change. The glasses remember them, so what was there before is put back.
    public enum Setting: UInt16, CaseIterable, Sendable {
        case brightness = 10012, tint = 10023, colourTemperature = 10272, ultrawide = 10278, stabilizer = 0x28A7, autoOff = 10247, sleepsWhenTakenOff = 10009
        /// 3D: the left half of the picture for the left eye, the right half for the right.
        case sideBySide = 10274
        /// 0 Anchor, 1 Follow, 2 Side View: see `Query.spaceMode`. In Anchor the glasses turn the picture against the head themselves.
        case spaceMode = 10284
        /// Percent of the view, and tenths of a metre. The glasses keep them apart for 2D, 3D and Ultrawide.
        case screenSize = 0x289E, screenDistance = 0x28A1

        /// Never outside this, whatever is asked for. The glasses may allow less: `GlassesControl.State.ranges`.
        public var range: ClosedRange<Int> {
            switch self {
            case .brightness: 0...9
            case .tint: 0...2 // clear, shade, theater
            case .spaceMode: 0...2
            case .colourTemperature: 0...8 // 4 is standard
            case .ultrawide, .stabilizer, .sleepsWhenTakenOff, .sideBySide: 0...1
            case .screenSize: 80...130
            case .screenDistance: 10...100
            case .autoOff: 0...5 // 30 s, 5, 10, 20 min, 1 h, never
            }
        }
        var query: Query {
            switch self {
            case .brightness: .brightness
            case .tint: .tint
            case .colourTemperature: .colourTemperature
            case .ultrawide: .ultrawide
            case .stabilizer: .stabilizer
            case .autoOff: .autoOff
            case .sleepsWhenTakenOff: .sleepsWhenTakenOff
            case .sideBySide: .stereo
            case .spaceMode: .spaceMode
            case .screenSize: .screenSize
            case .screenDistance: .screenDistance
            }
        }
        var rangeQuery: Query? { self == .screenSize ? .screenSizeRange : self == .screenDistance ? .screenDistanceRange : nil }
        /// Horizon's whole numbers in one of the glasses' units, for those sent as a float.
        var scale: Float? { self == .screenSize ? 100 : self == .screenDistance ? 10 : nil }
        /// The glasses' display goes away for a moment, and they call themselves busy for some seconds after.
        var changesDisplay: Bool { self == .ultrawide || self == .sideBySide }

        /// What an answer to `query` says, or nil if it cannot be real.
        func value(in a: Answer) -> Int? {
            guard let scale else { return a.value.flatMap { range.contains($0) ? $0 : nil } }
            // Not held to the range: moved closer in 2D, the screen really is larger than the glasses let one choose.
            return a.accepted ? a.real.flatMap { Self.whole($0 * scale) } : nil
        }
        func range(in a: Answer) -> ClosedRange<Int>? {
            guard let scale, a.accepted, let low = a.real.flatMap({ Self.whole($0 * scale) }), let high = a.secondReal.flatMap({ Self.whole($0 * scale) }) else { return nil }
            let l = max(low, range.lowerBound), h = min(high, range.upperBound)
            return l <= h ? l...h : nil
        }
        private static func whole(_ v: Float) -> Int? { v.isFinite && (1...10_000).contains(v) ? Int(v.rounded()) : nil }
    }

    /// Allow-list two: these change something.
    public enum Write: Equatable, Sendable {
        case sceneMode(SceneMode)
        case follow
        case recentreCanvas
        case setting(Setting, Int)

        var type: UInt16 {
            switch self {
            case .sceneMode: 0x2829
            case .follow: 10284
            case .recentreCanvas: 10279
            case .setting(let s, _): s.rawValue
            }
        }

        var body: [UInt8] {
            switch self {
            case .sceneMode(let mode): [0x1A, 0x02, 0x08, mode.rawValue]
            case .follow: [0x1A, 0x02, 0x08, 0x01]
            case .recentreCanvas: [0x1A, 0x00]
            case .setting(let s, let v):
                if let scale = s.scale { [0x1A, 0x05, 0x0D] + ControlWire.littleEndian((Float(ControlWire.clamp(v, s.range)) / scale).bitPattern) }
                else { [0x1A, 0x02, 0x08, UInt8(ControlWire.clamp(v, s.range))] }
            }
        }
    }

    /// Bytes that may be sent. Cannot be made outside this file.
    public struct Frame: Equatable, Sendable {
        public let bytes: [UInt8]

        fileprivate init(type: UInt16, body: [UInt8]) {
            let n = UInt32(body.count)
            bytes = [UInt8(type >> 8), UInt8(type & 0xFF)] + ControlWire.bigEndian(n) + body
        }
    }

    public static func frame(_ query: Query, id: UInt32) -> Frame { Frame(type: query.rawValue, body: requestID(id) + query.body) }
    public static func frame(_ write: Write, id: UInt32) -> Frame { Frame(type: write.type, body: requestID(id) + write.body) }

    /// Kind 1, then the Mac's time in ns; 33 bytes, little endian.
    public static func heartbeat(nanoseconds: UInt64) -> Frame {
        var body = [UInt8](repeating: 0, count: 33)
        body[0] = 1
        for k in 0..<8 { body[1 + k] = UInt8(truncatingIfNeeded: nanoseconds >> (8 * UInt64(k))) }
        return Frame(type: heartbeatType, body: body)
    }

    static func clamp(_ v: Int, _ r: ClosedRange<Int>) -> Int { min(max(v, r.lowerBound), r.upperBound) }
    private static func littleEndian(_ v: UInt32) -> [UInt8] { [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: v >> $0) } }
    private static func requestID(_ id: UInt32) -> [UInt8] { bigEndian(id | 0x8000_0000) }
    private static func bigEndian(_ v: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: v >> $0) } }

    // MARK: what the glasses send

    public struct Answer: Equatable, Sendable {
        public var type: UInt16
        public var id: UInt32
        /// False when the glasses refused, or answered something unreadable.
        public var accepted: Bool
        /// The glasses are still busy with a change of their display.
        public var isBusy = false
        public var number: Int?
        public var real: Float?
        public var secondReal: Float?
        public var text: String?

        /// An empty answer is 0, because protobuf leaves zero out.
        var value: Int? { !accepted ? nil : number ?? (text == nil && real == nil ? 0 : nil) }
        /// Anything but 0 or 1 is not understood, so it is not reported.
        var flag: Bool? { value == 0 ? false : value == 1 ? true : nil }
    }

    public enum Message: Equatable, Sendable {
        case answer(Answer)
        case button(GlassesButton, down: Bool)
    }

    /// Splits the stream into messages. Skips heartbeats, the glasses' own requests and garbage.
    public struct Framer {
        /// A half-received frame older than this is taken for garbage that looked like a header.
        static let patience: TimeInterval = 2
        static let largestBody = 1 << 20
        private var buffer: [UInt8] = []
        private var waitingSince: TimeInterval?

        /// Sees every whole frame, understood or not. For exploring a new model.
        var trace: (@Sendable (UInt16, [UInt8]) -> Void)?

        public init() {}

        /// `chunk` may be empty, to let time pass.
        public mutating func append(_ chunk: some Sequence<UInt8>, at time: TimeInterval) -> [Message] {
            buffer.append(contentsOf: chunk)
            var out: [Message] = []
            var at = 0
            if let since = waitingSince, time - since > Self.patience {
                if let next = Self.next(in: buffer, at: 0), next.end > buffer.count { at = 1 }
                waitingSince = nil
            }
            while let next = Self.next(in: buffer, at: at) {
                at = next.start
                guard next.end <= buffer.count else { break }
                trace?(next.type, Array(buffer[(next.start + 6)..<next.end]))
                if let m = Self.read(type: next.type, Array(buffer[(next.start + 6)..<next.end])) { out.append(m) }
                at = next.end
                waitingSince = nil
            }
            // Fewer than six bytes are left, or a whole frame is not here yet.
            if Self.next(in: buffer, at: at) == nil { at = max(at, buffer.count - 5) }
            buffer.removeFirst(at)
            if buffer.isEmpty { waitingSince = nil } else if waitingSince == nil { waitingSince = time }
            return out
        }

        /// The first believable header at or after `at`. Every type seen on this link is between 0x2700 and 0x29FF.
        private static func next(in b: [UInt8], at: Int) -> (type: UInt16, start: Int, end: Int)? {
            var i = at
            while b.count - i >= 6 {
                let length = Int(ControlWire.bigEndian(b, i + 2))
                if (0x27...0x29).contains(b[i]), length <= largestBody {
                    return (UInt16(b[i]) << 8 | UInt16(b[i + 1]), i, i + 6 + length)
                }
                i += 1
            }
            return nil
        }

        private static func read(type: UInt16, _ body: [UInt8]) -> Message? {
            if type == keyEventType {
                // 64 bytes, little endian: button, state, the glasses' clock. Seen on the One Pro.
                guard body.count >= 12, let button = GlassesButton(rawValue: Int(littleEndian(body, 0))) else { return nil }
                switch littleEndian(body, 4) {
                case 1: return .button(button, down: true)
                case 2: return .button(button, down: false)
                default: return nil
                }
            }
            guard type != heartbeatType, body.count >= 4 else { return nil }
            let id = ControlWire.bigEndian(body, 0)
            guard id & 0x8000_0000 == 0 else { return nil }
            var answer = Answer(type: type, id: id, accepted: false)
            if case .bytes(let inner)? = fields(body[4...])?[4], let f = fields(inner[...]) {
                switch f[1] {
                case nil, .number(0): answer.accepted = true
                case .number(5001): answer.isBusy = true
                default: break
                }
                switch f[2] {
                case .number(let n): answer.number = n
                case .bytes(let b): answer.text = String(decoding: b, as: UTF8.self)
                case .real(let r): answer.real = r
                case nil: break
                }
                if case .real(let r)? = f[3] { answer.secondReal = r }
            }
            return .answer(answer)
        }
    }

    private static func bigEndian(_ b: [UInt8], _ i: Int) -> UInt32 { b[i..<(i + 4)].reduce(0) { $0 << 8 | UInt32($1) } }
    private static func littleEndian(_ b: [UInt8], _ i: Int) -> UInt32 { b[i..<(i + 4)].reversed().reduce(0) { $0 << 8 | UInt32($1) } }

    // MARK: protobuf, just enough

    private enum Value { case number(Int), bytes([UInt8]), real(Float) }

    /// Field number to its last value, or nil if malformed. 64-bit values are stepped over: none are used.
    private static func fields(_ b: ArraySlice<UInt8>) -> [UInt64: Value]? {
        var rest = b
        var out: [UInt64: Value] = [:]
        func varint() -> UInt64? {
            var v: UInt64 = 0
            var shift: UInt64 = 0
            while let c = rest.popFirst(), shift < 64 {
                v |= UInt64(c & 0x7F) << shift
                if c & 0x80 == 0 { return v }
                shift += 7
            }
            return nil
        }
        while !rest.isEmpty {
            guard let key = varint() else { return nil }
            switch key & 7 {
            case 0:
                guard let v = varint() else { return nil }
                out[key >> 3] = .number(Int(truncatingIfNeeded: v))
            case 2:
                guard let n = varint(), n <= UInt64(rest.count) else { return nil }
                out[key >> 3] = .bytes(Array(rest.prefix(Int(n))))
                rest = rest.dropFirst(Int(n))
            case 1, 5:
                let n = key & 7 == 1 ? 8 : 4
                guard rest.count >= n else { return nil }
                if n == 4 { out[key >> 3] = .real(Float(bitPattern: littleEndian(Array(rest.prefix(4)), 0))) }
                rest = rest.dropFirst(n)
            default: return nil
            }
        }
        return out
    }
}
