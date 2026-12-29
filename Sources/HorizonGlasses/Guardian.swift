import Darwin
import Foundation
import HorizonCore

/// What Horizon has changed on the glasses by itself and must put back.
struct Owed: Equatable {
    /// A setting Horizon changed: what was there before, and what Horizon may have made of it. Anything else found there is the user's.
    struct Loan: Equatable {
        var former: Int
        var values: Set<Int>
    }
    var buttons = false
    var loans: [ControlWire.Setting: Loan] = [:]

    var isNothing: Bool { self == Owed() }

    /// One line for the guardian: "owe buttons 10023:2:0,1".
    var line: String {
        (["owe"] + (buttons ? ["buttons"] : []) + loans.sorted { $0.key.rawValue < $1.key.rawValue }
            .map { "\($0.key.rawValue):\($0.value.former):\($0.value.values.sorted().map(String.init).joined(separator: ","))" }).joined(separator: " ") + "\n"
    }

    init() {}
    init?(line: some StringProtocol) {
        let words = line.split(separator: " ")
        guard words.first == "owe" else { return nil }
        for w in words.dropFirst() {
            if w == "buttons" { buttons = true; continue }
            let p = w.split(separator: ":")
            guard p.count == 3, let s = UInt16(p[0]).flatMap(ControlWire.Setting.init), let former = Int(p[1]), s.range.contains(former) else { return nil }
            loans[s] = Loan(former: former, values: Set(p[2].split(separator: ",").compactMap { Int($0) }))
        }
    }
}

/// The guardian's own work: put back what Horizon left behind.
enum Restorer {
    /// Tries for `patience` seconds with glasses that are there, and waits up to `absence` for glasses that are not:
    /// they keep their settings without power, so unplugging them must not make a change of Horizon's permanent.
    static func restore(_ endpoint: ControlEndpoint, _ owed: Owed, patience: TimeInterval = 20, absence: TimeInterval = 600) -> Bool {
        var left = owed, tried = 0.0
        let end = uptime() + absence
        while !left.isNothing, tried < patience, uptime() < end {
            let began = uptime()
            if let socket = try? ControlSocket(endpoint) {
                try? attempt(Conversation(socket), &left)
                if left.isNothing { return true }
                pause()
                tried += uptime() - began
            } else { pause() }
        }
        return left.isNothing
    }

    private static func pause() { if Clock.standIn != nil { _ = waitReadable([], timeout: 0.5) } else { Thread.sleep(forTimeInterval: 0.5) } }

    private static func attempt(_ c: Conversation, _ left: inout Owed) throws {
        if left.buttons, try c.ask(.sceneMode(.glasses))?.accepted == true { left.buttons = false }
        // Ultrawide last: the glasses are busy for seconds after it.
        for (s, loan) in left.loans.sorted(by: { !$0.key.changesDisplay && $1.key.changesDisplay }) {
            guard let now = try c.ask(s.query).flatMap(s.value) else { continue }
            if now == loan.former || !loan.values.contains(now) { left.loans[s] = nil }
            else if try c.ask(.setting(s, loan.former))?.accepted == true { left.loans[s] = nil }
        }
    }

    /// One question after another.
    private final class Conversation {
        private let socket: ControlSocket
        private var framer = ControlWire.Framer()
        private var id: UInt32 = 0
        init(_ socket: ControlSocket) { self.socket = socket }

        func ask(_ q: ControlWire.Query) throws -> ControlWire.Answer? { id += 1; return try answer(ControlWire.frame(q, id: id), q.rawValue) }
        func ask(_ w: ControlWire.Write) throws -> ControlWire.Answer? { id += 1; return try answer(ControlWire.frame(w, id: id), w.type) }

        private func answer(_ frame: ControlWire.Frame, _ type: UInt16) throws -> ControlWire.Answer? {
            try socket.send(frame)
            let end = uptime() + 2
            while case let left = end - uptime(), left > 0 {
                let bytes = waitReadable([socket.fd], timeout: left)[0] ? try socket.receive() : []
                for case .answer(let a) in framer.append(bytes, at: uptime()) where a.id == id && a.type == type { return a }
            }
            return nil
        }
    }
}

/// The app's end of a running `horizon-guardian`. The guardian reads a pipe that only this process holds
/// open, so however this process ends, the guardian sees the pipe close, and puts back what it was last told of.
final class Guardian {
    static let ready = "ready\n"

    /// The guardian's stdout: "ready" once it is on watch, closed if it dies.
    var output: Int32 { fromGuardian.fileHandleForReading.fileDescriptor }
    private(set) var isReady = false
    private var told = Owed()
    private let process = Process()
    private let toGuardian = Pipe()
    private let fromGuardian = Pipe()

    init(executable: URL, endpoint: ControlEndpoint) throws {
        let line = toGuardian.fileHandleForWriting.fileDescriptor
        // Another child of the app holding this end would keep the guardian waiting after the app is gone.
        _ = fcntl(line, F_SETFD, FD_CLOEXEC)
        _ = fcntl(line, F_SETNOSIGPIPE, 1)
        if let c = Clock.standIn {
            // The same work on a thread of this process.
            let (from, to) = (toGuardian.fileHandleForReading.fileDescriptor, fromGuardian.fileHandleForWriting)
            c.thread { [toGuardian] in withExtendedLifetime(toGuardian) { _ = GuardianMain.watch(from, to, endpoint) } }
            return
        }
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

    /// Once this returns the pipe holds it, so it counts even if this process is killed at once.
    func tell(_ owed: Owed) {
        guard owed != told else { return }
        told = owed
        try? toGuardian.fileHandleForWriting.write(contentsOf: Data(owed.line.utf8))
    }

    /// The guardian puts back what it was last told of, then ends.
    func finish() { try? toGuardian.fileHandleForWriting.close() }
}

/// What `horizon-guardian` runs.
public enum GuardianMain {
    public static func run(_ arguments: [String]) -> Int32 {
        guard let endpoint = endpoint(arguments) else { return EX_USAGE }
        // It must outlive whatever ends the app: Ctrl-C, a closed terminal, a kill of the whole group.
        for s in [SIGINT, SIGHUP, SIGTERM, SIGPIPE] { signal(s, SIG_IGN) }
        setsid()
        FileHandle.standardOutput.write(Data(Guardian.ready.utf8))

        var owed = Owed()
        while let line = readLine(strippingNewline: false) {
            // A line cut off by a kill was never acted on either: Horizon changes something only after telling.
            if line.hasSuffix("\n"), let o = Owed(line: line.dropLast()) { owed = o }
        }
        return Restorer.restore(endpoint, owed) ? EX_OK : EX_UNAVAILABLE
    }

    /// For tests, without a process.
    static func watch(_ input: Int32, _ output: FileHandle, _ endpoint: ControlEndpoint) -> Bool {
        try? output.write(contentsOf: Data(Guardian.ready.utf8))
        var owed = Owed(), text = "", bytes = [UInt8](repeating: 0, count: 4096)
        while true {
            _ = waitReadable([input], timeout: 3600)
            let n = read(input, &bytes, bytes.count)
            guard n > 0 else { break }
            text += String(decoding: bytes[0..<n], as: UTF8.self)
            while let end = text.firstIndex(of: "\n") {
                if let o = Owed(line: text[..<end]) { owed = o }
                text = String(text[text.index(after: end)...])
            }
        }
        return Restorer.restore(endpoint, owed)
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
