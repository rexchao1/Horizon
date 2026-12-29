import AppKit
import CVirtualDisplay
import Foundation
import HorizonCore
import HorizonGlasses
import HorizonGuard
import HorizonRender
import HorizonSystem
import simd

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = Array(CommandLine.arguments.dropFirst())
func flag(_ name: String) -> Bool { arguments.contains("--\(name)") }
func option(_ name: String) -> String? {
    guard let i = arguments.firstIndex(of: "--\(name)"), i + 1 < arguments.count else { return nil }
    return arguments[i + 1]
}
func f(_ v: Double, _ digits: Int = 2) -> String { String(format: "%.\(digits)f", v) }
func line(_ name: String, _ t: Timings, _ unit: String = "ms") {
    print("  \(name.padding(toLength: 22, withPad: " ", startingAt: 0)) mean \(f(t.mean))  p50 \(f(t.percentile(0.5)))  p95 \(f(t.percentile(0.95)))  p99 \(f(t.percentile(0.99))) \(unit)  (n \(t.count))")
}

switch arguments.first {
case "inspect": inspect()
case "bench": try bench()
case "render": try renderStills()
case "replay": try replay()
case "text": try textQuality()
case "imu": imu()
case "control": control()
case "calibration": calibration()
case "freshness": try Freshness.main()
case "work": try Work.main()
case "load": Load.main()
case "events": events()
case "steadiness": try Steadiness.main(arguments.count > 1 ? arguments[1] : "")
case "slices": try Slices.main(arguments.count > 1 ? arguments[1] : "")
case "hand-over": try MainActor.assumeIsolated { try HandOver.main() }
case "settings": try glassesSettings()
case "sound": sound()
case "simulate-glasses": try SimulatedGlasses.main()
case "displays":
    guard flag("changes-my-displays") else {
        print("This adds real monitors to this Mac for a few seconds. Add --changes-my-displays to confirm.")
        exit(2)
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        do { try await DisplaySpike().run() } catch {
            print("FAILED: \(error.localizedDescription)")
            exit(1)
        }
        exit(0)
    }
    app.run()
default:
    print("""
    horizon-probe inspect                      What this Mac sees. Reads only.
    horizon-probe bench                        Offscreen GPU cost of four monitors. Changes nothing.
    horizon-probe work [--full-only]           Where the GPU's work goes, for one to four monitors under recorded motion. Offscreen, half a minute.
    horizon-probe load [--seconds N]           GPU time, processor and energy by process, right now. No password; reads only.
    horizon-probe events [marks | all] [--json] [--dir DIR]
                                               Horizon's own log: the last session, or two minutes before each "went wrong" and ⌃⌥Escape, or everything. Reads only.
    horizon-probe render --out DIR             Stills of what the glasses would show. Changes nothing.
    horizon-probe text --out DIR               How sharp text is on a turned monitor. Changes nothing.
    horizon-probe replay --file STREAM         Runs a recorded motion stream through the tracker.
    horizon-probe freshness [--feed]           How old a monitor's picture is when it enters the view, simulated. With --feed also
                                               times the picture path on this Mac's GPU. Changes nothing.
    horizon-probe slices RECORDING             Replays head motion for several ways of handing pictures over, row by row. Simulated.
    horizon-probe hand-over                    When macOS takes pictures for the glasses. Covers their display for up to a minute.
    horizon-probe imu --seconds N              Reads live motion from connected glasses. Sends nothing.
    horizon-probe control --seconds N [--take-buttons]
                                               Reads the glasses' settings and button presses. Only with
                                               --take-buttons does it change anything: Horizon gets the buttons, then gives them back.
    horizon-probe settings [--set NAME=VALUE,...] [--save FILE] [--restore FILE]
                                               The glasses' own settings. Reads only, unless told otherwise.
    horizon-probe sound [--seconds N] [--try]  The Mac's sound outputs. --try changes volume and output for under a second.
    horizon-probe simulate-glasses [--link-only]
                                           Stands in for the glasses; run the others with HORIZON_GLASSES=simulated.
                                           Adds a display unless --link-only.
    horizon-probe calibration                  What the factory measured on these glasses. Reads only; leaves out the serial number.
    horizon-probe displays --count N [--hidpi] [--cycles N] [--seconds N] [--hang] --changes-my-displays
                                               Creates real virtual monitors, measures them, removes them.
    """)
}

