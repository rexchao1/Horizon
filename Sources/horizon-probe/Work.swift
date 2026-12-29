import Foundation
import HorizonCore
import HorizonRender
import HorizonSystem
import Metal
import QuartzCore
import simd

/// Where the GPU's work goes, offscreen, paced as in the glasses: 120 pictures a second under the recorded head, contents new 60 times a second or never.
///
///     horizon-probe work [--seconds N] [--full-only] [--recording FILE]
///
/// "all" is what the driver counts for this process, so it holds what is done for each captured picture too. The GPU slows down when it has little
/// to do, so times are only comparable at the same pace; watts are for the whole chip's GPU, less what it used just before.
enum Work {
    static func main() throws {
        let seconds = option("seconds").flatMap(Double.init) ?? 3, period = 1 / 120.0
        let file = option("recording") ?? NSHomeDirectory() + "/Library/Application Support/Horizon/recordings/worn-2026-12-28.f64"
        let samples = try Recording.read(URL(fileURLWithPath: file)), optics = Optics.xreal1S
        // What the app would know at each refresh: the head for the picture and the path after it.
        var tracker = HeadTracker(), predictor = HeadPredictor(), paths: [(head: simd_quatd, path: PicturePath)] = [], next = samples[0].time + 20
        for s in samples {
            tracker.add(s)
            predictor.add(tracker.orientation, tracker.rate, s.time)
            guard s.time >= next, paths.count < Int(seconds / period) else { continue }
            next += period
            let p = predictor, t = s.time + 0.029, base = p.predict(t) ?? tracker.orientation
            paths.append((base, PicturePath(drawnFor: base, optics: optics) { p.predict(t + $0 * period) ?? base }))
        }
        edges(samples, optics)
        let c = try Compositor(), m = PicturePath.margin
        let target = c.makeOffscreenTarget(optics: Optics(pixelsWide: optics.pixelsWide + 2 * m, pixelsHigh: optics.pixelsHigh + 2 * m, focal: optics.focal))!
        let dense = try (0..<4).map { try buffer(TextPage.make(light: $0 % 2 == 1, scale: 2)) }
        let pages = try (0..<4).map { try buffer(TextPage.make(light: $0 % 2 == 1, scale: 2), gaps: $0 % 2 == 1 ? TextPage.light.ground : TextPage.dark.ground) }
        let noise = try buffer(TextPage.make(light: false, scale: 2), noisy: true)
        let meter = EnergyMeter()
        // A layout and where the wearer looks.
        let views: [(String, MonitorLayout, Double, Double)] = [("one", .one, 0, 0), ("two of three", .three, 22, 0), ("four", .four, 0, 6)]
        if !flag("full-only") { print("At 120 a second\nmonitors        contents   draw ms  p95   all GPU ms a second   GPU W above idle") }
        for (name, layout, yaw, pitch) in views {
            let panels = SpatialScene(layout: layout, optics: optics).panels(at: 0).map { p in var p = p; p.glow = p.slot == 0 ? 1 : 0; return p }
            let turn = Angles.orientation(yawDegrees: yaw, pitchDegrees: pitch) * paths[0].head.inverse
            for changing in flag("full-only") ? [] : [false, true] {
                for p in panels { c.update(slot: p.slot, pixelBuffer: pages[p.slot]) }
                let rest = meter?.joules()["GPU Energy"]
                Thread.sleep(forTimeInterval: 1)
                let e0 = meter?.joules()["GPU Energy"], own = "\(getpid()) "
                func used() -> Double { GPUBooks.seconds().filter { $0.key.hasPrefix(own) }.values.reduce(0, +) }
                let u0 = used(), began = CACurrentMediaTime()
                var gpu = Timings(capacity: paths.count), going: [MTLCommandBuffer] = []
                for (i, p) in paths.enumerated() { autoreleasepool {
                    if changing, i % 2 == 0 { for p in panels { c.update(slot: p.slot, pixelBuffer: pages[p.slot]) } }
                    let b = c.queue.makeCommandBuffer()!
                    draw(c, target, b, panels, turn * p.head, p.path)
                    b.commit()
                    going.append(b)
                    let spare = began + Double(i + 1) * period - CACurrentMediaTime()
                    if spare > 0 { Thread.sleep(forTimeInterval: spare) }
                } }
                going.last?.waitUntilCompleted()
                let took = CACurrentMediaTime() - began, e1 = meter?.joules()["GPU Energy"], u1 = used()
                for b in going { gpu.add((b.gpuEndTime - b.gpuStartTime) * 1000) }
                let watts = rest.flatMap { r in e0.flatMap { a in e1.map { ($0 - a) / took - (a - r) } } }
                print("\(name.padding(toLength: 15, withPad: " ", startingAt: 0)) \(changing ? "changing" : "still   ")   \(f(gpu.percentile(0.5), 3))   \(f(gpu.percentile(0.95)))   \(f((u1 - u0) / took * 1000, 1))                 \(watts.map { f($0, 3) } ?? "–")")
            }
        }
        print("Memory \(f(ProcessLoad.residentMegabytes(), 0)) MB\n\nAt full speed, ms\nmonitors        contents   draw     each new captured picture")
        for (name, layout, yaw, pitch) in views {
            let panels = SpatialScene(layout: layout, optics: optics).panels(at: 0), turn = Angles.orientation(yawDegrees: yaw, pitchDegrees: pitch) * paths[0].head.inverse
            for (kind, own) in [("editor", pages), ("dense text", dense), ("noise", [noise, noise, noise, noise])] {
                for p in panels { c.update(slot: p.slot, pixelBuffer: own[p.slot]) }
                let r = full(c, target, panels, turn, paths, own[0])
                print("\(name.padding(toLength: 15, withPad: " ", startingAt: 0)) \(kind.padding(toLength: 10, withPad: " ", startingAt: 0)) \(f(r.draw, 3))    \(f(r.update, 3))")
            }
        }
    }

