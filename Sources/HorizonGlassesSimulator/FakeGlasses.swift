import Darwin
import Foundation

/// A TCP server on 127.0.0.1 that speaks as the glasses are believed to. For tests, and for running the whole app without
/// glasses (`horizon-probe simulate-glasses`). Decodes frames by itself, so a
/// mistake in ControlWire cannot hide.
public final class FakeGlasses: @unchecked Sendable {
    public struct Call: Equatable {
        public var type: Int, body: [UInt8]
        public init(type: Int, body: [UInt8]) { (self.type, self.body) = (type, body) }
    }
    public enum Reply { case value([UInt8]), refuse, silent }

    public let port: UInt16
    private let listener: Int32
    private let lock = NSLock()
    private var clients: Set<Int32> = []
    private var seen: [Call] = []
    private var beats = 0
    private var accepted = 0
    private var replies: [Int: Reply] = [
        10273: .value([]), 10277: .value([]), 10404: .value([]), 10421: .value([0x10, 1]),
        0x271D: .value([0x12, 5] + Array("1.2.3".utf8)), 0x271F: .value([0x12, 2] + Array("{}".utf8)),
        0x2829: .value([]), 10284: .value([]), 10279: .value([]),
    ]
    private var fallback = Reply.refuse
    private var chunk = Int.max

    /// For a whole session against a simulated 1S: settings keep what is written to them.
    public struct Setting {
        public enum Kind { case number, float(ClosedRange<Float>) }
        public var read: Int, write: Int, count: Int?, range: Int?, value: Float, steps: Int, kind: Kind
        public init(read: Int, write: Int, count: Int?, value: Int, steps: Int) {
            (self.read, self.write, self.count, range, self.value, self.steps, kind) = (read, write, count, nil, Float(value), steps, .number)
        }
        public init(read: Int, write: Int, range: Int?, value: Float, limits: ClosedRange<Float>) {
            (self.read, self.write, count, self.range, self.value, steps, kind) = (read, write, nil, range, value, 0, .float(limits))
        }
    }
    private var settings: [Setting] = []
    /// Hears of every setting written.
    public var onWrite: ((Int, Int) -> Void)?
    /// How long changes of the display are refused as "busy" after one, in seconds. 3 to 5 on real glasses.
    public var busyFor = 0.0
    private var busyUntil = -Double.infinity
    /// Seconds. Tests with a time of their own put it here.
    public var now: () -> Double = { ProcessInfo.processInfo.systemUptime }
    private static let ultrawide = 10278, sideBySide = 10274, size = 0x289E, distance = 0x28A1

    /// A 1S as read by xreal-sense (MIT) and by Horizon itself. Size and distance as XREAL's firmware describes them; not seen on a 1S.
    public static let settings1S: [Setting] = [
        .init(read: 10011, write: 10012, count: 10010, value: 5, steps: 10), // brightness
        .init(read: 10022, write: 10023, count: 10021, value: 0, steps: 3), // tint
        .init(read: 10271, write: 10272, count: 10270, value: 4, steps: 9), // colour temperature
        .init(read: 10273, write: 10274, count: nil, value: 0, steps: 2), // 3D
        .init(read: 10277, write: 10278, count: nil, value: 0, steps: 2), // ultrawide
        .init(read: 0x28A6, write: 0x28A7, count: nil, value: 0, steps: 2), // stabilizer
        .init(read: 10421, write: 10284, count: nil, value: 1, steps: 3), // 0 Anchor, 1 Follow, 2 Side View
        .init(read: 10246, write: 10247, count: nil, value: 2, steps: 6), // switches itself off after
        .init(read: 10008, write: 10009, count: nil, value: 1, steps: 2), // sleeps when taken off
        .init(read: 10121, write: 0, range: nil, value: 46, limits: 0...100), // chip temperature
        .init(read: 10218, write: 0, count: nil, value: 100, steps: 101), // speakers
        .init(read: 0x289D, write: size, range: 0x289C, value: 1, limits: 0.8...1.3),
        .init(read: 0x28A0, write: distance, range: 0x289F, value: 4, limits: 1...10),
    ]

    public func use(_ all: [Setting]) {
        lock.withLock {
            settings = all
            all.forEach(show)
        }
    }

    /// As if changed in the glasses' own menu.
    public func turn(_ write: Int, to v: Float) {
        lock.withLock {
            guard let i = settings.firstIndex(where: { $0.write == write }) else { return }
            settings[i].value = v
            show(settings[i])
            follows(write, v)
        }
    }
    public func value(_ write: Int) -> Float? { lock.withLock { settings.first { $0.write == write }?.value } }

