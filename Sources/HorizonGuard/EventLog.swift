import Darwin
import Foundation

/// What Horizon writes down about itself, so that a session that went wrong can be explained afterwards. On this Mac only, readable by its owner only.
///
/// Nothing private can get in by accident: a value is a number, yes or no, words written in the source, or the name of a case.
/// There is no way to log a `String`, so no window title, app, key, serial number or network can be passed on without changing this file.
public final class EventLog: @unchecked Sendable {
    public struct Value: Sendable, Equatable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral {
        enum Kind: Equatable { case number(Double), flag(Bool), word(String) }
        let kind: Kind
        public init(stringLiteral s: StaticString) { kind = .word(s.description) }
        public init(integerLiteral n: Int) { kind = .number(Double(n)) }
        public init(booleanLiteral b: Bool) { kind = .flag(b) }
        public init(_ n: some BinaryInteger) { kind = .number(Double(n)) }
        /// To a hundredth.
        public init(_ n: Double) { kind = .number(n.isFinite ? (n * 100).rounded() / 100 : -1) }
        public init(_ b: Bool) { kind = .flag(b) }
        public init(words s: StaticString) { kind = .word(s.description) }
        /// A case without anything attached, by its name in the source.
        public init<E: CaseIterable>(_ e: E) { kind = .word(String(describing: e)) }

        var json: String {
            switch kind {
            case .number(let n): n == n.rounded() && abs(n) < 1e15 ? String(Int64(n)) : String(n)
            case .flag(let b): b ? "true" : "false"
            case .word(let s): Self.quoted(s)
            }
        }
        static func quoted(_ s: String) -> String { (try? JSONEncoder().encode(s)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"?\"" }
    }

    public struct Limits: Sendable {
        public var fileBytes = 256 * 1024
        public var files = 8
        /// In any ten seconds. Something that repeats without end must not push out what led to it.
        public var burst = 200
        public init() {}
    }

    private struct Entry { var wall: timeval, up: Double, name: String, values: [(String, Value)] }

    public let directory: URL
    private let limits: Limits
    private let head: String
    private let queue = DispatchQueue(label: "Horizon events", qos: .utility)
    private let lock = NSLock()
    // Under the lock, which is never held while writing.
    private var waiting: [Entry] = []
    private var isWriting = false
    private var burstBegan = -Double.infinity, inBurst = 0, dropped = 0
    // On the queue.
    private var file: Int32 = -1, size = 0, path: String?

    /// `by`: which of Horizon's processes is writing. Several may write to the same file.
    public init(directory: URL, by: StaticString, version: String, limits: Limits = Limits()) {
        self.directory = directory
        self.limits = limits
        head = "\"by\":\(Value(words: by).json),\"pid\":\(getpid()),\"v\":\(Value.quoted(String(version.filter { $0.isASCII && ($0.isNumber || $0 == ".") }.prefix(12))))"
    }
    deinit { if file >= 0 { close(file) } }

    /// Returns at once: takes a short lock, and another thread writes. Not for the drawing thread all the same.
    public func note(_ name: StaticString, _ values: KeyValuePairs<StaticString, Value> = [:]) {
        var now = timeval()
        gettimeofday(&now, nil)
        let up = upSeconds()
        let begins = lock.withLock { () -> Bool in
            if up - burstBegan > 10 {
                if dropped > 0 { waiting.append(Entry(wall: now, up: up, name: "left out", values: [("events", Value(dropped))])) }
                (burstBegan, inBurst, dropped) = (up, 0, 0)
            }
            inBurst += 1
            guard inBurst <= limits.burst else { dropped += 1; return false }
            waiting.append(Entry(wall: now, up: up, name: name.description, values: values.map { ($0.0.description, $0.1) }))
            defer { isWriting = true }
            return !isWriting
        }
        if begins { queue.async { [self] in write() } }
    }

    /// Until everything so far is in the file, but not longer than `seconds`. Before ending the process.
    public func flush(within seconds: Double = 0.3) {
        let done = DispatchSemaphore(value: 0)
        queue.async(qos: .userInitiated, flags: .enforceQoS) { [self] in write(); done.signal() }
        _ = done.wait(timeout: .now() + seconds)
    }

    private func write() {
        let entries = lock.withLock { () -> [Entry] in
            defer { waiting = []; isWriting = false }
            return waiting
        }
        for e in entries {
            var line = "{\"t\":\(e.wall.tv_sec).\(String(format: "%03d", e.wall.tv_usec / 1000)),\"up\":\(String(format: "%.3f", e.up)),\(head),\"e\":\(Value.quoted(e.name))"
            for (k, v) in e.values { line += ",\(Value.quoted(k)):\(v.json)" }
            append(Array((line + "}\n").utf8))
        }
    }

    private func append(_ bytes: [UInt8]) {
        // Another process may have gone on to a new file, or someone deleted this one.
        if file < 0 || size + bytes.count > limits.fileBytes || path.map({ access($0, F_OK) != 0 }) == true { open(room: bytes.count) }
        guard file >= 0 else { return }
        // One call for a whole line: with O_APPEND two processes cannot mix theirs.
        let n = bytes.withUnsafeBytes { Darwin.write(file, $0.baseAddress, $0.count) }
        if n > 0 { size += n }
    }

    private func open(room: Int) {
        if file >= 0 { close(file); file = -1 }
        let folder = directory.path(percentEncoded: false)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(folder, 0o700)
        let old = Self.files(in: directory)
        var target = directory.appending(path: String(format: "events-%018ld-%d.jsonl", Int(Date().timeIntervalSince1970 * 1e6), getpid()))
        if let last = old.last, let bytes = try? FileManager.default.attributesOfItem(atPath: last.path(percentEncoded: false))[.size] as? Int, bytes + room <= limits.fileBytes { target = last }
        else { for f in old.dropLast(max(0, limits.files - 1)) { try? FileManager.default.removeItem(at: f) } }
        let name = target.path(percentEncoded: false)
        file = Darwin.open(name, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard file >= 0 else { path = nil; return }
        fchmod(file, 0o600)
        path = name
        size = Int(lseek(file, 0, SEEK_END))
    }

    /// Oldest first.
    public static func files(in directory: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("events-") && $0.pathExtension == "jsonl" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}

/// Seconds the Mac has been awake, so that sleep does not look like waiting.
public func upSeconds() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

/// Where the log is, for the app, the guardian and the probe alike.
public func eventDirectory(data: URL) -> URL { data.appending(path: "Events", directoryHint: .isDirectory) }
public func horizonDataDirectory() -> URL {
    ProcessInfo.processInfo.environment["HORIZON_DATA_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? URL.applicationSupportDirectory.appending(path: "Horizon", directoryHint: .isDirectory)
}
