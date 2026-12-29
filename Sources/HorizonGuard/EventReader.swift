import Foundation

/// Reads the log back, for `horizon-probe events`.
public struct EventReader {
    public struct Event {
        public var time: Double, up: Double, by: String, pid: Int, version: String, name: String
        public var values: [(key: String, value: String)]
        public var raw: String
    }
    public private(set) var events: [Event] = []

    public init(_ directory: URL) {
        for f in EventLog.files(in: directory) {
            // A line cut off by a full disk or a power cut is left out.
            for line in (try? String(contentsOf: f, encoding: .utf8))?.split(separator: "\n") ?? [] { if let e = Self.event(line) { events.append(e) } }
        }
        // Two processes write, each a little late.
        events = events.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element)
    }

    private static func event(_ line: Substring) -> Event? {
        guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], let t = o["t"] as? Double, let name = o["e"] as? String else { return nil }
        let own: Set<String> = ["t", "up", "by", "pid", "v", "e"]
        let values = o.filter { !own.contains($0.key) }.sorted { $0.key < $1.key }.map { k, v in
            (key: k, value: (v as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() ? ($0.boolValue ? "yes" : "no") : "\($0)" } ?? "\(v)")
        }
        return Event(time: t, up: o["up"] as? Double ?? 0, by: o["by"] as? String ?? "?", pid: o["pid"] as? Int ?? 0, version: o["v"] as? String ?? "", name: name, values: values, raw: String(line))
    }

    /// From one "start" to the next, with what was written before it since the last one ended. Oldest first.
    public var sessions: [[Event]] {
        let starts = events.indices.filter { events[$0].name == "start" }
        return starts.enumerated().map { n, i in Array(events[i..<(n + 1 < starts.count ? starts[n + 1] : events.count)]) }
    }

    /// What was written around each "went wrong".
    public func marks(before: Double = 120, after: Double = 20) -> [[Event]] {
        // The app and the guardian both hear the shortcut; the guardian alone when the app is stuck.
        let app = events.filter { $0.name == "went wrong" && $0.by == "app" }
        return events.filter { e in e.name == "escape pressed" || e.name == "went wrong" && (e.by == "app" || !app.contains { abs($0.time - e.time) < 3 }) }
            .map { m in events.filter { $0.time >= m.time - before && $0.time <= m.time + after } }
    }

    public static func text(_ events: [Event]) -> String {
        let day = DateFormatter(), clock = DateFormatter()
        day.dateFormat = "EEEE d MMMM yyyy"
        clock.dateFormat = "HH:mm:ss.SSS"
        var last = "", lines: [String] = []
        for e in events {
            let date = Date(timeIntervalSince1970: e.time), d = "\(day.string(from: date)), Horizon \(e.version)"
            if d != last { lines.append(d); last = d }
            let values = e.values.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
            lines.append("\(clock.string(from: date))  \(e.by == "app" ? "" : "[\(e.by)] ")\(e.name)\(values.isEmpty ? "" : ": \(values)")")
        }
        return lines.joined(separator: "\n")
    }
}