    private static func float(_ field: UInt8, _ v: Float) -> [UInt8] { [field << 3 | 5] + withUnsafeBytes(of: v.bitPattern.littleEndian, Array.init) }

    private func show(_ s: Setting) {
        switch s.kind {
        case .number:
            // Zero is left out, as the real ones do.
            replies[s.read] = .value(s.value == 0 ? [] : [0x10, UInt8(s.value)])
            if let c = s.count { replies[c] = .value([0x10, UInt8(s.steps)]) }
        case .float(let limits):
            replies[s.read] = .value(Self.float(2, s.value))
            if let r = s.range { replies[r] = .value(Self.float(2, limits.lowerBound) + Self.float(3, limits.upperBound)) }
        }
    }

    private var flatSize: Float = 1, isWide = false
    /// What else changes with Ultrawide and 3D.
    private func follows(_ type: Int, _ v: Float) {
        if type == Self.ultrawide || type == Self.sideBySide { busyUntil = now() + busyFor }
        if type == Self.ultrawide, let s = settings.firstIndex(where: { $0.write == Self.size }) {
            settings[s].kind = .float(v == 1 ? 0.85...1.2 : 0.8...1.3)
            // A size for each kind of picture, as the real ones are believed to keep.
            if v == 1, !isWide { flatSize = settings[s].value }
            settings[s].value = v == 1 ? 0.96 : isWide ? flatSize : settings[s].value
            isWide = v == 1
            show(settings[s])
        }
    }

    /// What the glasses say to a change, or nil if this is none of the settings.
    private func written(_ type: Int, _ body: [UInt8]) -> [UInt8]? {
        guard let i = settings.firstIndex(where: { $0.write == type }) else { return nil }
        if case .silent? = replies[type] { return nil }
        if case .refuse? = replies[type] { return nil }
        let display = [Self.ultrawide, Self.sideBySide, Self.size, Self.distance]
        if display.contains(type), now() < busyUntil { return [0x08, 0x89, 0x27] } // 5001
        // An empty request writes 0 on the real glasses too.
        var v: Float = 0
        switch settings[i].kind {
        case .number:
            if body.count >= 4, body[0] == 0x1A, body[2] == 0x08 { v = Float(body[3]) }
            guard Int(v) < settings[i].steps else { return [0x08, 3] }
        case .float(let limits):
            if body.count == 7, Array(body[0..<3]) == [0x1A, 5, 0x0D] { v = Float(bitPattern: body[3...6].reversed().reduce(0) { $0 << 8 | UInt32($1) }) }
            guard limits.contains(v) else { return [0x08, 3] }
        }
        // In 2D the screen itself stays as large, so it looks smaller further away.
        if type == Self.distance, let s = settings.firstIndex(where: { $0.write == Self.size }),
           !settings.contains(where: { ($0.write == Self.ultrawide || $0.write == Self.sideBySide) && $0.value == 1 }) {
            settings[s].value *= settings[i].value / v
            show(settings[s])
        }
        settings[i].value = v
        show(settings[i])
        follows(type, v)
        onWrite?(type, Int((v * (type == Self.size ? 100 : type == Self.distance ? 10 : 1)).rounded()))
        return []
    }

