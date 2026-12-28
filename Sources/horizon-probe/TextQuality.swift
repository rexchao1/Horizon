import AppKit
import HorizonCore
import HorizonRender
import HorizonSystem
import Metal
import simd

/// How well text survives being drawn on a turned monitor, with and without text enhancement. Offscreen only.
/// Detail: brightness steps between neighbouring pixels, against the same text drawn pixel for pixel. Shimmer: how much of
/// the picture changes when the head moves by a tenth of a pixel, relative to its detail.
func textQuality() throws {
    let out = URL(fileURLWithPath: option("out") ?? ".", isDirectory: true)
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    let c = try Compositor(), optics = Optics.xreal1S, target = c.makeOffscreenTarget(optics: optics)!
    let box = MTLRegionMake2D(560, 440, 800, 400)
    func luma(_ panels: [PanelState], _ head: simd_quatd, _ enhance: Double) -> ([Float], Double) {
        let b = c.queue.makeCommandBuffer()!
        c.encode(into: target, buffer: b, panels: panels, head: head, optics: optics, enhance: enhance)
        b.commit()
        b.waitUntilCompleted()
        var raw = [UInt8](repeating: 0, count: box.size.width * box.size.height * 4)
        target.getBytes(&raw, bytesPerRow: box.size.width * 4, from: box, mipmapLevel: 0)
        return (stride(from: 1, to: raw.count, by: 4).map { Float(raw[$0]) }, (b.gpuEndTime - b.gpuStartTime) * 1000)
    }
    func detail(_ p: [Float]) -> Float {
        var sum: Float = 0
        let w = box.size.width
        for y in 0..<(box.size.height - 1) { for x in 0..<(w - 1) { 
            let i = y * w + x
            let across: Float = abs(p[i + 1] - p[i]), down: Float = abs(p[i + w] - p[i])
            sum += across + down
        } }
        return sum / Float(p.count)
    }
    // The text sits left of centre on the picture, so the head turns towards it.
    let rolls: [Double] = [0, 0.5, -1.5, 4]
    let looks: [(yaw: Double, pitch: Double, roll: Double)] = (0..<16).map { i in
        let n = Double(i)
        return (-9 + 0.0137 * n, -1 + 0.0091 * n, rolls[i % 4])
    }
    func pose(_ l: (yaw: Double, pitch: Double, roll: Double), _ nudge: Double = 0) -> simd_quatd {
        Angles.orientation(yawDegrees: l.yaw + nudge, pitchDegrees: l.pitch) * simd_quatd(angle: l.roll * .pi / 180, axis: SIMD3(0, 0, 1))
    }
    for scale in [1, 2] {
        c.update(slot: 0, image: RehearsalPicture.make(slot: 0, scale: scale))
        let scene = SpatialScene(layout: MonitorLayout.presets[0], optics: optics)
        // Pixel for pixel, shifted by whole pixels to show the same text.
        var exact = scene.steadyPanel(0)[0]
        exact.distance = 1
        let ideal = detail(luma([exact], simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), 0).0)
        print("Source at \(scale)x")
        for e in [0, 0.01, 0.5, 1, 1.5, 2] {
            var d: Float = 0, shimmer: Float = 0, gpu = Timings()
            for l in looks {
                let (a, t) = luma(scene.panels(at: 0), pose(l), e), (b, _) = luma(scene.panels(at: 0), pose(l, 0.1 * optics.horizontalFOVDegrees / Double(optics.pixelsWide)), e)
                gpu.add(t)
                d += detail(a)
                var change: Float = 0
                for i in a.indices { change += abs(a[i] - b[i]) }
                shimmer += change / Float(a.count)
            }
            let share = Double(d) / 16 / Double(ideal) * 100, sh = Double(shimmer / d) * 100
            print("  enhance \(f(e, 2))  detail \(f(share, 0))% of pixel for pixel  shimmer \(f(sh, 1))%  GPU p50 \(f(gpu.percentile(0.5))) ms")
            _ = luma(scene.panels(at: 0), pose(looks[2]), e)
            let crop = Compositor.image(from: target)!.cropping(to: CGRect(x: 480, y: 400, width: 420, height: 200))!
            let big = CGContext(data: nil, width: 1260, height: 600, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
            big.interpolationQuality = .none
            big.draw(crop, in: CGRect(x: 0, y: 0, width: 1260, height: 600))
            try save(big.makeImage()!, out.appendingPathComponent("text-\(scale)x-\(f(e, 2)).png"))
        }
    }
}
