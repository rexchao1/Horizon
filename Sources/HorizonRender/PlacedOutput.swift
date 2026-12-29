import AppKit
import CoreVideo
import HorizonCore
import IOSurface
import Metal
import QuartzCore
import simd

/// Pictures without tearing that macOS itself puts in their place (docs/decisions.md 1).
///
/// Metal draws the view with a margin around it; Core Animation gets it in one transaction with the path it should take, and shows it at a
/// refresh. The drawables come from Core Animation, which alone knows when one is free again: each is written once, before it is handed
/// over. Never write into one afterwards; that froze the Mac.
final class PlacedOutput: NSObject, GlassesOutput, @unchecked Sendable {
    let layer = CALayer()
    let metal = CAMetalLayer()
    var isOpaque: Bool { true }
    /// The head is read this long before the refresh at which macOS takes the picture; it appears one refresh later. Measured with
    /// a hand-over 2 ms before (28 December); drawing it takes the rest. With monitors scrolling, at 3 ms nearly every picture came one refresh
    /// later, at 4.5 ms one in ten, at 6 ms more again.
    static let lead = 0.0045

    private let compositor: Compositor, background: MTLClearColor, refresh: RefreshClock
    private let provide: (CFTimeInterval) -> FrameInput, onShown: (@Sendable (simd_quatd, CFTimeInterval) -> Void)?
    private let lock = NSLock(), wake = DispatchSemaphore(value: 0)
    private var stats = FrameStatistics(), seams = SeamFinder()
    private var running = false, isResting = false, forceDraw = true, wasSeen = false
    private var size = CGSize.zero, bounds = CGRect.zero
    /// How long after the expected moment pictures appear, by macOS's word.
    private var slip = 0.0
    private var shown: (path: PicturePath, meant: Double, at: Double)?
    private let lead = ProcessInfo.processInfo.environment["HORIZON_MARGIN"].flatMap(Double.init).map { $0 / 1000 } ?? PlacedOutput.lead
    // Render thread only.
    private var last = LastFrame(), travel = 0.0, placedSize = CGSize.zero, placedBounds = CGRect.zero

    init(compositor: Compositor, background: MTLClearColor, screen: NSScreen, onShown: (@Sendable (simd_quatd, CFTimeInterval) -> Void)?,
         provide: @escaping (CFTimeInterval) -> FrameInput) {
        self.compositor = compositor
        self.background = background
        self.provide = provide
        self.onShown = onShown
        refresh = RefreshClock(screen)
        super.init()
        layer.backgroundColor = .black
        layer.isOpaque = true
        layer.masksToBounds = true
        Self.prepare(metal, device: compositor.device)
        layer.addSublayer(metal)
    }

    static func prepare(_ l: CAMetalLayer, device: MTLDevice) {
        l.device = device
        l.pixelFormat = Compositor.pixelFormat
        l.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        l.framebufferOnly = true
        l.isOpaque = true
        l.maximumDrawableCount = 3
        l.displaySyncEnabled = true
        l.presentsWithTransaction = true
        l.allowsNextDrawableTimeout = true
    }

    var statistics: FrameStatistics { lock.withLock { var s = stats; s.margin = lead * 1000; s.seams = seams; return s } }
    func resetStatistics() { lock.withLock { stats = FrameStatistics(); seams = SeamFinder(); shown = nil } }
    var rests: Bool {
        get { lock.withLock { isResting } }
        set { lock.withLock { isResting = newValue }; if !newValue { wake.signal() } }
    }
    func resize(_ size: CGSize, in bounds: CGRect) { lock.withLock { self.size = size; self.bounds = bounds; forceDraw = true } }

    func start() {
        guard lock.withLock({ () -> Bool in defer { running = true; forceDraw = true }; return !running }) else { return }
        let t = Thread { [weak self] in self?.run() }
        t.name = "Horizon output"
        t.qualityOfService = .userInteractive
        t.start()
    }
    func stop() { lock.withLock { running = false }; wake.signal() }