func inspect() {
    print("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
    print("Virtual display classes: \(VirtualMonitors.isSupported ? "present" : "MISSING")")
    print("Screen recording allowed for this process: \(ScreenRecording.isAllowed)")
    print("Glasses network interface (169.254.2.x): \(GlassesLink.interface() ?? "none")")
    print("Displays:")
    print(Displays.snapshot())
    for d in Displays.facts() {
        print("  \(d.id) \"\(d.name)\" vendor \(String(d.vendor, radix: 16)) model \(String(CGDisplayModelNumber(d.id), radix: 16)) \(d.pixelsWide)x\(d.pixelsHigh) @\(f(d.refreshRate, 0))\(d.isBuiltIn ? " built-in" : "")\(d.isHorizon ? " Horizon" : "")")
        if !d.isBuiltIn { print("    modes: \(Displays.modes(of: d.id).joined(separator: ", "))") }
    }
    if let g = GlassesMatcher.find(in: Displays.facts()) {
        print("Glasses: \(g.name), signal \(GlassesMatcher.signal(of: g))")
    } else { print("Glasses: not connected") }
}

/// Head motion like glancing between monitors: 40° swings with a little pitch.
func glance(_ t: Double) -> simd_quatd {
    Angles.orientation(yawDegrees: 40 * sin(t * 1.7), pitchDegrees: 12 + 14 * sin(t * 0.9))
}

func bench() throws {
    let frames = Int(option("frames") ?? "1200")!
    let compositor = try Compositor()
    print("GPU \(compositor.device.name), \(Optics.xreal1S.pixelsWide)x\(Optics.xreal1S.pixelsHigh) target, \(frames) frames each, offscreen")
    for scale in [1, 2] {
        compositor.removeAllPictures()
        for slot in 0..<4 { autoreleasepool { compositor.update(slot: slot, image: RehearsalPicture.make(slot: slot, scale: scale)) } }
        let target = compositor.makeOffscreenTarget(optics: .xreal1S)!
        for preset in [MonitorLayout.presets[1], MonitorLayout.presets[2]] {
            var cpu = Timings(capacity: frames), gpu = Timings(capacity: frames)
            var drawn = 0, load = ProcessLoad()
            let scene = SpatialScene(layout: preset, optics: .xreal1S)
            for i in 0..<frames { autoreleasepool {
                let t = Double(i) / 120, began = CACurrentMediaTime()
                let buffer = compositor.queue.makeCommandBuffer()!
                drawn += compositor.encode(into: target, buffer: buffer, panels: scene.panels(at: t), head: glance(t), optics: .xreal1S, highlighted: 0)
                buffer.commit()
                cpu.add((CACurrentMediaTime() - began) * 1000)
                buffer.waitUntilCompleted()
                gpu.add((buffer.gpuEndTime - buffer.gpuStartTime) * 1000)
            } }
            print("\(preset.name), sources at \(scale)x, \(f(Double(drawn) / Double(frames), 1)) monitors drawn per frame, CPU \(f(load.percentSinceLast(), 0))% unpaced, \(f(ProcessLoad.residentMegabytes(), 0)) MB")
            line("CPU encode", cpu)
            line("GPU", gpu)
        }
    }
}

func save(_ image: CGImage, _ url: URL) throws {
    guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw SystemError("No PNG.") }
    try data.write(to: url)
}

