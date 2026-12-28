import CVirtualDisplay
import Foundation
import HorizonGlassesSimulator

/// Stands in for a 1S: a display macOS takes for the glasses, and their control link on this Mac. Run the app with
/// HORIZON_GLASSES=simulated and HORIZON_REPLAY_MOTION. Adds a display, so ask first.
/// Lines on standard input act on it: "unplug SECONDS", "press N", "set ID VALUE" as if in the glasses' own menu, "screen SECONDS"
/// for an ordinary screen beside them (as when the Mac's lid is opened: the monitors must be arranged again), "quit".
enum SimulatedGlasses {
    nonisolated(unsafe) static var display: HZVirtualDisplay?
    nonisolated(unsafe) static var screen: HZVirtualDisplay?

    static func plugIn(ultrawide: Bool) throws {
        // As the real ones: the wide mode is offered only while Ultrawide is on.
        let sizes = ultrawide ? [NSSize(width: 3840, height: 1080), NSSize(width: 1920, height: 1200)] : [NSSize(width: 1920, height: 1200)]
        display = try HZVirtualDisplay(name: "XREAL 1S (simulated)", serial: ultrawide ? 9002 : 9001, sizes: sizes.map { NSValue(size: $0) },
                                       hiDPI: false, refreshRates: ultrawide ? [60] : [120, 90, 60], terminated: { print("macOS took the display away") })
    }
    static func unplug() { display?.invalidate(); display = nil }

    static func main() throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        let glasses = FakeGlasses(port: 52997)
        // Ids and ranges as xreal-sense (MIT) read them from a real 1S.
        glasses.use([
            .init(read: 10011, write: 10012, count: 10010, value: 5, steps: 10), // brightness
            .init(read: 10022, write: 10023, count: 10021, value: 0, steps: 3), // tint
            .init(read: 10271, write: 10272, count: 10270, value: 4, steps: 9), // colour temperature
            .init(read: 10277, write: 10278, count: nil, value: 0, steps: 2), // ultrawide
            .init(read: 0x28A6, write: 0x28A7, count: nil, value: 0, steps: 2), // stabilizer
            .init(read: 10246, write: 10247, count: nil, value: 2, steps: 6), // switches itself off after
            .init(read: 10008, write: 10009, count: nil, value: 1, steps: 2), // sleeps when taken off
            .init(read: 10404, write: 10404 + 1, count: nil, value: 0, steps: 2), // anchor; its real write is not known and never sent
            .init(read: 10121, write: 0, count: nil, value: 57, steps: 1), // chip temperature
        ])
        let queue = DispatchQueue(label: "plug")
        glasses.onWrite = { type, value in
            print("setting \(type) = \(value)")
            guard type == 10278 else { return }
            queue.async {
                unplug()
                Thread.sleep(forTimeInterval: 2)
                try? plugIn(ultrawide: value == 1)
            }
        }
        try plugIn(ultrawide: false)
        print("READY \(display!.displayID)")
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { unplug(); exit(0) }
        term.resume()
        Thread {
            while let line = readLine() {
                let w = line.split(separator: " ").map(String.init), n = w.count > 1 ? Double(w[1]) ?? 0 : 0
                switch w.first {
                case "unplug": queue.async { unplug(); glasses.drop(); Thread.sleep(forTimeInterval: n); try? plugIn(ultrawide: false) }
                case "set": if w.count > 2, let id = Int(w[1]), let v = Int(w[2]) { glasses.set(id, to: v) }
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
