import Foundation
import HorizonGlasses

/// Shows the glasses' own settings, waiting for the glasses if they are off. With --set NAME=VALUE changes them, reads them back,
/// and keeps what was there before in --save FILE, if that does not exist yet. --restore FILE puts it back.
func glassesSettings() throws {
    typealias Setting = ControlWire.Setting
    func value(of name: String) -> String? { arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil } }
    let glasses = GlassesControl()
    glasses.start()
    defer { glasses.stop() }
    let end = Date(timeIntervalSinceNow: Double(value(of: "--wait") ?? "10")!)
    func wait(_ done: () -> Bool) -> Bool {
        while Date() < end { if done() { return true }; Thread.sleep(forTimeInterval: 0.05) }
        return done()
    }
    func show() { print("firmware \(glasses.state.firmware ?? "?")  chip \(glasses.state.chipTemperature.map { "\($0)" } ?? "?") °C  " + Setting.allCases.map { "\($0)=\(glasses.state.settings[$0].map(String.init) ?? "?")" }.joined(separator: "  ")) }
    // Every setting is asked for once after connecting; the last one answered means all were.
    guard wait({ glasses.state.settings[.sleepsWhenTakenOff] != nil && glasses.state.chipTemperature != nil }) || !glasses.state.settings.isEmpty else {
        print("FAIL no answer: \(glasses.state.link)")
        exit(1)
    }
    show()
    var wanted: [(Setting, Int)] = []
    if let text = value(of: "--set") {
        for part in text.split(separator: ",") {
            let p = part.split(separator: "=").map(String.init)
            guard p.count == 2, let s = Setting.allCases.first(where: { "\($0)" == p[0] }), let v = Int(p[1]), s.range.contains(v) else { print("? \(part)"); exit(2) }
            wanted.append((s, v))
        }
    }
    if let file = value(of: "--restore") {
        let old = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: URL(fileURLWithPath: file)))
        wanted += Setting.allCases.compactMap { s in old["\(s)"].map { (s, $0) } }
    }
    if let file = value(of: "--save"), !FileManager.default.fileExists(atPath: file) {
        let now = Dictionary(uniqueKeysWithValues: glasses.state.settings.map { ("\($0.key)", $0.value) })
        try JSONEncoder().encode(now).write(to: URL(fileURLWithPath: file))
    }
    // Each picture mode has its own distance and size, and in 2D the distance changes the size. So in this order.
    let order: [Setting] = [.sideBySide, .ultrawide, .screenDistance, .screenSize]
    wanted.sort { (order.firstIndex(of: $0.0) ?? -1) < (order.firstIndex(of: $1.0) ?? -1) }
    for (s, v) in wanted where s == .screenSize || glasses.state.settings[s] != v {
        let ticket = glasses.set(s, to: v)
        let ok = wait { glasses.state.settled[s, default: 0] >= ticket && glasses.state.settings[s] == v }
        print("\(ok ? "PASS" : "FAIL") \(s) = \(v)")
        if !ok { show(); exit(1) }
    }
    if !wanted.isEmpty { show() }
}
