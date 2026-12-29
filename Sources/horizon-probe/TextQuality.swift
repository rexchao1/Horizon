import AppKit
import HorizonCore
import HorizonRender
import HorizonSystem
import Metal
import simd

/// How well small text survives being drawn on a monitor in space while a real head moves. Offscreen only.
///
///     horizon-probe text [--out DIR] [--recording FILE] [--quick]
///     horizon-probe text --time      only the GPU time; --margin compares it with the margin of `PlacedOutput`
///     horizon-probe text --placed    through that output, on time and late, against today's
///     horizon-probe text --curved [--out DIR]     bent monitors against flat ones, in the middle and at the edge
///     horizon-probe text --leaning [--out DIR]    leaning ones, in the middle, at the far edge and at the near one
///     horizon-probe text --scan [--recording FILE] [--scan-time MS] [--read-to-shown MS]
///
/// Every frame is drawn as the glasses would show it, then seen as an eye sees it that follows the monitor: blurred by the
/// eye's own optics and laid back onto the monitor, so that only what the drawing adds is left. The measure for all of it is
/// a real monitor of the same resolution hanging in the same place.
func textQuality() throws {
    if flag("scan") { return try scanOut() }
    let out = option("out").map { URL(fileURLWithPath: $0, isDirectory: true) }
    if let out { try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true) }
    let judge = try TextJudge()
    if flag("time") { return judge.time() }
    if flag("margin") { return judge.timeMargin() }
    if flag("curved") { return try curved(judge, out) }
    if flag("leaning") { return try leaning(judge, out) }
    if flag("placed") {
        print("                                    sharp strokes weight  error  rings  crawl still/pan  fringe")
        for (name, late) in [("today", nil), ("placed, on time", 0), ("placed, one refresh late", 1)] as [(String, Int?)] {
            judge.late = late
            for light in [false, true] { print("\(name.padding(toLength: 25, withPad: " ", startingAt: 0)) \(light ? "dark " : "light") \(judge.measure(light: light, scale: 2, width: 1.2, enhance: 1))") }
        }
        return
    }
    print("""
    sharp    fine detail against the real monitor, 100% is equal
    strokes  how far thin strokes stand out from the ground, against the real monitor
    weight   how much ink there is; over 100% text looks bolder than it should, under 100% thinner
    error    everything that differs from the real monitor, in % of the text's contrast
    rings    halo past the lightest and darkest tone of the text, in % of its contrast (99.9th percentile)
    crawl    how much a place on the monitor flickers from frame to frame, in % of contrast: head nearly still, slow pan
    fringe   colour that is not in the source, in steps of 255
    """)
    for (name, width) in flag("quick") ? [("as hung", 1.2)] : [("as hung", 1.2), ("smaller", 0.9), ("larger", 1.7)] {
        print("\n\(name), \(f(judge.pixelsPerPoint(width))) glasses pixels a point           sharp strokes weight  error  rings  crawl still/pan  fringe")
        for scale in [1, 2] { for light in [false, true] { for enhance in [0.0, 1.0] {
            let r = judge.measure(light: light, scale: scale, width: width, enhance: enhance)
            print("  \(scale)x \(light ? "dark on light" : "light on dark") \(enhance > 0 ? "enhanced" : "plain   ")            \(r)")
            if let out, width == 1.2 { try save(judge.crop, out.appendingPathComponent("\(light ? "light" : "dark")-\(scale)x-\(enhance > 0 ? "enhanced" : "plain").png")) }
        } } }
    }
    print("\nthe monitor's edge on black: crawl \(f(judge.edge(enhance: 1), 2))% of white")
    if !flag("quick") { judge.time() }
}

final class TextJudge {
    struct Result: CustomStringConvertible {
        var sharp = 0.0, strokes = 0.0, weight = 0.0, error = 0.0, rings = 0.0, still = 0.0, pan = 0.0, fringe = 0.0
        var description: String {
            func p(_ v: Double, _ d: Int, _ n: Int) -> String { let s = f(v, d); return String(repeating: " ", count: max(0, n - s.count)) + s }
            return "\(p(sharp, 0, 5))  \(p(strokes, 0, 5))  \(p(weight, 0, 5))  \(p(error, 1, 5))  \(p(rings, 1, 5))    \(p(still, 2, 5)) / \(p(pan, 2, 5))  \(p(fringe, 1, 5))"
        }
    }

