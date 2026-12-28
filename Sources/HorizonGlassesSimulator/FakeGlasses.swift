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
        public var read: Int, write: Int, count: Int?, value: Int, steps: Int
        public init(read: Int, write: Int, count: Int?, value: Int, steps: Int) { (self.read, self.write, self.count, self.value, self.steps) = (read, write, count, value, steps) }
    }
    private var settings: [Setting] = []
    /// Hears of every setting written.
    public var onWrite: ((Int, Int) -> Void)?

    public func use(_ all: [Setting]) {
        lock.withLock {
            settings = all
            for s in all {
                replies[s.read] = .value([0x10, UInt8(s.value)])
                if let c = s.count { replies[c] = .value([0x10, UInt8(s.steps)]) }
            }
        }
    }

    /// As if chosen in the glasses' own menu. `id` is the one that writes it, or for a setting nobody writes, the one that reads it.
    public func set(_ id: Int, to v: Int) {
        lock.withLock {
            guard let i = settings.firstIndex(where: { $0.write == id || $0.read == id }) else { return }
            settings[i].value = v
            replies[settings[i].read] = .value([0x10, UInt8(v)])
        }
        onWrite?(id, v)
    }

    private func written(_ type: Int, _ body: [UInt8]) {
        guard let i = settings.firstIndex(where: { $0.write == type }) else { return }
        // An empty request writes 0 on the real glasses too.
        let v = body.count >= 4 && body[0] == 0x1A && body[2] == 0x08 ? Int(body[3]) : 0
        guard v < settings[i].steps else { replies[type] = .refuse; return }
        settings[i].value = v
        replies[type] = .value([])
        replies[settings[i].read] = .value([0x10, UInt8(v)])
        onWrite?(type, v)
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

    private func serve(_ c: Int32) {
        while let h = readExactly(c, 6), let body = readExactly(c, h[2...5].reduce(0) { $0 << 8 | Int($1) }) {
            let type = Int(h[0]) << 8 | Int(h[1])
            lock.withLock {
                if type == 10000 {
                    beats += 1
                    write(c, Self.frame(type, body))
                    return
                }
                seen.append(Call(type: type, body: Array(body.dropFirst(4))))
                written(type, Array(body.dropFirst(4)))
                switch replies[type] ?? fallback {
                case .value(let v): write(c, Self.answer(type, id: Array(body[0..<4]), v))
                case .refuse: write(c, Self.answer(type, id: Array(body[0..<4]), [0x08, 3]))
                case .silent: break
                }
            }
        }
        lock.withLock { _ = clients.remove(c) }
        close(c)
    }
}
