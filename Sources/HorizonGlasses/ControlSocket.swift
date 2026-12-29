import Darwin
import Foundation
import HorizonCore

/// Where the control channel is. Anything but this Mac itself is only ever reached through the glasses'
/// own USB network link.
public struct ControlEndpoint: Equatable, Sendable {
    /// HORIZON_GLASSES=simulated talks to `horizon-probe simulate-glasses` instead.
    public static let glasses = ProcessInfo.processInfo.environment["HORIZON_GLASSES"] == "simulated"
        ? ControlEndpoint(host: "127.0.0.1", port: 52997) : ControlEndpoint(host: "169.254.2.1", port: 52999)
    public var host: String
    public var port: UInt16

    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }

    var isLocal: Bool { host == "127.0.0.1" }
}

struct ControlError: LocalizedError {
    var message: String
    var noNetwork = false
    var errorDescription: String? { message }
}

func uptime() -> TimeInterval { Clock.standIn?.now ?? Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

/// One connection. Can only send what `ControlWire` allows.
final class ControlSocket {
    let fd: Int32
    private var buffer = [UInt8](repeating: 0, count: 16384)

    /// For tests: the other end of a connection to glasses that are not there.
    nonisolated(unsafe) static var standIn: (() throws -> Int32)?

    init(_ endpoint: ControlEndpoint) throws {
        if let connect = Self.standIn { fd = try connect(); return }
        var interfaceIndex: UInt32 = 0
        if !endpoint.isLocal {
            guard let name = Self.interface() else { throw ControlError(message: "The glasses' network link is not there.", noNetwork: true) }
            interfaceIndex = if_nametoindex(name)
            guard interfaceIndex != 0 else { throw ControlError(message: "The glasses' network link went away.", noNetwork: true) }
        }
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { throw ControlError(message: "No socket.") }
        do {
            _ = fcntl(s, F_SETFD, FD_CLOEXEC)
            var on: Int32 = 1
            setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
            setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &on, 4)
            var seconds: Int32 = 2
            setsockopt(s, IPPROTO_TCP, TCP_CONNECTIONTIMEOUT, &seconds, 4)
            var timeout = timeval(tv_sec: 1, tv_usec: 0)
            setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            // Never leaves by another interface.
            if interfaceIndex != 0, setsockopt(s, IPPROTO_IP, IP_BOUND_IF, &interfaceIndex, 4) != 0 {
                throw ControlError(message: "Cannot stay on the glasses' network link.")
            }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = endpoint.port.bigEndian
            guard inet_pton(AF_INET, endpoint.host, &address.sin_addr) == 1 else { throw ControlError(message: "Bad address.") }
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard connected == 0 else { throw ControlError(message: "Cannot reach the glasses: \(String(cString: strerror(errno))).") }
        } catch {
            close(s)
            throw error
        }
        fd = s
    }

    deinit { close(fd) }

    func send(_ frame: ControlWire.Frame) throws {
        var sent = 0
        while sent < frame.bytes.count {
            let n = frame.bytes[sent...].withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { throw ControlError(message: "The glasses stopped listening.") }
            sent += n
        }
    }

    /// Call when `poll` says there is something.
    func receive() throws -> ArraySlice<UInt8> {
        let n = recv(fd, &buffer, buffer.count, MSG_DONTWAIT)
        if n > 0 { return buffer[0..<n] }
        if n < 0, errno == EAGAIN || errno == EINTR { return [] }
        throw ControlError(message: "The glasses closed the control link.")
    }

    /// Same rule as GlassesLink.interface() in HorizonSystem, which this module may not depend on.
    static func interface() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        for i in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let p = i?.pointee, let a = p.ifa_addr, a.pointee.sa_family == UInt8(AF_INET) else { continue }
            let address = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            if address >> 8 == 0xA9FE02 { return String(cString: p.ifa_name) }
        }
        return nil
    }
}

/// Waits until one of `fds` has something to read or was closed. Negative descriptors are ignored.
func waitReadable(_ fds: [Int32], timeout: TimeInterval) -> [Bool] {
    if let c = Clock.standIn { return c.wait(fds, timeout: timeout) }
    var polls = fds.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
    let n = poll(&polls, nfds_t(polls.count), Int32((max(0, timeout) * 1000).rounded(.up)))
    return polls.map { n > 0 && $0.revents != 0 }
}