    private func run() {
        refresh.start()
        defer { refresh.stop() }
        var done = 0.0, drawable: CAMetalDrawable?
        while lock.withLock({ running }) {
            if rests { _ = wake.wait(timeout: .now() + 0.5); continue }
            autoreleasepool {
                let (at, period) = refresh.now, now = CACurrentMediaTime()
                guard at > 0, now - at < 0.25, period > 0.002 else { drawable = nil; Thread.sleep(forTimeInterval: 0.02); return }
                // Taken by macOS at `next`, seen one refresh later.
                var next = at + ((now + lead - 0.001 - at) / period).rounded(.up) * period
                if next < done + period / 2 { next += period }
                done = next
                if fit() { drawable = nil }
                if drawable == nil {
                    let asked = CACurrentMediaTime()
                    // Waits a second at most. Meanwhile the picture before comes to rest.
                    drawable = metal.nextDrawable()
                    lock.withLock { stats.drawableWait.add((CACurrentMediaTime() - asked) * 1000) }
                }
                guard let d = drawable else { return }
                let spare = next - lead - CACurrentMediaTime()
                if spare > 0 { Thread.sleep(forTimeInterval: spare) }
                lock.withLock { stats.tardy.add((CACurrentMediaTime() - next + lead) * 1000) }
                if draw(on: d, meant: next + period, period: period) { drawable = nil }
            }
        }
    }

    /// Lays the picture with its margin over the view. True when it changed.
    private func fit() -> Bool {
        let (size, bounds) = lock.withLock { (self.size, self.bounds) }
        guard size.width >= 1, bounds.width >= 1, size != placedSize || bounds != placedBounds else { return false }
        (placedSize, placedBounds) = (size, bounds)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        Self.lay(metal, over: bounds, pixels: size)
        CATransaction.commit()
        return true
    }

    static func lay(_ l: CALayer, over view: CGRect, pixels: CGSize) {
        let m = CGFloat(PicturePath.margin), points = view.width / pixels.width
        (l as? CAMetalLayer)?.drawableSize = CGSize(width: pixels.width + 2 * m, height: pixels.height + 2 * m)
        l.contentsScale = 1 / points
        l.bounds = CGRect(x: 0, y: 0, width: view.width + 2 * m * points, height: view.height + 2 * m * points)
        l.position = CGPoint(x: view.midX, y: view.midY)
    }

    /// One value for each refresh, changing halfway between two, so that it does not matter which moment near a refresh macOS asks for.
    static func animation(_ p: PicturePath, meant: Double, period: Double, focal: SIMD2<Double>) -> CAKeyframeAnimation {
        let a = CAKeyframeAnimation(keyPath: "transform"), base = p.head(late: 0), n = p.heads.count
        a.values = (0..<n).map { i in
            i == PicturePath.early ? NSValue(caTransform3D: CATransform3DIdentity) : NSValue(caTransform3D: transform(PicturePath.placement(from: base, to: p.heads[i], focal: focal)))
        }
        a.calculationMode = .discrete
        a.keyTimes = (0...n).map { NSNumber(value: Double($0) / Double(n)) }
        a.duration = Double(n) * period
        a.beginTime = meant - (Double(PicturePath.early) + 0.5) * period
        // Afterwards it stays where the path ended.
        a.fillMode = .both
        a.isRemovedOnCompletion = false
        return a
    }
    static func transform(_ h: simd_double3x3) -> CATransform3D {
        var m = CATransform3DIdentity
        let c = h.columns
        (m.m11, m.m12, m.m14) = (c.0.x, c.0.y, c.0.z)
        (m.m21, m.m22, m.m24) = (c.1.x, c.1.y, c.1.z)
        (m.m41, m.m42, m.m44) = (c.2.x, c.2.y, c.2.z)
        return m
    }