func renderStills() throws {
    let out = URL(fileURLWithPath: option("out") ?? ".", isDirectory: true)
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    let compositor = try Compositor()
    let scale = flag("hidpi") ? 2 : 1
    for slot in 0..<4 { compositor.update(slot: slot, image: RehearsalPicture.make(slot: slot, scale: scale)) }
    var scene = SpatialScene(layout: MonitorLayout.presets[1], optics: .xreal1S)
    func still(_ name: String, _ yaw: Double, _ pitch: Double, at t: Double = 0) throws {
        let head = Angles.orientation(yawDegrees: yaw, pitchDegrees: pitch)
        let target = compositor.makeOffscreenTarget(optics: .xreal1S)!
        let b = compositor.queue.makeCommandBuffer()!
        compositor.encode(into: target, buffer: b, panels: scene.panels(at: t), head: head, optics: .xreal1S, highlighted: scene.gazedSlot(head: head, at: t))
        b.commit()
        b.waitUntilCompleted()
        try save(Compositor.image(from: target)!, out.appendingPathComponent("\(name).png"))
    }
    try still("ahead", 0, 0)
    try still("between", 23.5, 3)
    try still("up", 6, 17)
    scene.setFocus(2, head: Angles.orientation(yawDegrees: 5, pitchDegrees: -4), at: 0)
    try still("focus", 5, -4, at: 1)
    // The same places flat, half and fully bent.
    for slot in 0..<3 { compositor.update(slot: slot, image: TextPage.make(light: slot == 1, scale: 2)) }
    compositor.update(slot: 3, image: TextPage.make(light: false, scale: 2, points: (3840, 1200)))
    var wide = Placement(slot: 3, yaw: 0, pitch: 0, shape: .ultrawide)
    wide.resolution = .standard
    for curve in [0, 0.5, 1] {
        for (name, layout, looks) in [("three", MonitorLayout.three, [("ahead", 0.0, 0.0), ("between", 22, 0)]), ("four", .four, [("between", 0, 6)]),
                                      ("ultrawide", MonitorLayout(name: "", placements: [wide]), [("ahead", 0, 0), ("edge", 30, 0)])] {
            for slot in 0..<4 where name == "four" { compositor.update(slot: slot, image: TextPage.make(light: slot % 3 == 1, scale: 2)) }
            scene = SpatialScene(layout: layout.bent(curve).hung(), optics: .xreal1S)
            for (place, yaw, pitch) in looks { try still("curve-\(Int(curve * 100))-\(name)-\(place)", yaw, pitch) }
            if name == "four" { compositor.update(slot: 3, image: TextPage.make(light: false, scale: 2, points: (3840, 1200))) }
        }
    }
    // The same places with their tops tipped towards and away from the wearer.
    for slot in 0..<4 { compositor.update(slot: slot, image: TextPage.make(light: slot == 1, scale: 2)) }
    var one = MonitorLayout.three.leaning(0)
    one.placements[2].lean = 20
    for (name, layout, looks) in [("one-back", MonitorLayout.one.leaning(20), [("ahead", 0.0, 0.0)]), ("one-forward", MonitorLayout.one.leaning(-20), [("ahead", 0, 0)]),
                                  ("one-back-bent", MonitorLayout.one.leaning(20).bent(1), [("ahead", 0, 0)]), ("beside-plain", one, [("between", 22, 0)]),
                                  ("top-forward", MonitorLayout.oneAbove.leaning(-10), [("between", 0, 14)])] {
        scene = SpatialScene(layout: layout.hung(), optics: .xreal1S)
        for (place, yaw, pitch) in looks { try still("lean-\(name)-\(place)", yaw, pitch) }
    }
    print("Wrote stills to \(out.path)")
}

func replay() throws {
    guard let file = option("file") else { throw SystemError("Say which file: --file PATH") }
    var parser = IMUStreamParser(), tracker = HeadTracker()
    var still = 0, tilt = Timings(capacity: 100_000)
    let samples = parser.append(try Data(contentsOf: URL(fileURLWithPath: file)))
    let began = CACurrentMediaTime()
    for (i, s) in samples.enumerated() {
        tracker.add(s)
        if tracker.isStill { still += 1 }
        let up = tracker.orientation.act(tracker.mount.toHead.act(simd_normalize(s.accel)))
        tilt.add(acos(min(1, up.y)) * 180 / .pi)
        if i % 2000 == 0 {
            let r = Angles.yawPitch(of: tracker.orientation)
            print("  t \(f(s.time - samples[0].time, 1)) s  yaw \(f(r.yaw, 1))  pitch \(f(r.pitch, 1))  bias \(tracker.bias.x.formatted()) \(tracker.bias.y.formatted()) \(tracker.bias.z.formatted())")
        }
    }
    print("\(parser.counters)")
    print("Tracker \(f((CACurrentMediaTime() - began) / Double(samples.count) * 1e6)) µs per sample; still \(f(Double(still) / Double(samples.count) * 100, 0))% of the time")
    line("up vs accelerometer", tilt, "degrees")
}

