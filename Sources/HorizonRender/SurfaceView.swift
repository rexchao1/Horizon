import AppKit
import HorizonCore
import Metal
import QuartzCore
import simd

public struct FrameInput {
    public var panels: [PanelState]
    public var head: simd_quatd
    public var optics: Optics
    public var highlighted: Int?
    public var animating: Bool
    public var noteOpacity: Double
    public var enhance: Double

    public init(panels: [PanelState], head: simd_quatd, optics: Optics, highlighted: Int?, animating: Bool, noteOpacity: Double = 0, enhance: Double = 0) {
        self.panels = panels
        self.head = head
        self.optics = optics
        self.highlighted = highlighted
        self.animating = animating
        self.noteOpacity = noteOpacity
        self.enhance = enhance
    }
}

public struct FrameStatistics: Sendable {
    public var cpu = Timings()
    public var gpu = Timings()
    public var interval = Timings()
    /// From latching the head pose to the frame appearing.
    public var poseToGlass = Timings()
    public var drawn = 0
    public var skipped = 0
    /// Shown later than macOS had promised, so the head was predicted for the wrong moment.
    public var missed = 0
    /// How long before macOS's deadline the head is read, ms.
    public var margin = 0.0
    /// Consecutive presented frames more than one and a half refreshes apart.
    public var late = 0
}

/// A Metal layer driven by its display's own refresh on a dedicated thread. It asks for the
/// scene as late as it can, and does nothing when neither head nor pictures changed.
public final class SurfaceView: NSView {
    private let driver: Driver

    /// `provide` runs on the render thread with the expected on-glass time (CACurrentMediaTime base).
    public init(compositor: Compositor, maximumRate: Float, background: MTLClearColor = MTLClearColorMake(0, 0, 0, 1),
                provide: @escaping (CFTimeInterval) -> FrameInput) {
        driver = Driver(compositor: compositor, maximumRate: maximumRate, background: background, provide: provide)
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    public override func makeBackingLayer() -> CALayer { driver.layer }
    public var statistics: FrameStatistics { driver.statistics }
    public func resetStatistics() { driver.resetStatistics() }

    /// Fixes the pixel size regardless of the window's scale. Used by the glasses output.
    public var fixedDrawableSize: CGSize? { didSet { fitDrawable() } }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        fitDrawable()
        if window != nil { driver.start() } else { driver.stop() }
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fitDrawable()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        fitDrawable()
    }

    private func fitDrawable() {
        let scale = window?.backingScaleFactor ?? 2
        let size = fixedDrawableSize ?? CGSize(width: bounds.width * scale, height: bounds.height * scale)
        guard size.width >= 1, size.height >= 1 else { return }
        driver.resize(size)
    }

    public func stop() { driver.stop() }

    deinit { driver.stop() }
}

private final class Driver: NSObject, CAMetalDisplayLinkDelegate, @unchecked Sendable {
    let layer = CAMetalLayer()
    private let compositor: Compositor
    private let background: MTLClearColor
    private let provide: (CFTimeInterval) -> FrameInput
    private let maximumRate: Float

    private let lock = NSLock()
    private var stats = FrameStatistics()
    private var link: CAMetalDisplayLink?
    private var runLoop: CFRunLoop?
    private var running = false
    private var forceDraw = true
    private var lastPresented: CFTimeInterval = 0
    /// macOS asks for a frame a whole refresh before it must be ready, and drawing takes about 1.5 ms. The head is read
    /// this long before that deadline instead: every millisecond not predicted is less shake. Grows when a frame comes
    /// too late, and shrinks back over minutes.
    private var margin = Driver.leastMargin
    private static let leastMargin = 0.003

    // Render thread only.
    private var lastHead: simd_quatd?
    private var lastVersion = -1
    private var lastPanels: [PanelState] = []
    private var lastHighlighted: Int?
    private var lastNote = 0.0
    private var lastEnhance = 0.0

    init(compositor: Compositor, maximumRate: Float, background: MTLClearColor, provide: @escaping (CFTimeInterval) -> FrameInput) {
        self.compositor = compositor
        self.maximumRate = maximumRate
        self.background = background
        self.provide = provide
        super.init()
        layer.device = compositor.device
        layer.pixelFormat = Compositor.pixelFormat
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.maximumDrawableCount = 3
    }

