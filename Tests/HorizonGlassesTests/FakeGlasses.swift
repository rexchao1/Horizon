import Darwin
import Foundation

/// A TCP server on 127.0.0.1 that speaks as the glasses are believed to. Decodes frames by itself, so a
/// mistake in ControlWire cannot hide.
final class FakeGlasses: @unchecked Sendable {
    struct Call: Equatable { var type: Int; var body: [UInt8] }
    enum Reply { case value([UInt8]), refuse, silent }

    let port: UInt16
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

    init() {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        self.listener = listener
        _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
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

    var calls: [Call] { lock.withLock { seen } }
    var heartbeats: Int { lock.withLock { beats } }
    var connections: Int { lock.withLock { accepted } }
    /// Scene modes asked for, in order.
    var sceneModes: [Int] { calls.filter { $0.type == 0x2829 }.map { Int($0.body.last!) } }

    func on(_ type: Int, _ r: Reply) { lock.withLock { replies[type] = r } }
    func silence() { lock.withLock { replies = [:]; fallback = .silent } }
    func split(into n: Int) { lock.withLock { chunk = n } }
    /// Shutdown, not close: the serving thread owns the descriptor.
    func drop() { lock.withLock { for c in clients { shutdown(c, SHUT_RDWR) } } }
    func shutDown() { close(listener); drop() }
    func send(_ bytes: [UInt8]) { lock.withLock { for c in clients { write(c, bytes) } } }
    func press(_ button: UInt8, down: Bool) { send(Self.key(button, down: down)) }

    static func frame(_ type: Int, _ body: [UInt8]) -> [UInt8] {
        [UInt8(type >> 8), UInt8(type & 255), 0, 0, UInt8(body.count >> 8), UInt8(body.count & 255)] + body
    }
    static func answer(_ type: Int, id: [UInt8], _ inner: [UInt8]) -> [UInt8] {
        frame(type, [id[0] & 0x7F] + id[1...] + [0x22, UInt8(inner.count)] + inner)
    }
    static func key(_ button: UInt8, down: Bool) -> [UInt8] {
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
