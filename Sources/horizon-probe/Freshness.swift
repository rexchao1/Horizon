import CoreVideo
import Foundation
import HorizonCore
import HorizonRender
import HorizonSystem
import QuartzCore
import simd

/// `horizon-probe freshness`: scripted head motions through the real tracker, scene and capture policy, with macOS's
/// delay in raising a stream modelled. Deterministic; touches no display.
enum Freshness {
    struct Motion {
        var name: String
        var layout = MonitorLayout.presets[1]
        var seconds: Double
        /// Yaw and pitch in degrees.
        var look: (Double) -> (Double, Double)
    }

    struct Step { var at, yaw, pitch, takes: Double; var overshoot = 0.0 }

    /// Minimum-jerk turns, how heads move. An overshoot is corrected in the following 200 ms.
    static func path(from: (Double, Double) = (0, 0), _ steps: [Step]) -> (Double) -> (Double, Double) {
        func ease(_ x: Double) -> Double { let t = min(max(x, 0), 1); return t * t * t * (10 - 15 * t + 6 * t * t) }
        return { t in
            var p = from
            for s in steps where t > s.at {
                let k = ease((t - s.at) / s.takes) * (1 + s.overshoot) - ease((t - s.at - s.takes) / 0.2) * s.overshoot
                p = (p.0 + (s.yaw - p.0) * k, p.1 + (s.pitch - p.1) * k)
            }
            return p
        }
    }

    static let motions: [Motion] = [
        // Peaks: 47° in 0.3 s is 294°/s, in 0.45 s 196°/s, in 0.8 s 110°/s.
        Motion(name: "fast glance, from rest", seconds: 8, look: path([Step(at: 5, yaw: 47, pitch: 0, takes: 0.3, overshoot: 0.1)])),
        Motion(name: "medium glance, from rest", seconds: 8, look: path([Step(at: 5, yaw: -47, pitch: 0, takes: 0.45, overshoot: 0.06)])),
        Motion(name: "calm glance, from rest", seconds: 8, look: path([Step(at: 5, yaw: 0, pitch: 31, takes: 0.8)])),
        Motion(name: "glance, back after 2 s", seconds: 12, look: path([Step(at: 5, yaw: 47, pitch: 0, takes: 0.35, overshoot: 0.08), Step(at: 7.5, yaw: 0, pitch: 0, takes: 0.35, overshoot: 0.08)])),
        Motion(name: "sweep across all, 94°", seconds: 8, look: path(from: (-47, 0), [Step(at: 5, yaw: 47, pitch: 0, takes: 0.6, overshoot: 0.05)])),
        Motion(name: "Arc: far monitor, 94°", layout: MonitorLayout.presets[3], seconds: 8, look: path(from: (23.5, 0), [Step(at: 5, yaw: -70.5, pitch: 0, takes: 0.6, overshoot: 0.05)])),
        Motion(name: "Quad: diagonal", layout: MonitorLayout.presets[2], seconds: 8, look: path(from: (-23.5, 0), [Step(at: 5, yaw: 23.5, pitch: 31, takes: 0.4, overshoot: 0.08)])),
        Motion(name: "slow pan, 10°/s", seconds: 16, look: { t in (min(max(t - 3, 0) * 10, 94) - 47, 0) }),
        Motion(name: "reversals", seconds: 9, look: path([Step(at: 5, yaw: 30, pitch: 0, takes: 0.3), Step(at: 5.2, yaw: -40, pitch: 0, takes: 0.35), Step(at: 5.5, yaw: 47, pitch: 5, takes: 0.4)])),
        Motion(name: "looking around, 20 s", seconds: 25, look: path((0..<11).map { i in
            let targets = [(47.0, 0.0), (0, 0), (0, 31), (-47, 0), (47, 0), (0, 31), (47, 0), (0, 0), (-47, 0), (0, 31), (0, 0)]
            return Step(at: 4 + Double(i) * 1.9, yaw: targets[i].0, pitch: targets[i].1, takes: 0.32 + 0.05 * Double(i % 4), overshoot: 0.07)
        })),
        Motion(name: "still", seconds: 20, look: { t in (0.15 * sin(1.7 * t), 0.2 * sin(1.3 * t)) }),
        // 0.4° at 2 Hz: up to 5°/s. The second sits right where a neighbour enters the view.
        Motion(name: "jitter, centred", seconds: 20, look: { t in (0.4 * sin(12.6 * t), 0.3 * sin(9.1 * t)) }),
        Motion(name: "jitter, at an edge", seconds: 20, look: { t in (2.4 + 0.4 * sin(12.6 * t) + 0.5 * sin(0.9 * t), 0.3 * sin(9.1 * t)) }),
    ]