    private func draw(on drawable: CAMetalDrawable, meant: Double, period: Double) -> Bool {
        let began = CACurrentMediaTime(), expected = meant + lock.withLock { slip }
        let input = provide(expected), version = compositor.version
        let forced = lock.withLock { () -> Bool in defer { forceDraw = false }; return forceDraw }
        // A picture still on its way must not be the last one.
        guard last.isNew(input, version, forced: forced || travel > LastFrame.least) else { lock.withLock { stats.skipped += 1; shown = nil }; return false }
        guard let buffer = compositor.queue.makeCommandBuffer() else { return false }
        buffer.label = "Horizon placed frame"
        let headAt = input.headAt, path = PicturePath(drawnFor: input.head, optics: input.optics, head: headAt.map { at in { k in at(expected + k * period) } })
        compositor.encode(into: drawable.texture, buffer: buffer, panels: input.panels, head: input.rows?.first ?? input.head, optics: input.optics,
                          highlighted: input.highlighted, noteOpacity: input.noteOpacity, enhance: input.enhance, scanOut: input.rows?.scan,
                          comfort: input.comfort, background: background, margin: PicturePath.margin, seen: path.seen())
        travel = path.travel
        buffer.addCompletedHandler { [weak self] b in
            self?.lock.withLock {
                self?.stats.gpu.add((b.gpuEndTime - b.gpuStartTime) * 1000)
                self?.stats.gpuWait.add((b.gpuStartTime - began) * 1000)
            }
        }
        drawable.addPresentedHandler { [weak self] d in self?.appeared(d.presentedTime, path, meant: meant, period: period, began: began) }
        // The way Apple gives for `presentsWithTransaction`: picture and path arrive together.
        buffer.commit()
        buffer.waitUntilScheduled()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if path.isStill { metal.removeAnimation(forKey: "path") } else {
            metal.add(Self.animation(path, meant: meant, period: period, focal: input.optics.focal * Double(placedBounds.width / placedSize.width)), forKey: "path")
        }
        drawable.present()
        CATransaction.commit()
        CATransaction.flush()
        let took = (CACurrentMediaTime() - began) * 1000
        lock.withLock { stats.cpu.add(took); stats.handed.add(took); stats.drawn += 1 }
        return true
    }

    private func appeared(_ t: Double, _ path: PicturePath, meant: Double, period: Double, began: Double) {
        let refreshes = refresh.now.at
        var judged: [(simd_quatd, Double)] = []
        lock.withLock {
            guard t > 0 else { if onShown != nil, !wasSeen { forceDraw = true }; return }
            wasSeen = true
            let off = t - meant, late = Int((off / period).rounded())
            if let s = shown {
                // Refreshes without a new picture: the one before went on along its path.
                let gone = Int(((t - s.at) / period).rounded())
                if gone > 1, gone < 10 {
                    let was = Int(((s.at - s.meant) / period).rounded())
                    for i in 1..<gone { judged.append((s.path.head(late: was + i), s.at + Double(i) * period)) }
                    stats.late += 1
                    stats.repeated += gone - 1
                }
                stats.interval.add((t - s.at) * 1000)
            }
            // macOS places a late picture for the refresh that shows it: read back from the glasses, 0 of 1569 were elsewhere, with 1 to 11% late.
            judged.append((path.head(late: late), t))
            shown = (path, meant, t)
            if late >= 1 { stats.missed += 1 }
            stats.slip.add(off * 1000)
            stats.poseToGlass.add((t - began) * 1000)
            if late == 0 { slip = min(max(slip + (off > slip ? 5e-5 : -5e-5), -0.004), 0.004) }
            seams.appeared(path.head(late: late), at: t, refresh: refreshes, period: period)
        }
        for (head, at) in judged { onShown?(head, at) }
    }
}

/// What `PlacedOutput` would show, drawn offscreen by macOS's own renderer. For tests and measuring.
public final class PlacedPicture {
    private let compositor: Compositor, optics: Optics, renderer: CARenderer, target: MTLTexture, root = CALayer(), picture = CALayer(), queue: MTLCommandQueue
    private let surface: IOSurface, texture: MTLTexture

