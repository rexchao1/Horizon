import Darwin
import Foundation

/// The guardian's own work: hand the buttons back to the glasses.
public enum ButtonRestorer {
    /// Tries until the glasses say yes or `limit` seconds have passed.
    public static func restore(_ endpoint: ControlEndpoint, limit: TimeInterval = 20) -> Bool {
        let end = uptime() + limit
        var id: UInt32 = 0
        while uptime() < end {
            id += 1
            if (try? attempt(endpoint, id: id, until: min(end, uptime() + 2))) == true { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }

    private static func attempt(_ endpoint: ControlEndpoint, id: UInt32, until end: TimeInterval) throws -> Bool {
        let socket = try ControlSocket(endpoint)
        let write = ControlWire.Write.sceneMode(.glasses)
        try socket.send(ControlWire.frame(write, id: id))
        var framer = ControlWire.Framer()
        while case let left = end - uptime(), left > 0 {
            let bytes = waitReadable([socket.fd], timeout: left)[0] ? try socket.receive() : []
            for case .answer(let a) in framer.append(bytes, at: uptime()) where a.id == id && a.type == write.type { return a.accepted }
        }
        return false
    }
}

/// The app's end of a running `horizon-guardian`. The guardian reads a pipe that only this process holds
/// open, so however this process ends, the guardian sees the pipe close.
final class Guardian {
    static let ready = "ready\n"
    static let done = "done"

    /// The guardian's stdout: "ready" once it is on watch, closed if it dies.
    var output: Int32 { fromGuardian.fileHandleForReading.fileDescriptor }
    private(set) var isReady = false
    private let process = Process()
    private let toGuardian = Pipe()
    private let fromGuardian = Pipe()

    init(executable: URL, endpoint: ControlEndpoint) throws {
        let line = toGuardian.fileHandleForWriting.fileDescriptor
        // Another child of the app holding this end would keep the guardian waiting after the app is gone.
        _ = fcntl(line, F_SETFD, FD_CLOEXEC)
        _ = fcntl(line, F_SETNOSIGPIPE, 1)
        process.executableURL = executable
        process.arguments = ["--host", endpoint.host, "--port", String(endpoint.port)]
        process.standardInput = toGuardian
        process.standardOutput = fromGuardian
        process.standardError = FileHandle.nullDevice
        try process.run()
        // Our copies of the guardian's ends, or its death would go unseen.
        try? toGuardian.fileHandleForReading.close()
        try? fromGuardian.fileHandleForWriting.close()
    }

    /// Call when `output` is readable. False means the guardian is gone.
    func readOutput() -> Bool {
        var bytes = [UInt8](repeating: 0, count: 64)
        let n = read(output, &bytes, bytes.count)
        if n > 0 { isReady = true }
        return n > 0 || (n < 0 && errno == EINTR)
    }

    /// `restored` false makes the guardian give the buttons back itself.
    func finish(restored: Bool) {
        if restored { try? toGuardian.fileHandleForWriting.write(contentsOf: Data(Self.done.utf8)) }
        try? toGuardian.fileHandleForWriting.close()
    }
}

/// What `horizon-guardian` runs.
public enum GuardianMain {
    public static func run(_ arguments: [String]) -> Int32 {
        guard let endpoint = endpoint(arguments) else { return EX_USAGE }
        // It must outlive whatever ends the app: Ctrl-C, a closed terminal, a kill of the whole group.
        for s in [SIGINT, SIGHUP, SIGTERM, SIGPIPE] { signal(s, SIG_IGN) }
        setsid()
        FileHandle.standardOutput.write(Data(Guardian.ready.utf8))

        var heard = Data()
        var bytes = [UInt8](repeating: 0, count: 64)
        while true {
            let n = read(STDIN_FILENO, &bytes, bytes.count)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { break }
            if heard.count < 64 { heard.append(contentsOf: bytes[0..<n]) }
        }
        if heard == Data(Guardian.done.utf8) { return EX_OK }
        return ButtonRestorer.restore(endpoint) ? EX_OK : EX_UNAVAILABLE
    }

    static func endpoint(_ arguments: [String]) -> ControlEndpoint? {
        var endpoint = ControlEndpoint.glasses
        var rest = arguments[...]
        while let key = rest.popFirst() {
            guard let value = rest.popFirst() else { return nil }
            switch key {
            case "--host": endpoint.host = value
            case "--port":
                guard let port = UInt16(value) else { return nil }
                endpoint.port = port
            default: return nil
            }
        }
        return endpoint
    }
}
