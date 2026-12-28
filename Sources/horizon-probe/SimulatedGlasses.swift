import CVirtualDisplay
import Foundation
import HorizonGlassesSimulator

/// Stands in for a 1S: a display macOS takes for the glasses, and their control link on this Mac. Run the app with
/// HORIZON_GLASSES=simulated and HORIZON_REPLAY_MOTION. Adds a display, so ask first.
/// With --link-only there is no display, only the control link: enough for `horizon-probe settings`.
/// Lines on standard input act on it: "unplug SECONDS", "press N", "set ID VALUE" as if in the glasses' own menu, "screen SECONDS"
/// for an ordinary screen beside them (as when the Mac's lid is opened: the monitors must be arranged again), "quit".
enum SimulatedGlasses {
    nonisolated(unsafe) static var display: HZVirtualDisplay?
    nonisolated(unsafe) static var screen: HZVirtualDisplay?

    /// Never the glasses' wide 3840 × 1080: as a virtual display it crashed WindowServer. With Ultrawide on they only
    /// disconnect and come back as they were, so what Horizon does with the wide picture needs the real ones.
    static func plugIn() throws {
        display = try HZVirtualDisplay(name: "XREAL 1S (simulated)", serial: 9001, sizes: [NSValue(size: NSSize(width: 1920, height: 1200))],
                                       hiDPI: false, refreshRates: [120, 90, 60], terminated: { print("macOS took the display away") })
    }
    static func unplug() { display?.invalidate(); display = nil }

    static func main() throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        let glasses = FakeGlasses(port: 52997)
        glasses.use(FakeGlasses.settings1S)
        glasses.busyFor = 4
        // Only the control link, so no display is added: for the settings.
        let linkOnly = arguments.contains("--link-only")
        let queue = DispatchQueue(label: "plug")
        glasses.onWrite = { type, value in
            print("setting \(type) = \(value)")
            guard type == 10278, !linkOnly else { return }
            queue.async {
                unplug()
                Thread.sleep(forTimeInterval: 2)
                try? plugIn()
            }
        }
        if linkOnly { print("READY without a display") } else {
            try plugIn()
            print("READY \(display!.displayID)")
        }
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { unplug(); exit(0) }
        term.resume()
        Thread {
            while let line = readLine() {
                let w = line.split(separator: " ").map(String.init), n = w.count > 1 ? Double(w[1]) ?? 0 : 0
                switch w.first {
                case "unplug": queue.async { unplug(); glasses.drop(); Thread.sleep(forTimeInterval: n); if !linkOnly { try? plugIn() } }
                // Anchor cannot be written, only read.
                case "set" where w.count > 2 && w[1] == "10404": glasses.on(10404, .value(w[2] == "0" ? [] : [0x10, 1]))
                case "set": if w.count > 2, let id = Int(w[1]), let v = Int(w[2]) { glasses.turn(id, to: Float(v)); glasses.onWrite?(id, v) }
                case "screen":
                    queue.async {
                        screen = try? HZVirtualDisplay(name: "Beside (simulated screen)", serial: 9003, sizes: [NSValue(size: NSSize(width: 1920, height: 1080))], hiDPI: false, refreshRates: [60], terminated: {})
                        Thread.sleep(forTimeInterval: n)
                        screen?.invalidate()
                        screen = nil
                    }
                case "press": glasses.press(UInt8(n), down: true); glasses.press(UInt8(n), down: false)
                case "quit": unplug(); exit(0)
                default: print("? \(line)")
                }
            }
        }.start()
        // WindowServer's messages about the display arrive on the main queue.
        dispatchMain()
    }
}