    /// Over the whole recording: how many pictures are drawn at all, how large, and whether an edge could ever show.
    private static func edges(_ samples: [IMUSample], _ optics: Optics) {
        var tracker = HeadTracker(), predictor = HeadPredictor(), next = samples[0].time + 1, last: simd_quatd?
        var steps: [Double] = [], area = 0.0, outside = 0
        let margin = Double(PicturePath.margin), view = Double(optics.pixelsWide * optics.pixelsHigh), w = Double(optics.pixelsWide), h = Double(optics.pixelsHigh)
        for s in samples {
            tracker.add(s)
            predictor.add(tracker.orientation, tracker.rate, s.time)
            guard s.time >= next else { continue }
            next += 1 / 120.0
            let t = s.time + 0.029, base = predictor.predict(t) ?? tracker.orientation
            let path = PicturePath(drawnFor: base, optics: optics) { [predictor] in predictor.predict(t + $0 / 120) ?? base }, seen = path.seen()
            if let last { steps.append(Angles.between(last, base)) }
            last = base
            area += Double(seen.width * seen.height) / view
            // Sixteen places along each side of the view, at every step.
            for there in path.heads { for i in 0...16 { for side in 0..<4 {
                let along = Double(i) / 8 - 1, p = side < 2 ? SIMD2(along, side == 0 ? 1.0 : -1) : SIMD2(side == 2 ? 1.0 : -1, along)
                let q = PicturePath.placement(from: there, to: path.head(late: 0), focal: optics.focal) * SIMD3(p.x * w / 2, p.y * h / 2, 1)
                let x = q.x / q.z + w / 2 + margin, y = h / 2 - q.y / q.z + margin
                // One pixel for macOS to read between two. The path itself ends at the margin.
                if x < min(Double(seen.x) + 1, margin) || y < min(Double(seen.y) + 1, margin) || x > Double(seen.x + seen.width) - 1 || y > Double(seen.y + seen.height) - 1,
                   abs(x - margin - w / 2) < w / 2 + margin - 2, abs(y - margin - h / 2) < h / 2 + margin - 2 { outside += 1 }
            } } }
        }
        let n = Double(steps.count)
        print("\(steps.count) refreshes of recorded motion. Drawn on average \(f(area / n * 100, 1))% of the view, with the whole margin \(f((w + 2 * margin) * (h + 2 * margin) / view * 100, 1))%; places where its edge would show: \(outside)")
        print("Refreshes with the head nearer to the one before than 0.004° (left out today): \(f(Double(steps.filter { $0 < 0.004 }.count) / n * 100, 1))%, 0.012° (half a pixel): \(f(Double(steps.filter { $0 < 0.012 }.count) / n * 100, 1))%\n")
    }