    public init(port wanted: UInt16 = 0) {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        self.listener = listener
        _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = wanted.bigEndian
        var again: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &again, 4)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                precondition(bind(listener, $0, size) == 0 && listen(listener, 8) == 0 && getsockname(listener, $0, &size) == 0)
            }
        }
        port = UInt16(bigEndian: a.sin_port)
        Thread { [self] in
            while case let c = accept(listener, nil, nil), c >= 0 {
                _ = fcntl(c, F_SETFD, FD_CLOEXEC)
                var on: Int32 = 1
                setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
                setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &on, 4)
                lock.withLock { clients.insert(c); accepted += 1 }
                Thread { [self] in serve(c) }.start()
            }
        }.start()
    }

    /// Without a network and without threads: answers only in `pump`.
    public init(byHand: Void) { (port, listener) = (0, -1) }

    /// The other end of a new connection. The caller closes it.
    public func connect() -> Int32 {
        var ends: [Int32] = [0, 0]
        precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0)
        for e in ends {
            var on: Int32 = 1
            setsockopt(e, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
            _ = fcntl(e, F_SETFL, O_NONBLOCK)
        }
        lock.withLock { byHand[ends[1]] = []; clients.insert(ends[1]); accepted += 1 }
        return ends[0]
    }
    private var byHand: [Int32: [UInt8]] = [:]
    private var outgoing: [(due: Double, client: Int32, bytes: [UInt8])] = []
    /// How long an answer takes in `pump`.
    public var delay = 0.002
    /// When `pump` has something to say next.
    public var nextAnswer: Double? { lock.withLock { outgoing.first?.due } }

    /// Takes in what has come, and sends the answers that are due.
    public func pump() {
        lock.withLock {
            var bytes = [UInt8](repeating: 0, count: 4096)
            for c in byHand.keys.sorted() {
                var n = recv(c, &bytes, bytes.count, 0)
                while n > 0 { byHand[c]! += bytes[0..<n]; n = recv(c, &bytes, bytes.count, 0) }
                while let b = byHand[c], b.count >= 6, case let size = b[2...5].reduce(0, { $0 << 8 | Int($1) }), b.count >= 6 + size {
                    byHand[c] = Array(b[(6 + size)...])
                    if let said = answer(Int(b[0]) << 8 | Int(b[1]), Array(b[6..<(6 + size)])) { outgoing.append((max(now() + delay, outgoing.last?.due ?? 0), c, said)) }
                }
                if n == 0 || (n < 0 && errno != EAGAIN) {
                    byHand[c] = nil
                    clients.remove(c)
                    outgoing.removeAll { $0.client == c }
                    close(c)
                }
            }
            while let next = outgoing.first, next.due <= now() { outgoing.removeFirst(); write(next.client, next.bytes) }
        }
    }
    /// They refuse everything, or say nothing at all, until nil.
    public func hush(_ r: Reply?) { lock.withLock { hushed = r } }
    private var hushed: Reply?

    public var calls: [Call] { lock.withLock { seen } }
    public var heartbeats: Int { lock.withLock { beats } }
    public var connections: Int { lock.withLock { accepted } }
    /// Scene modes asked for, in order.
    public var sceneModes: [Int] { calls.filter { $0.type == 0x2829 }.map { Int($0.body.last!) } }

    public func on(_ type: Int, _ r: Reply) { lock.withLock { replies[type] = r } }
    public func silence() { lock.withLock { replies = [:]; fallback = .silent } }
    public func split(into n: Int) { lock.withLock { chunk = n } }
    /// Shutdown, not close: the serving thread owns the descriptor.
    public func drop() { lock.withLock { for c in clients { shutdown(c, SHUT_RDWR) } } }
    public func shutDown() { close(listener); drop() }
    public func send(_ bytes: [UInt8]) { lock.withLock { for c in clients { write(c, bytes) } } }
    public func press(_ button: UInt8, down: Bool) { send(Self.key(button, down: down)) }

    public static func frame(_ type: Int, _ body: [UInt8]) -> [UInt8] {
        [UInt8(type >> 8), UInt8(type & 255), 0, 0, UInt8(body.count >> 8), UInt8(body.count & 255)] + body
    }
    public static func answer(_ type: Int, id: [UInt8], _ inner: [UInt8]) -> [UInt8] {
        frame(type, [id[0] & 0x7F] + id[1...] + [0x22, UInt8(inner.count)] + inner)
    }
    public static func key(_ button: UInt8, down: Bool) -> [UInt8] {
        frame(0x272E, [button, 0, 0, 0, down ? 1 : 2, 0, 0, 0] + [UInt8](repeating: 0xAB, count: 56))
    }

    private func write(_ c: Int32, _ bytes: [UInt8]) {
        var i = 0
        while i < bytes.count {
            let part = Array(bytes[i..<(i + min(chunk, bytes.count - i))])
            guard Darwin.send(c, part, part.count, 0) == part.count else { return }
            i += part.count
        }
    }

    private func readExactly(_ c: Int32, _ n: Int) -> [UInt8]? {
        var b = [UInt8](repeating: 0, count: n)
        return n == 0 || recv(c, &b, n, MSG_WAITALL) == n ? b : nil
    }

    /// To one message. Nil when they say nothing.
    private func answer(_ type: Int, _ body: [UInt8]) -> [UInt8]? {
        if type == 10000 {
            beats += 1
            return Self.frame(type, body)
        }
        let id = Array(body[0..<4]), asked = Array(body.dropFirst(4))
        seen.append(Call(type: type, body: asked))
        if hushed == nil, let said = written(type, asked) { return Self.answer(type, id: id, said) }
        switch hushed ?? replies[type] ?? fallback {
        case .value(let v): return Self.answer(type, id: id, v)
        case .refuse: return Self.answer(type, id: id, [0x08, 3])
        case .silent: return nil
        }
    }

    private func serve(_ c: Int32) {
        while let h = readExactly(c, 6), let body = readExactly(c, h[2...5].reduce(0) { $0 << 8 | Int($1) }) {
            let type = Int(h[0]) << 8 | Int(h[1])
            lock.withLock { if let said = answer(type, body) { write(c, said) } }
        }
        lock.withLock { _ = clients.remove(c) }
        close(c)
    }
}