    var statistics: FrameStatistics { lock.withLock { var s = stats; s.margin = margin * 1000; return s } }
    func resetStatistics() { lock.withLock { stats = FrameStatistics(); lastPresented = 0 } }

    func resize(_ size: CGSize) {
        layer.drawableSize = size
        lock.withLock { forceDraw = true }
    }

    func start() {
        let begin = lock.withLock { () -> Bool in
            if running { return false }
            running = true
            forceDraw = true
            return true
        }
        guard begin else { return }
        let thread = Thread { [weak self] in
            guard let self else { return }
            let link = CAMetalDisplayLink(metalLayer: self.layer)
            link.delegate = self
            link.preferredFrameLatency = 1
            link.preferredFrameRateRange = CAFrameRateRange(minimum: min(30, self.maximumRate), maximum: self.maximumRate, preferred: self.maximumRate)
            link.add(to: .current, forMode: .default)
            self.lock.withLock {
                self.link = link
                self.runLoop = CFRunLoopGetCurrent()
            }
            while self.lock.withLock({ self.running }) { _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.25)) }
            link.invalidate()
        }
        thread.name = "Horizon output"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        let loop = lock.withLock { () -> CFRunLoop? in
            running = false
            link = nil
            return runLoop
        }
        if let loop { CFRunLoopStop(loop) }
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        let spare = update.targetTimestamp - lock.withLock({ margin }) - CACurrentMediaTime()
        if spare > 0.0002, spare < 0.05 { Thread.sleep(forTimeInterval: spare) }
        let began = CACurrentMediaTime()
        let input = provide(update.targetPresentationTimestamp)
        let version = compositor.version
        let forced = lock.withLock { () -> Bool in defer { forceDraw = false }; return forceDraw }
        // 0.004° is about a sixth of a glasses pixel.
        let still = lastHead.map { Angles.between($0, input.head) < 0.004 } ?? false
        if !forced, still, !input.animating, version == lastVersion, input.panels == lastPanels, input.highlighted == lastHighlighted, input.noteOpacity == lastNote, input.enhance == lastEnhance {
            lock.withLock { stats.skipped += 1; lastPresented = 0 }
            return
        }
        lastHead = input.head
        lastVersion = version
        lastPanels = input.panels
        lastHighlighted = input.highlighted
        lastNote = input.noteOpacity
        lastEnhance = input.enhance

        guard let buffer = compositor.queue.makeCommandBuffer() else { return }
        buffer.label = "Horizon frame"
        let drawable = update.drawable
        compositor.encode(into: drawable.texture, buffer: buffer, panels: input.panels, head: input.head,
                          optics: input.optics, highlighted: input.highlighted, noteOpacity: input.noteOpacity, enhance: input.enhance, background: background)
        buffer.addCompletedHandler { [weak self] b in
            self?.lock.withLock { self?.stats.gpu.add((b.gpuEndTime - b.gpuStartTime) * 1000) }
        }
        let period = max(update.targetPresentationTimestamp - update.targetTimestamp, 1.0 / 240)
        let promised = update.targetPresentationTimestamp
        drawable.addPresentedHandler { [weak self] d in
            let t = d.presentedTime
            guard let self, t > 0 else { return }
            self.lock.withLock {
                if t - promised > period / 2 {
                    self.stats.missed += 1
                    self.margin = min(self.margin + 0.001, period)
                } else { self.margin = max(self.margin - 2e-7, Self.leastMargin) }
                self.stats.poseToGlass.add((t - began) * 1000)
                if self.lastPresented > 0 {
                    let gap = t - self.lastPresented
                    self.stats.interval.add(gap * 1000)
                    if gap > max(period, 1 / Double(self.maximumRate)) * 1.5 { self.stats.late += 1 }
                }
                self.lastPresented = t
            }
        }
        buffer.present(drawable)
        buffer.commit()
        let cpu = (CACurrentMediaTime() - began) * 1000
        lock.withLock {
            stats.cpu.add(cpu)
            stats.drawn += 1
        }
    }
}