    public init?(_ compositor: Compositor, optics: Optics) {
        let w = optics.pixelsWide + 2 * PicturePath.margin, h = optics.pixelsHigh + 2 * PicturePath.margin
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Compositor.pixelFormat, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        let row = IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, w * 4)
        guard let queue = compositor.device.makeCommandQueue(),
              let surface = IOSurface(properties: [.width: w, .height: h, .bytesPerElement: 4, .bytesPerRow: row, .pixelFormat: kCVPixelFormatType_32BGRA]),
              let texture = compositor.device.makeTexture(descriptor: d, iosurface: surface, plane: 0) else { return nil }
        (d.width, d.height, d.pixelFormat) = (optics.pixelsWide, optics.pixelsHigh, .bgra8Unorm)
        guard let target = compositor.device.makeTexture(descriptor: d) else { return nil }
        (self.compositor, self.optics, self.queue, self.surface, self.texture, self.target) = (compositor, optics, queue, surface, texture, target)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        IOSurfaceSetValue(surface, "IOSurfaceColorSpace" as CFString, space.name! as CFString)
        renderer = CARenderer(mtlTexture: target, options: [kCARendererMetalCommandQueue: queue, kCARendererColorSpace: space])
        root.frame = CGRect(x: 0, y: 0, width: optics.pixelsWide, height: optics.pixelsHigh)
        root.backgroundColor = .black
        root.masksToBounds = true
        PlacedOutput.lay(picture, over: root.bounds, pixels: root.bounds.size)
        root.addSublayer(picture)
        renderer.layer = root
        renderer.bounds = root.bounds
    }

    /// The view as Metal drew it last, without its margin.
    var drawn: [UInt8] {
        var out = [UInt8](repeating: 0, count: optics.pixelsWide * optics.pixelsHigh * 4)
        texture.getBytes(&out, bytesPerRow: optics.pixelsWide * 4, from: MTLRegionMake2D(PicturePath.margin, PicturePath.margin, optics.pixelsWide, optics.pixelsHigh), mipmapLevel: 0)
        return out
    }

    /// The bytes of the view, top row first, `at` refreshes after the one that `head` was the head of. Nothing is kept from call to call.
    public func bytes(panels: [PanelState], drawnFor head: simd_quatd, path: PicturePath, at: Double, enhance: Double = 0, scanOut: (first: simd_quatd, scan: ScanOut)? = nil,
                      noteOpacity: Double = 0) -> [UInt8] {
        let b = compositor.queue.makeCommandBuffer()!, period = 1.0 / 120, meant = CACurrentMediaTime() + 1
        compositor.encode(into: texture, buffer: b, panels: panels, head: scanOut?.first ?? head, optics: optics, noteOpacity: noteOpacity, enhance: enhance,
                          scanOut: scanOut?.scan, margin: PicturePath.margin, seen: path.seen())
        b.commit()
        b.waitUntilCompleted()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = nil
        picture.contents = surface
        picture.removeAnimation(forKey: "path")
        if !path.isStill { picture.add(PlacedOutput.animation(path, meant: meant, period: period, focal: optics.focal), forKey: "path") }
        CATransaction.commit()
        CATransaction.flush()
        renderer.beginFrame(atTime: meant + at * period, timeStamp: nil)
        renderer.addUpdate(root.bounds)
        renderer.render()
        renderer.endFrame()
        let end = queue.makeCommandBuffer()!
        end.commit()
        end.waitUntilCompleted()
        let row = optics.pixelsWide * 4, high = optics.pixelsHigh
        var upsideDown = [UInt8](repeating: 0, count: row * high), out = upsideDown
        target.getBytes(&upsideDown, bytesPerRow: row, from: MTLRegionMake2D(0, 0, optics.pixelsWide, high), mipmapLevel: 0)
        for y in 0..<high { out.replaceSubrange(y * row..<(y + 1) * row, with: upsideDown[(high - 1 - y) * row..<(high - y) * row]) }
        return out
    }
}