    let c: Compositor, optics = Optics.xreal1S, target: MTLTexture
    /// Two stretches of a real head at 120 a second, turned so that they start straight ahead.
    let still: [simd_quatd], pan: [simd_quatd]
    var crop: CGImage { magnified(Compositor.image(from: target)!) }
    /// The part of the page that is looked at, in points, and how finely.
    var box = CGRect(x: 760, y: 500, width: 400, height: 170)
    private let fine = 2.0
    /// How the monitor hangs, and where the head turns before it moves as recorded.
    var curve = 0.0, lean = 0.0, shape = Shape.normal, turn = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
    private var wide: Double { shape == .ultrawide ? 3840 : 1920 }
    /// Glasses pixels: the eye's blur of about one arc minute together with the width of a pixel.
    private let blur = 0.45

    init() throws {
        c = try Compositor()
        target = c.makeOffscreenTarget(optics: optics)!
        let samples = try wornMotion()
        var tracker = HeadTracker(), poses: [simd_quatd] = [], next = samples[0].time
        for s in samples { tracker.add(s); if s.time >= next { poses.append(tracker.orientation); next += 1 / 120.0 } }
        // The calmest second-quarter of a slow turn and of rest, found by how far the head went and how evenly.
        let n = 48
        func stretch(_ degrees: ClosedRange<Double>) -> [simd_quatd] {
            var best = (score: Double.infinity, at: 240)
            for i in stride(from: 240, to: poses.count - n, by: 12) {
                let far = Angles.between(poses[i], poses[i + n]), half = Angles.between(poses[i], poses[i + n / 2])
                guard degrees.contains(far) else { continue }
                let score = abs(half * 2 - far) / far
                if score < best.score { best = (score, i) }
            }
            let first = poses[best.at + n / 2].inverse
            // A head is never quite level.
            let tilt = simd_quatd(angle: 0.8 * .pi / 180, axis: SIMD3(0, 0, 1))
            return (0..<n).map { tilt * first * poses[best.at + $0] }
        }
        still = stretch(0.05...0.4)
        pan = stretch(3...6)
    }

    func pixelsPerPoint(_ width: Double) -> Double { width / optics.pixelExactWidth(distance: 1.6, pointsWide: Int(wide)) }

    func panel(_ width: Double) -> PanelState {
        let s = SpatialScene(layout: MonitorLayout(name: "", placements: [Placement(slot: 0, yaw: 0, pitch: 0, width: width, shape: shape, curve: curve, lean: lean)]), optics: optics)
        return s.panels(at: 0)[0]
    }
    /// A place on the page, on the monitor.
    private func on(_ p: PanelState, _ at: SIMD2<Double>) -> SIMD3<Double> { p.point(at.x / wide - 0.5, 0.5 - at.y / 1200) }
    /// Turns to the middle of `box`.
    func lookAtBox(_ width: Double) {
        let at = on(panel(width), SIMD2(box.midX, box.midY))
        turn = Angles.orientation(yawDegrees: atan2(at.x, -at.z) * 180 / .pi, pitchDegrees: atan2(at.y, hypot(at.x, at.z)) * 180 / .pi)
    }
    /// How wide and how high a letter in the middle of `box` looks against one in the middle of the monitor.
    func letters(_ width: Double) -> SIMD2<Double> {
        let p = panel(width), c = SIMD2(Double(box.midX), Double(box.midY)), m = SIMD2(wide / 2, 600)
        func angle(_ a: SIMD2<Double>, _ d: SIMD2<Double>) -> Double {
            let (u, v) = (simd_normalize(on(p, a - d)), simd_normalize(on(p, a + d)))
            return 2 * asin(simd_length(u - v) / 2)
        }
        return SIMD2(angle(c, SIMD2(4, 0)) / angle(m, SIMD2(4, 0)), angle(c, SIMD2(0, 4)) / angle(m, SIMD2(0, 4))) * 100
    }

