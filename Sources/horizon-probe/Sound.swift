import Foundation
import HorizonSystem

/// Lists the Mac's sound outputs. With --try it switches to another output and back within a second and moves the volume a little,
/// and that only when nobody has touched the Mac for two minutes. Watch changes made elsewhere with --seconds N.
func sound() {
    final class Box: @unchecked Sendable {
        private let lock = NSLock(); private var value: SoundOutput.State?
        var state: SoundOutput.State? { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
    }
    let box = Box()
    let output = SoundOutput { s in
        if s != box.state { print("  now \(s.currentID ?? "none")  volume \(s.volume.map { String(format: "%.3f", $0) } ?? "none")") }
        box.state = s
    }
    func wait(_ seconds: Double = 1, _ done: (SoundOutput.State) -> Bool) -> Bool {
        let end = Date(timeIntervalSinceNow: seconds)
        while Date() < end { if let s = box.state, done(s) { return true }; usleep(2000) }
        return box.state.map(done) ?? false
    }
    output.start()
    guard wait(5, { !$0.devices.isEmpty }), let before = box.state else { print("FAIL no outputs"); exit(1) }
    for d in before.devices { print("\(d.id == before.currentID ? "*" : " ") \(d.name)  [\(d.symbol)]  \(d.id)") }
    if flag("try") {
        guard idleSeconds() > 120 else { print("Someone is using this Mac, so nothing was changed."); exit(3) }
        var ok = true
        func check(_ name: String, _ good: Bool) { print("\(good ? "PASS" : "FAIL") \(name)"); ok = ok && good }
        if let v = before.volume, v > 0 {
            let t = output.setVolume(v > 0.5 ? v - 0.05 : v + 0.05)
            check("volume moved", wait { $0.settled >= t && abs(($0.volume ?? v) - v) > 0.01 })
            let u = output.setVolume(v)
            check("volume put back", wait { $0.settled >= u && abs(($0.volume ?? -1) - v) < 0.005 })
        } else { print("SKIP volume: none, or muted") }
        if let old = before.currentID, let other = before.devices.first(where: { $0.id != old }) {
            let began = Date()
            let t = output.setOutput(other.id)
            let switched = wait(0.4) { $0.settled >= t && $0.currentID == other.id }
            let u = output.setOutput(old)
            let back = wait(3) { $0.settled >= u && $0.currentID == old }
            check("switched to \(other.name)", switched)
            check("put back after \(Int(Date().timeIntervalSince(began) * 1000)) ms", back)
        } else { print("SKIP switching: only one output") }
        if !ok { exit(1) }
    }
    let end = Date(timeIntervalSinceNow: Double(option("seconds") ?? "0")!)
    while Date() < end { usleep(100_000) }
    output.stop()
}

private func idleSeconds() -> Double {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/ioreg")
    p.arguments = ["-c", "IOHIDSystem", "-r", "-d", "1"]
    p.standardOutput = out
    try? p.run()
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    guard let line = text.split(separator: "\n").first(where: { $0.contains("\"HIDIdleTime\"") }), let n = line.split(separator: " ").last.flatMap({ Double($0) }) else { return 0 }
    return n / 1e9
}