    /// One stream as macOS runs it: `MonitorCapture` sends one change at a time, each takes `delay` to show,
    /// and until then frames come at the old rate. That the delay is the same for every change is an assumption.
    struct Stream {
        var rate = 0, wanted = 0, running: (rate: Int, done: Double)?
        var lastFrame = -1.0

        mutating func advance(to t: Double, delay: Double) {
            if let r = running, t >= r.done { rate = r.rate; running = nil }
            if running == nil, wanted != rate { running = (wanted, t + delay) }
        }
    }

    struct Result {
        var entries = 0, stale: [Double] = [], age: [Double] = [], changes = 0
        /// Streams out of view running at full rate, averaged over the run.
        var extra = 0.0, runs = 0
    }

    /// Decides rates. `reset` once per run, then called on its timer.
    struct Setup {
        var name: String
        var every: Double
        var make: () -> (HeadTracker, SpatialScene, Double) -> [Int: Int]
    }

    static func run(_ m: Motion, _ setup: Setup, delay: Double, phase: Int) -> Result {
        var r = Result(runs: 1), tracker = HeadTracker()
        let scene = SpatialScene(layout: m.layout, optics: .xreal1S)
        let decide = setup.make(), panels = scene.panels(at: 0)
        var streams: [Int: Stream] = [:], seen: [Int: Bool] = [:], open: [Int: Double] = [:]
        for p in panels { streams[p.slot] = Stream() }
        var seed = UInt64(phase + 1)
        func noise() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 33) / Double(1 << 31) * 2 - 1
        }
        let mount = SensorMount().toHead.inverse
        func pose(_ t: Double) -> simd_quatd { let a = m.look(t); return Angles.orientation(yawDegrees: a.0, pitchDegrees: a.1) }
        let warm = 2.0, start = pose(0), yaw = m.look(0).0
        var nextTick = setup.every * Double(phase) / 10, frame = 0
        let framePhase = Double((phase * 7) % 10) / 600
        var before = start
        for i in 1...Int(m.seconds * 1000) {
            let t = Double(i) / 1000, now = pose(t)
            let d = before.inverse * now, size = simd_length(d.imag)
            before = now
            // The recorded stream shows about 0.01 rad/s of noise when held still.
            let gyro = (size > 1e-12 ? d.imag / size * 2 * asin(min(1, size)) * 1000 : .zero) + SIMD3(noise(), noise(), noise()) * 0.017
            tracker.add(IMUSample(time: t, gyro: mount.act(gyro), accel: mount.act(now.inverse.act(SIMD3(0, 9.81, 0)))))
            if i == 1 { tracker.recenter() }
            if t >= nextTick {
                nextTick += setup.every
                // The tracker calls its first direction zero; the layout does not.
                var turned = scene
                for k in turned.layout.placements.indices { turned.layout.placements[k].yaw -= yaw }
                for (slot, rate) in decide(tracker, turned, t) { streams[slot]!.wanted = rate; if t > warm { r.changes += 1 } }
            }
            for p in panels {
                let visible = SpatialScene.visibility(of: p, head: now, optics: .xreal1S) == .visible
                streams[p.slot]!.advance(to: t, delay: delay)
                let s = streams[p.slot]!, full = s.rate == 60
                if t > warm {
                    if visible, seen[p.slot] == false { r.entries += 1; open[p.slot] = 0; r.age.append((t - s.lastFrame) * 1000) }
                    if !visible, full || s.running?.rate == 60 { r.extra += 0.001 / (m.seconds - warm) }
                    if let o = open[p.slot] {
                        if full || !visible { r.stale.append(o); open[p.slot] = nil } else { open[p.slot] = o + 1 }
                    }
                }
                seen[p.slot] = visible
            }
            // Everything changes all the time: the worst case.
            if t >= Double(frame) / 60 + framePhase {
                frame += 1
                for slot in streams.keys where streams[slot]!.rate > 0 && t - streams[slot]!.lastFrame > 1 / Double(streams[slot]!.rate) - 0.004 { streams[slot]!.lastFrame = t }
            }
        }
        for o in open.values { r.stale.append(o) }
        return r
    }

    static func report(_ setup: Setup) {
        print("\n\(setup.name)")
        print("                            entries/run   stale at entry, ms: raise 59 (mean/worst)  raise 109 (mean/worst)  oldest picture, ms  changes/run  spare full streams")
        // Side by side, but leaving most of the Mac to its user.
        let lock = NSLock(), next = OperationQueue()
        next.maxConcurrentOperationCount = 4
        var lines = [Int: String]()
        for (i, m) in motions.enumerated() { next.addOperation { let l = row(m, setup); lock.withLock { lines[i] = l } } }
        next.waitUntilAllOperationsAreFinished()
        for i in motions.indices { print(lines[i]!) }
    }

    static func row(_ m: Motion, _ setup: Setup) -> String {
            var by: [Result] = []
            for delay in [0.059, 0.109] {
                var sum = Result()
                for phase in 0..<10 {
                    let r = run(m, setup, delay: delay, phase: phase)
                    sum.entries += r.entries; sum.stale += r.stale; sum.age += r.age; sum.changes += r.changes; sum.extra += r.extra; sum.runs += 1
                }
                by.append(sum)
            }
            func cell(_ s: String, _ w: Int) -> String { String(repeating: " ", count: max(0, w - s.count)) + s }
            func stale(_ r: Result) -> String { r.stale.isEmpty ? "-" : "\(f(r.stale.reduce(0, +) / Double(r.stale.count), 0)) / \(f(r.stale.max()!, 0))" }
            let b = by[1], n = Double(b.runs)
            return "  " + m.name.padding(toLength: 26, withPad: " ", startingAt: 0) + cell(f(Double(b.entries) / n, 1), 11) + cell(stale(by[0]), 33) + cell(stale(b), 24)
                + cell(b.age.isEmpty ? "-" : f(b.age.max()!, 0), 20) + cell(f(Double(b.changes) / n, 1), 13) + cell(f(b.extra / n), 20)
    }

    // MARK: Pictures a second

    /// SIMULATED, and the rule itself is a guess: if macOS drops a frame that comes less than the minimum interval after
    /// the last one it passed on, this is what is left of 60 a second when frames are a little unpunctual.
    static func cadence() {
        print("\nIf frames closer together than the minimum interval are dropped (simulated; macOS's real rule is unknown):")
        for jitter in [0.0, 0.05, 0.5, 2] {
            var seed: UInt64 = 1
            func kept(_ least: Double) -> Double {
                var last = -1.0, n = 0
                for i in 0..<6000 {
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    let t = Double(i) / 60 + (Double(seed >> 33) / Double(1 << 31) * 2 - 1) * jitter / 1000
                    if t - last >= least - 1e-9 { last = t; n += 1 }
                }
                return Double(n) / 100
            }
            print("  frames up to \(f(jitter)) ms off: \(f(kept(1.0 / 60), 1)) a second at 1/60, \(f(kept(0), 1)) at zero")
        }
    }

    /// MEASURED: four 3840 × 2400 pictures 60 times a second through the real compositor, from four queues as capture
    /// does, while it draws at 120 Hz. And how regularly the timers behind `displays`' test pattern fire meanwhile.
    static func feed() throws {
        let compositor = try Compositor(), seconds = 5.0
        final class Shared: @unchecked Sendable { let lock = NSLock(); var call = Timings(capacity: 5000), held = Timings(capacity: 5000), fires = [Int](repeating: 0, count: 4) }
        let shared = Shared()
        var sources: [DispatchSourceTimer] = []
        for slot in 0..<4 {
            let made = (0..<4).compactMap { _ -> CVPixelBuffer? in
                var b: CVPixelBuffer?
                CVPixelBufferCreate(nil, 3840, 2400, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &b)
                return b
            }
            guard made.count == 4 else { throw SystemError("No picture buffers.") }
            let s = DispatchSource.makeTimerSource(flags: .strict, queue: DispatchQueue(label: "feed \(slot)", qos: .userInteractive))
            s.schedule(deadline: .now() + 0.1, repeating: 1.0 / 60, leeway: .nanoseconds(0))
            var n = 0
            s.setEventHandler {
                let began = CACurrentMediaTime()
                compositor.update(slot: slot, pixelBuffer: made[n % 4])
                n += 1
                let called = CACurrentMediaTime()
                shared.lock.withLock { shared.call.add((called - began) * 1000) }
                // Same queue, so it completes after the copy: that is when macOS gets the buffer back.
                guard let mark = compositor.queue.makeCommandBuffer() else { return }
                mark.addCompletedHandler { _ in let t = CACurrentMediaTime(); shared.lock.withLock { shared.held.add((t - began) * 1000) } }
                mark.commit()
            }
            sources.append(s)
        }
        let timers = (0..<4).map { slot in Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { _ in shared.fires[slot] += 1 } }
        let scene = SpatialScene(layout: MonitorLayout.presets[1], optics: .xreal1S)
        guard let target = compositor.makeOffscreenTarget(optics: .xreal1S) else { throw SystemError("No target.") }
        let drawing = Task { @MainActor in
            while !Task.isCancelled {
                let t = CACurrentMediaTime()
                guard let b = compositor.queue.makeCommandBuffer() else { return }
                compositor.encode(into: target, buffer: b, panels: scene.panels(at: t), head: glance(t), optics: .xreal1S)
                b.commit()
                await b.completed()
                let left = 1.0 / 120 - (CACurrentMediaTime() - t)
                if left > 0 { try? await Task.sleep(for: .seconds(left)) }
            }
        }
        sources.forEach { $0.resume() }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
        sources.forEach { $0.cancel() }
        timers.forEach { $0.invalidate() }
        drawing.cancel()
        print("\nFour 3840 × 2400 pictures at 60 a second through the compositor, measured on this Mac's GPU:")
        shared.lock.withLock {
            line("callback", shared.call)
            line("buffer held", shared.held)
            print("  \(f(Double(compositor.uploadCount) / seconds / 4, 1)) pictures/s per monitor; test-pattern timers fired \(shared.fires.map { f(Double($0) / seconds, 1) }.joined(separator: ", ")) times a second")
        }
        var forecast = HeadForecast(), policy = CapturePolicy()
        let began = CACurrentMediaTime()
        for i in 0..<20_000 {
            let t = Double(i) / 120, h = glance(t)
            _ = policy.update(scene.visibility(head: h, forecast: forecast.poses(head: h, velocity: SIMD3(0, 1, 0), at: t), at: t), at: t)
        }
        print("  Deciding the rates: \(f((CACurrentMediaTime() - began) / 20_000 * 1e6, 1)) µs each, 120 times a second")
    }

    static let before = Setup(name: "BEFORE: position only, every 50 ms, lowered after 1 s", every: 0.05, make: {
        var policy = CapturePolicy()
        policy.lowerAfter = 1
        return { tracker, scene, t in
            let head = tracker.orientation()
            return policy.update(Dictionary(uniqueKeysWithValues: scene.panels(at: t).map { ($0.slot, SpatialScene.visibility(of: $0, head: head, optics: scene.optics)) }), at: t)
        }
    })

    static func ahead(_ name: String, standby: Double = 0) -> Setup {
        Setup(name: name, every: 1.0 / 120, make: {
            var policy = CapturePolicy(), forecast = HeadForecast()
            return { tracker, scene, t in
                let head = tracker.orientation()
                let poses = forecast.poses(head: head, velocity: tracker.angularVelocity, at: t)
                return policy.update(scene.visibility(head: head, forecast: poses, at: t, standby: standby), at: t)
            }
        })
    }

    static func main() throws {
        report(before)
        report(ahead("AFTER, as the app does it: forecast from the gyroscope, every 8 ms, lowered after 3 s"))
        report(ahead("OPTION, not used: also keep direct neighbours at full rate while still (standby 0.06)", standby: 0.06))
        cadence()
        if flag("feed") { try feed() }
    }
}