    /// Not nil: as `HORIZON_OUTPUT=placed` shows it so many refreshes late, in a turn of 10° a second.
    var late: Int?
    private lazy var placed = PlacedPicture(c, optics: optics)!
    private let one = NSLock()

    private func draw(_ p: [PanelState], _ head: simd_quatd, _ enhance: Double, on target: MTLTexture) -> [Float] {
        if let late {
            let turn = { (k: Double) in simd_quatd(angle: k * 10 / 120 * .pi / 180, axis: simd_normalize(SIMD3(0.3, 1, 0.1))) }
            let first = head * turn(-Double(late))
            return one.withLock { Self.linear(placed.bytes(panels: p, drawnFor: first, path: PicturePath(drawnFor: first, optics: optics) { first * turn($0) }, at: Double(late), enhance: enhance)) }
        }
        let b = c.queue.makeCommandBuffer()!
        c.encode(into: target, buffer: b, panels: p, head: head, optics: optics, enhance: enhance)
        b.commit()
        b.waitUntilCompleted()
        return Self.linear(target)
    }

    private static let toLinear: [Float] = (0..<256).map { let v = Float($0) / 255; return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    private static func lightness(_ v: Float) -> Float { let x = max(v, 0); return x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055 }
    /// Three light values a pixel, red first.
    private static func linear(_ t: MTLTexture) -> [Float] {
        var raw = [UInt8](repeating: 0, count: t.width * t.height * 4)
        t.getBytes(&raw, bytesPerRow: t.width * 4, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0)
        return linear(raw)
    }
    private static func linear(_ raw: [UInt8]) -> [Float] {
        [Float](unsafeUninitializedCapacity: raw.count / 4 * 3) { p, n in
            for i in 0..<raw.count / 4 { for k in 0..<3 { p[i * 3 + k] = toLinear[Int(raw[i * 4 + 2 - k])] } }
            n = raw.count / 4 * 3
        }
    }

    /// What the eye sees of `picture` at each fine place of `area`, as lightness 0...1. `place` turns points of the page into pixels.
    private func seen(_ picture: [Float], wide: Int, high: Int, blur: Double, area: CGRect, _ place: (SIMD2<Double>) -> SIMD2<Double>) -> [SIMD3<Float>] {
        let w = Int(area.width * fine), h = Int(area.height * fine), reach = Int((blur * 2.6 + 0.5).rounded(.up))
        let k = Float(-0.5 / (blur * blur))
        return withoutActuallyEscaping(place) { place in
            [SIMD3<Float>](unsafeUninitializedCapacity: w * h) { p, n in
                nonisolated(unsafe) let p = p
                picture.withUnsafeBufferPointer { q in
                    nonisolated(unsafe) let q = q, place = place
                    DispatchQueue.concurrentPerform(iterations: h) { y in
                        for x in 0..<w {
                            let at = place(SIMD2(area.minX + (Double(x) + 0.5) / fine, area.minY + (Double(y) + 0.5) / fine)) - 0.5
                            let cx = Int(at.x.rounded()), cy = Int(at.y.rounded())
                            var sum = SIMD3<Float>.zero, all: Float = 0
                            for v in -reach...reach { for u in -reach...reach {
                                let px = cx + u, py = cy + v
                                let dx = Float(Double(px) - at.x), dy = Float(Double(py) - at.y), g = exp(k * (dx * dx + dy * dy))
                                all += g
                                guard px >= 0, py >= 0, px < wide, py < high else { continue }
                                let i = (py * wide + px) * 3
                                sum += SIMD3(q[i], q[i + 1], q[i + 2]) * g
                            } }
                            sum /= all
                            p[y * w + x] = SIMD3(Self.lightness(sum.x), Self.lightness(sum.y), Self.lightness(sum.z))
                        }
                    }
                }
                n = w * h
            }
        }
    }

    private func looks(_ p: PanelState, _ heads: [simd_quatd], _ enhance: Double, _ area: CGRect) -> [[SIMD3<Float>]] {
        nonisolated(unsafe) var all = [[SIMD3<Float>]](repeating: [], count: heads.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: heads.count) { i in autoreleasepool {
            let head = turn * heads[i], m = optics.projection() * simd_double4x4(head.inverse)
            let picture = draw([p], head, enhance, on: c.makeOffscreenTarget(optics: optics)!)
            let wide = Double(optics.pixelsWide), high = Double(optics.pixelsHigh)
            let one = seen(picture, wide: optics.pixelsWide, high: optics.pixelsHigh, blur: blur, area: area) { at in
                let q = m * SIMD4(on(p, at), 1)
                return SIMD2((q.x / q.w + 1) / 2 * wide, (1 - q.y / q.w) / 2 * high)
            }
            lock.withLock { all[i] = one }
        } }
        return all
    }

    /// Mean over time, and how much each place changes, root mean square over all places.
    private func overTime(_ frames: [[SIMD3<Float>]]) -> (mean: [SIMD3<Float>], change: Double) {
        let n = Float(frames.count)
        var mean = [SIMD3<Float>](repeating: .zero, count: frames[0].count), total = 0.0
        for fr in frames { for i in fr.indices { mean[i] += fr[i] / n } }
        for fr in frames { var s: Float = 0; for i in fr.indices { let d = fr[i].y - mean[i].y; s += d * d }; total += Double(s) }
        return (mean, (total / Double(n) / Double(mean.count)).squareRoot())
    }

    func measure(light: Bool, scale: Int, width: Double, enhance: Double) -> Result {
        let page = TextPage.make(light: light, scale: scale, points: (Int(wide), 1200))
        c.update(slot: 0, image: page)
        let p = panel(width), perPoint = pixelsPerPoint(width)
        // The real monitor: the page's own pixels, blurred by the eye alone.
        var raw = [UInt8](repeating: 0, count: page.width * page.height * 4)
        CGContext(data: &raw, width: page.width, height: page.height, bitsPerComponent: 8, bytesPerRow: page.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!.draw(page, in: CGRect(x: 0, y: 0, width: page.width, height: page.height))
        let real = seen(Self.linear(raw), wide: page.width, high: page.height, blur: max(0.3, blur * Double(scale) / perPoint), area: box) { $0 * Double(scale) }
        let (quiet, still) = overTime(looks(p, still, enhance, box)), (_, pan) = overTime(looks(p, self.pan, enhance, box))
        _ = draw([p], turn * self.still[0], enhance, on: target)

        let tone = light ? TextPage.light : TextPage.dark, ground = Float(tone.ground), ink = Float(tone.ink), span = Double(abs(ink - ground))
        let w = Int(box.width * fine), h = Int(box.height * fine)
        func detail(_ a: [SIMD3<Float>]) -> Double {
            var s: Float = 0
            for y in 0..<h - 2 { for x in 0..<w - 2 { let i = y * w + x, dx = a[i + 2].y - a[i].y, dy = a[i + 2 * w].y - a[i].y; s += dx * dx + dy * dy } }
            return Double(s).squareRoot()
        }
        // Thin strokes: where the real monitor's text stands out most, the top tenth.
        let far = real.map { abs($0.y - ground) }, limit = far.sorted()[far.count * 9 / 10]
        var strokes = (0.0, 0.0), inkSum = (0.0, 0.0), error = 0.0, over: [Float] = [], fringe = 0.0
        for i in real.indices {
            let a = quiet[i], b = real[i], sign: Float = light ? -1 : 1
            if far[i] >= limit { strokes.0 += Double((a.y - ground) * sign); strokes.1 += Double((b.y - ground) * sign) }
            inkSum.0 += Double((a.y - ground) * sign); inkSum.1 += Double((b.y - ground) * sign)
            error += Double((a.y - b.y) * (a.y - b.y))
            over.append(max(min(ground, ink) - a.y, a.y - max(ground, ink), 0))
            let ca = SIMD2(a.x - a.y, a.z - a.y), cb = SIMD2(b.x - b.y, b.z - b.y)
            fringe += Double(simd_length_squared(ca - cb))
        }
        over.sort()
        let n = Double(real.count)
        return Result(sharp: detail(quiet) / detail(real) * 100, strokes: strokes.0 / strokes.1 * 100, weight: inkSum.0 / inkSum.1 * 100,
                      error: (error / n).squareRoot() / span * 100, rings: Double(over[Int(n * 0.999)]) / span * 100,
                      still: still / span * 100, pan: pan / span * 100, fringe: (fringe / n).squareRoot() * 255)
    }

    /// How much the thin upright and level lines of windows flicker, one point wide, in % of white: head nearly still, slow pan.
    func lines(width: Double) -> (still: Double, pan: Double) {
        let s = CGContext(data: nil, width: Int(wide), height: 1200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
        s.setFillColor(CGColor(gray: 0.12, alpha: 1)); s.fill(CGRect(x: 0, y: 0, width: wide, height: 1200))
        s.setFillColor(CGColor(gray: 0.85, alpha: 1))
        for y in stride(from: 10, to: 1200, by: 20) { s.fill(CGRect(x: 0, y: y, width: Int(wide), height: 1)) }
        c.update(slot: 0, image: s.makeImage()!)
        let p = panel(width)
        return (overTime(looks(p, still, 1, box)).change * 100, overTime(looks(p, pan, 1, box)).change * 100)
    }

    /// The lower right corner of a white page on black, small enough to be in view.
    func edge(enhance: Double) -> Double {
        let s = CGContext(data: nil, width: 1920, height: 1200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
        s.setFillColor(CGColor(srgbRed: 0.9, green: 0.9, blue: 0.9, alpha: 1)); s.fill(CGRect(x: 0, y: 0, width: 1920, height: 1200))
        c.update(slot: 0, image: s.makeImage()!)
        return overTime(looks(panel(0.7), still + pan, enhance, CGRect(x: 1700, y: 1100, width: 240, height: 115))).change * 100
    }

    /// Two monitors in view, one frame every 120th of a second as in the app: an unhurried GPU runs slower than a busy one.
    func time() {
        for bend in [0.0, 1, 0, 1] { curve = bend; print(bend > 0 ? "fully curved" : "flat"); timeOnce() }
        curve = 0
    }
    /// The same with the margin of `PlacedOutput`, turn and turn about.
    func timeMargin() {
        let m = PicturePath.margin, wide = c.makeOffscreenTarget(optics: Optics(pixelsWide: 1920 + 2 * m, pixelsHigh: 1200 + 2 * m, focal: optics.focal))!
        for _ in 0..<2 { print("as now"); timeOnce([1]); print("with a margin of \(m) pixels"); timeOnce([1], on: wide, margin: m) }
    }
    private func timeOnce(_ enhances: [Double] = [0, 1], on other: MTLTexture? = nil, margin: Int = 0) {
        for slot in 0..<2 { c.update(slot: slot, image: TextPage.make(light: true, scale: 2)) }
        var ps = [panel(1.2), panel(1.2)]
        ps[1].slot = 1
        for i in 0..<2 { ps[i].orientation = Angles.orientation(yawDegrees: i == 0 ? -11 : 33, pitchDegrees: 0) }
        let head = Angles.orientation(yawDegrees: 11, pitchDegrees: 0)
        for paced in [true, false] { for e in enhances {
            // Medians of five runs: other work on this Mac comes and goes.
            var mid: [Double] = [], late: [Double] = []
            for _ in 0..<5 {
                var t = Timings(capacity: 240)
                for i in 0..<240 {
                    let began = CACurrentMediaTime(), b = c.queue.makeCommandBuffer()!
                    c.encode(into: other ?? target, buffer: b, panels: ps, head: head * still[i % still.count], optics: optics, enhance: e, margin: margin)
                    b.commit(); b.waitUntilCompleted()
                    t.add((b.gpuEndTime - b.gpuStartTime) * 1000)
                    let rest = began + 1 / 120.0 - CACurrentMediaTime()
                    if paced, rest > 0 { Thread.sleep(forTimeInterval: rest) }
                }
                mid.append(t.percentile(0.5)); late.append(t.percentile(0.99))
            }
            print("GPU, two monitors at 2x, \(paced ? "120 frames a second" : "without pause      "), \(e > 0 ? "enhanced" : "plain   "): \(f(mid.sorted()[mid.count / 2])) ms, 99th percentile \(f(late.sorted()[late.count / 2]))")
        } }
    }

    private func magnified(_ i: CGImage) -> CGImage {
        let crop = i.cropping(to: CGRect(x: 770, y: 500, width: 400, height: 180))!
        let big = CGContext(data: nil, width: 1200, height: 540, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
        big.interpolationQuality = .none
        big.draw(crop, in: CGRect(x: 0, y: 0, width: 1200, height: 540))
        return big.makeImage()!
    }
}

/// Everything against the real monitor as it looks from the middle, so what the edge of a flat one loses by its slant counts too.
private func curved(_ judge: TextJudge, _ out: URL?) throws {
    print("letters: how wide and high they look there to someone who turns to them, against the middle, %. lines: flicker of level lines, % of white. Rest as `text`.")
    for (shape, wide) in [(Shape.normal, 1920.0), (.ultrawide, 3840)] {
        judge.shape = shape
        let width = 1.2 * wide / 1920
        for (place, box, turns) in [("in the middle", CGRect(x: wide / 2 - 200, y: 500, width: 400, height: 170), true),
                                    ("at the right edge", CGRect(x: wide - 420, y: 500, width: 400, height: 170), true),
                                    ("upper right corner", CGRect(x: wide - 420, y: 20, width: 400, height: 170), true),
                                    ("top, half way right, looking ahead", CGRect(x: wide / 2 + 280, y: 60, width: 400, height: 170), false)] {
            judge.box = box
            print("\n\(shape.rawValue), \(place)        letters wide  high   sharp strokes weight  error  rings  crawl still/pan  fringe   lines still/pan")
            for curve in [0, 0.25, 0.5, 0.75, 1] {
                judge.curve = curve
                if turns { judge.lookAtBox(width) } else { judge.turn = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1) }
                let l = judge.letters(width), n = judge.lines(width: width), r = judge.measure(light: false, scale: 2, width: width, enhance: 1)
                print("  curve \(f(curve))      \(f(l.x, 1))  \(f(l.y, 1))   \(r)     \(f(n.still)) / \(f(n.pan))")
                if let out, curve == 0 || curve == 1 { try save(Compositor.image(from: judge.target)!, out.appendingPathComponent("\(shape.rawValue)-\(place.replacingOccurrences(of: " ", with: "-"))-\(Int(curve * 100)).png")) }
            }
        }
    }
}

/// Against the real monitor facing the wearer, so what the slant costs counts too. The letter is the x of 13 points on a monitor with large text.
private func leaning(_ judge: TextJudge, _ out: URL?) throws {
    print("letters: how wide and high they look there to someone who turns to them, against the middle of one that faces them, %. x: arc minutes. Rest as `text`.")
    for (place, y) in [("middle", 500.0), ("upper edge", 20), ("lower edge", 1010)] {
        judge.box = CGRect(x: 760, y: y, width: 400, height: 170)
        print("\n\(place.padding(toLength: 12, withPad: " ", startingAt: 0))   letters wide  high     x   sharp strokes weight  error  rings  crawl still/pan  fringe")
        for (lean, curve) in [(-20.0, 0.0), (-10, 0), (0, 0), (10, 0), (15, 0), (20, 0), (25, 0), (30, 0), (20, 1)] {
            (judge.lean, judge.curve) = (lean, curve)
            judge.lookAtBox(1.2)
            let l = judge.letters(1.2), r = judge.measure(light: false, scale: 2, width: 1.2, enhance: 1)
            // The middle itself is foreshortened, and `letters` compares with that.
            let high = l.y * cos(lean * .pi / 180)
            print("  \(f(lean, 0))°\(curve > 0 ? " bent" : "     ")   \(f(l.x, 1))  \(f(high, 1))   \(f(12.3 * high / 100, 1))   \(r)")
            if let out, abs(lean) == 20 || lean == 0, curve == 0 { try save(judge.crop, out.appendingPathComponent("lean-\(place.replacingOccurrences(of: " ", with: "-"))-\(Int(lean)).png")) }
        }
    }
}

private func wornMotion() throws -> [IMUSample] {
    let file = option("recording") ?? NSHomeDirectory() + "/Library/Application Support/Horizon/recordings/worn-2026-12-28.f64"
    return try Recording.read(URL(fileURLWithPath: file))
}

/// How far the picture's corners are from where they belong while the head turns, if the glasses light their rows one after
/// another, with and without `ScanOut`. The head is the recorded one, predicted as in the app.
private func scanOut() throws {
    let samples = try wornMotion(), optics = Optics.xreal1S
    let scan = (option("scan-time").flatMap(Double.init) ?? 8) / 1000, ahead = (option("read-to-shown").flatMap(Double.init) ?? 20) / 1000
    var tracker = HeadTracker(), predictor = HeadPredictor(), poses: [simd_quatd] = []
    for s in samples { tracker.add(s); poses.append(tracker.orientation) }
    func real(_ t: Double, from i: Int) -> simd_quatd {
        var j = i
        while j < samples.count - 2, samples[j + 1].time < t { j += 1 }
        return simd_slerp(poses[j], poses[j + 1], min(max((t - samples[j].time) / (samples[j + 1].time - samples[j].time), 0), 1))
    }
    struct Case { var name: String, strength: Double, early: Double, rolls: Double }
    let cases = [Case(name: "rows roll, not corrected, aimed at the middle row", strength: 0, early: 0, rolls: 1),
                 Case(name: "rows roll, not corrected, aimed at the top row", strength: 0, early: 0.5, rolls: 1),
                 Case(name: "rows roll, corrected", strength: 1, early: 0, rolls: 1),
                 Case(name: "rows roll, corrected the wrong way round", strength: -1, early: 0, rolls: 1),
                 Case(name: "all rows light together, corrected by mistake", strength: 1, early: 0, rolls: 0)]
    let corners = [SIMD2(-0.95, 0.95), SIMD2(0.95, 0.95), SIMD2(-0.95, -0.95), SIMD2(0.95, -0.95)]
    var off = [[[Double]]](repeating: [[], []], count: cases.count), lean = [[Double]](repeating: [], count: cases.count), speeds: [Double] = []
    var next = 0, again = HeadTracker()
    let start = samples[0].time
    for frame in 60..<Int((samples.last!.time - start - 0.2) * 120) {
        let read = start + Double(frame) / 120
        while next < samples.count, samples[next].time <= read { again.add(samples[next]); predictor.add(again.orientation, again.rate, samples[next].time); next += 1 }
        guard again.angularSpeed > 20 else { continue }
        speeds.append(again.angularSpeed)
        for (n, c) in cases.enumerated() {
            let middle = read + ahead - c.early * scan
            guard let first = predictor.predict(middle - scan / 2), let last = predictor.predict(middle + scan / 2) else { continue }
            let (top, bottom) = ScanOut(headAtLastRow: last, strength: c.strength).ends(from: first)
            var e: [SIMD2<Double>] = []
            for p in corners {
                let ray = SIMD3(p.x * optics.halfTangents.x, p.y * optics.halfTangents.y, -1), row = (1 - p.y) / 2
                let drawn = simd_slerp(top, bottom, row), lit = real(read + ahead + (row - 0.5) * scan * c.rolls, from: next - 1)
                let d = (lit.inverse * drawn).act(ray)
                e.append((SIMD2(d.x, d.y) / -d.z - SIMD2(ray.x, ray.y)) * optics.focal)
            }
            off[n][0] += [simd_length(e[0]), simd_length(e[1])]
            off[n][1] += [simd_length(e[2]), simd_length(e[3])]
            lean[n].append(simd_length(e[2] + e[3] - e[0] - e[1]) / 2)
        }
    }
    func say(_ v: [Double]) -> String { let s = v.sorted(); return s.isEmpty ? "–" : "\(f(s[s.count / 2], 1)) (\(f(s[s.count * 95 / 100], 1)))" }
    print("\(speeds.count) frames with the head faster than 20°/s, middle \(f(speeds.sorted()[speeds.count / 2], 0))°/s; rows \(f(scan * 1000, 1)) ms from top to bottom.")
    print("Glasses pixels away from the right place, middle and 95th percentile. Lean: the bottom against the top.")
    for (n, c) in cases.enumerated() {
        print("  \(c.name.padding(toLength: 50, withPad: " ", startingAt: 0)) top corners \(say(off[n][0]))  bottom corners \(say(off[n][1]))  lean \(say(lean[n]))")
    }
}