func imu() {
    guard GlassesLink.interface() != nil else {
        print("No glasses network link. Plug the glasses in; on the One series, Ethernet must be on in their menu.")
        exit(1)
    }
    let store = PoseStore(), link = GlassesLink(store: store)
    link.start()
    let seconds = Int(option("seconds") ?? "10")!
    print("Hold still for two seconds, then turn RIGHT (yaw must rise), then look UP (pitch must rise).")
    for i in 0..<(seconds * 4) {
        Thread.sleep(forTimeInterval: 0.25)
        if i == 8 { store.recenter() }
        let r = Angles.yawPitch(of: store.orientation(at: CACurrentMediaTime()))
        print("  \(link.status)  yaw \(f(r.yaw, 1))  pitch \(f(r.pitch, 1))  \(f(store.speed, 1))°/s  age \(f(store.age * 1000, 1)) ms  samples \(link.statistics.imu)")
    }
    link.stop()
}

func calibration() {
    let glasses = GlassesControl()
    glasses.start()
    let end = Date(timeIntervalSinceNow: 12)
    while Date() < end, glasses.state.calibration == nil { Thread.sleep(forTimeInterval: 0.1) }
    let state = glasses.state
    glasses.stop()
    guard let c = state.calibration else {
        print("No usable calibration. Link \(state.link), firmware \(state.firmware ?? "no answer").")
        exit(1)
    }
    func say(_ v: SIMD3<Double>, _ digits: Int = 4) -> String { "\(f(v.x, digits)) \(f(v.y, digits)) \(f(v.z, digits))" }
    for (name, e) in [("left", c.left), ("right", c.right)] {
        let q = e.sensorFromPicture, turn = q.axis * q.angle * 180 / .pi
        print("\(name): focal \(f(e.focal.x, 1)) \(f(e.focal.y, 1))  centre \(f(e.centre.x, 1)) \(f(e.centre.y, 1))  turned against the sensor \(q.angle == 0 ? "0" : say(turn, 2))°")
    }
    let half = SIMD2(Double(c.pixels.x), Double(c.pixels.y)) / 2 / c.focal
    print("picture \(c.pixels.x) x \(c.pixels.y)  view \(f(2 * atan(half.x) * 180 / .pi)) x \(f(2 * atan(half.y) * 180 / .pi))°, diagonal \(f(2 * atan(simd_length(half)) * 180 / .pi))°")
    print("gyro bias \(say(c.gyroBias, 5)) rad/s, by temperature: " + c.gyroBiasByTemperature.map { "\(f($0.temperature, 0))°C \(say($0.bias, 5))" }.joined(separator: ", "))
    print("gyro matrix \([c.gyroMatrix.transpose.columns.0, c.gyroMatrix.transpose.columns.1, c.gyroMatrix.transpose.columns.2].map { say($0) }.joined(separator: " | "))")
    print("accelerometer bias \(say(c.accelBias))")
}

/// Never prints the factory calibration: it holds the serial number.
func control() {
    let glasses = GlassesControl(onState: { s in
        func say(_ b: Bool?) -> String { b.map { $0 ? "yes" : "no" } ?? "no answer" }
        print("  link \(s.link)  firmware \(s.firmware ?? "no answer")  3D \(say(s.is3D))  ultrawide \(say(s.isUltrawide))  anchor \(say(s.anchorOn))  follow \(say(s.follow))  buttons \(s.buttons)\(s.buttonsProblem.map { "  PROBLEM \($0)" } ?? "")")
    }, onButton: { print("  PRESS \($0.button) \($0.kind)") })
    // Each message once, without the request id in front of an answer.
    nonisolated(unsafe) var seen: [UInt16: ArraySlice<UInt8>] = [:]
    glasses.trace = { type, body in
        // The calibration begins with the serial number.
        guard type != 10000, type != 0x271F else { return }
        let isKey = type == 0x272E, content = body.dropFirst(isKey ? 0 : 4)
        guard isKey || seen[type] != content else { return }
        seen[type] = content
        print("  heard \(type): \(content.prefix(40).map { String(format: "%02x", $0) }.joined(separator: " "))\(content.count > 40 ? " … \(content.count) bytes" : "")")
    }
    glasses.start()
    if flag("take-buttons") {
        print("Taking the buttons. Press each one: nothing on the glasses should change. They go back at the end.")
        glasses.takeOverButtons()
    } else { print("Reading only. Press each button: the glasses should react as usual.") }
    let end = Date(timeIntervalSinceNow: Double(option("seconds") ?? "20")!)
    while Date() < end { Thread.sleep(forTimeInterval: 0.1) }
    glasses.stop()
    print("Done. The buttons should change brightness again; check one.")
}