    /// Without pauses the GPU runs at full speed, so these compare the work itself.
    private static func full(_ c: Compositor, _ target: MTLTexture, _ panels: [PanelState], _ turn: simd_quatd, _ paths: [(head: simd_quatd, path: PicturePath)], _ page: CVPixelBuffer) -> (draw: Double, update: Double) {
        func once() -> Double {
            var t = Timings(capacity: 240)
            for i in 0..<240 { autoreleasepool {
                let b = c.queue.makeCommandBuffer()!, p = paths[i * paths.count / 240]
                draw(c, target, b, panels, turn * p.head, p.path)
                b.commit()
                b.waitUntilCompleted()
                t.add((b.gpuEndTime - b.gpuStartTime) * 1000)
            } }
            return t.mean
        }
        _ = once()
        let drawn = (0..<3).map { _ in once() }.min()!
        // Many at once, by the clock: the compositor sends them itself.
        func updates() -> Double {
            let began = CACurrentMediaTime()
            for _ in 0..<60 { autoreleasepool { c.update(slot: panels[0].slot, pixelBuffer: page) } }
            c.queue.makeCommandBuffer().map { $0.commit(); $0.waitUntilCompleted() }
            return (CACurrentMediaTime() - began) / 60 * 1000
        }
        return (drawn, (0..<3).map { _ in updates() }.min()!)
    }

    private static func draw(_ c: Compositor, _ target: MTLTexture, _ b: MTLCommandBuffer, _ panels: [PanelState], _ head: simd_quatd, _ path: PicturePath) {
        c.encode(into: target, buffer: b, panels: panels, head: head, optics: .xreal1S, enhance: 1, margin: PicturePath.margin, seen: path.seen())
    }

    /// `gaps`: lines end where they do in an editor, in this grey; about half the page is then empty.
    private static func buffer(_ image: CGImage, gaps: Double? = nil, noisy: Bool = false) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &made)
        guard let made else { throw CompositorError.unavailable("no picture") }
        CVPixelBufferLockBaseAddress(made, [])
        defer { CVPixelBufferUnlockBaseAddress(made, []) }
        let row = CVPixelBufferGetBytesPerRow(made), base = CVPixelBufferGetBaseAddress(made)!
        let g = CGContext(data: base, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: row,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        g.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        var luck: UInt64 = 0x9E37_79B9_7F4A_7C15
        func random() -> UInt64 { luck ^= luck << 13; luck ^= luck >> 7; luck ^= luck << 17; return luck }
        if let gaps {
            g.setFillColor(CGColor(srgbRed: gaps, green: gaps, blue: gaps, alpha: 1))
            for y in stride(from: 0, to: image.height, by: 42) {
                let from = 200 + Int(random() % 3000)
                g.fill(CGRect(x: from, y: y, width: image.width - from, height: 42))
            }
        }
        if noisy {
            let p = base.assumingMemoryBound(to: UInt32.self)
            for i in 0..<row / 4 * image.height { p[i] = UInt32(truncatingIfNeeded: random()) | 0xFF00_0000 }
        }
        return made
    }
}
