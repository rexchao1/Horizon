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
    public var comfort = Comfort()
    /// Where the head is for the glasses' first row, and for the last. `head` stays the one for the moment asked for.
    public var rows: (first: simd_quatd, scan: ScanOut)?
    /// The head at other moments, asked for with the same clock, while the picture depends on it. For `PlacedOutput`.
    public var headAt: ((CFTimeInterval) -> simd_quatd)?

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
    /// How long before the refresh the head is read, ms. 0 when macOS decides.
    public var margin = 0.0
    /// From reading the head to the GPU starting, and from it finishing to the picture appearing, ms.
    public var gpuWait = Timings(), flip = Timings()
    /// Waiting, drawing and flipping of the pictures that came more than 2 ms late.
    public var slow: [SIMD3<Double>] = []
    /// How long after the refresh each picture appeared, ms. The spread is what prediction cannot make up for.
    public var slip = Timings()
    /// Drawing began this much later than planned, ms.
    public var tardy = Timings()
    /// Of `missed`, those right after another one: whether lateness lasts or comes singly.
    public var missedAgain = 0
    /// Refreshes left out so that a late picture does not make all after it late.
    public var held = 0
    /// Waiting for macOS to give back a picture to draw into, ms.
    public var drawableWait = Timings()
    /// From reading the head to Metal passing the picture on to macOS, ms.
    public var handed = Timings()
    /// Consecutive presented frames more than one and a half refreshes apart.
    public var late = 0
    /// Refreshes that showed the picture before once more.
    public var repeated = 0
    /// Pictures that appeared while the glasses were reading the screen, as far as macOS's times tell.
    public var seams = SeamFinder()
}

/// What draws into a `SurfaceView`.
protocol GlassesOutput: AnyObject {
    /// The view's own.
    var layer: CALayer { get }
    var metal: CAMetalLayer { get }
    var isOpaque: Bool { get }
    var statistics: FrameStatistics { get }
    var rests: Bool { get set }
    func resetStatistics()
    func resize(_ size: CGSize, in bounds: CGRect)
    func start()
    func stop()
}

/// The last thing drawn, so that nothing is drawn again when nothing changed.
struct LastFrame {
    /// Degrees; about a sixth of a glasses pixel.
    static let least = 0.004
    private var input: FrameInput?, version = -1

    mutating func isNew(_ new: FrameInput, _ v: Int, forced: Bool) -> Bool {
        if !forced, let old = input, Angles.between(old.head, new.head) < Self.least, !new.animating, v == version, new.panels == old.panels, new.highlighted == old.highlighted,
           new.noteOpacity == old.noteOpacity, new.enhance == old.enhance, new.comfort == old.comfort, new.rows?.scan.strength == old.rows?.scan.strength { return false }
        (input, version) = (new, v)
        input?.headAt = nil
        return true
    }
}

/// A Metal layer driven by its display's own refresh on a dedicated thread. It asks for the
/// scene as late as it can, and does nothing when neither head nor pictures changed.
public final class SurfaceView: NSView {
    /// How pictures get to the glasses. `placed` never tears; it stays a choice until the glasses show it is better (docs/decisions.md 1).
    public enum Way: Sendable { case queued, direct, placed }
    private let driver: GlassesOutput

    /// `provide` runs on the render thread with the expected on-glass time (CACurrentMediaTime base).
    /// `to` is for a view that covers that whole screen and nothing else. `direct`: pictures go out just before each
    /// refresh, past the queue macOS keeps. `onShown` hears which head a picture was drawn for and when it appeared.
    public init(compositor: Compositor, maximumRate: Float, background: MTLClearColor = MTLClearColorMake(0, 0, 0, 1),
                to screen: NSScreen? = nil, _ way: Way = .queued, onShown: (@Sendable (simd_quatd, CFTimeInterval) -> Void)? = nil,
                provide: @escaping (CFTimeInterval) -> FrameInput) {
        if way == .placed, let screen { driver = PlacedOutput(compositor: compositor, background: background, screen: screen, onShown: onShown, provide: provide) } else {
            driver = Driver(compositor: compositor, maximumRate: maximumRate, background: background, screen: way == .direct ? screen : nil, onShown: onShown, provide: provide)
        }
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    public override func makeBackingLayer() -> CALayer { driver.layer }
    public var statistics: FrameStatistics { driver.statistics }
    public func resetStatistics() { driver.resetStatistics() }

    /// Saying so makes AppKit leave out the window's background behind it, which can keep macOS from passing the picture straight to
    /// the screen (found by athei/mtld3d, issue 1123; no code of theirs).
    public override var isOpaque: Bool { driver.isOpaque }

    /// Whether macOS passes the pictures straight to the screen or draws the screen itself with them, as the Metal HUD says. For checks only:
    /// not a public call, so nil when it is not there. 0 is straight, all ones is no screen (athei/mtld3d issue 1123).
    public var compositingStatus: UInt64? {
        let ask = NSSelectorFromString("displayCompositingInternalStatus")
        guard driver.metal.responds(to: ask), let method = driver.metal.method(for: ask) else { return nil }
        return unsafeBitCast(method, to: (@convention(c) (AnyObject, Selector) -> UInt64).self)(driver.metal, ask)
    }

    /// While true nothing is drawn and the output thread sleeps: for a picture that is black and stays so.
    public var rests: Bool { get { driver.rests } set { driver.rests = newValue } }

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
        driver.resize(size, in: bounds)
    }

    public func stop() { driver.stop() }

    deinit { driver.stop() }
}

/// When one screen refreshes.
final class RefreshClock: NSObject, @unchecked Sendable {
    private let lock = NSLock()
    private var last = (at: 0.0, period: 0.0)
    private var link: CADisplayLink?

    init(_ screen: NSScreen) {
        super.init()
        let l = screen.displayLink(target: self, selector: #selector(tick))
        let rate = Float(max(60, screen.maximumFramesPerSecond))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        link = l
    }

    var now: (at: CFTimeInterval, period: Double) { lock.withLock { last } }

    func start() {
        guard let link else { return }
        let thread = Thread {
            link.add(to: .current, forMode: .default)
            while RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 1)), self.lock.withLock({ self.link != nil }) {}
        }
        thread.name = "Horizon refresh"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Outside the lock, which `tick` takes.
    func stop() {
        let l = lock.withLock { () -> CADisplayLink? in defer { link = nil }; return link }
        l?.invalidate()
    }

    @objc private func tick(_ l: CADisplayLink) { lock.withLock { last = (l.timestamp, l.targetTimestamp - l.timestamp) } }
}

private final class Parts: @unchecked Sendable { var end = 0.0, busy = 0.0, wait = 0.0 }

private final class Driver: NSObject, GlassesOutput, CAMetalDisplayLinkDelegate, @unchecked Sendable {
    let metal = CAMetalLayer()
    var layer: CALayer { metal }
    var isOpaque: Bool { pacing.direct != .off }
    private var seams = SeamFinder()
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
    /// A window's first pictures can get lost. One that then never changes, such as black, would never be seen.
    private var wasSeen = false
    private var isResting = false
    private let wake = DispatchSemaphore(value: 0)
    private var lastPresented: CFTimeInterval = 0
    /// Direct output only: how long before a refresh its picture is begun.
    private var margin = 0.0
    /// How long after the refresh pictures appear.
    private var slip = 0.0
    private var adapts = true
    let pacing: Pacing
    private var lastMissed = false
    /// `Pacing.Direct.sync` only: a picture came late, so another waits behind it.
    private var backedUp = false
    /// Begun this much too late, a picture still makes its refresh more often than not; skipping it never does.
    private static let tolerance = 0.0025

    // Render thread only.
    private var last = LastFrame()

    private let refresh: RefreshClock?
    private let onShown: (@Sendable (simd_quatd, CFTimeInterval) -> Void)?

    init(compositor: Compositor, maximumRate: Float, background: MTLClearColor, screen: NSScreen?,
         onShown: (@Sendable (simd_quatd, CFTimeInterval) -> Void)?, provide: @escaping (CFTimeInterval) -> FrameInput) {
        refresh = screen.map(RefreshClock.init)
        pacing = screen == nil ? Pacing([:]) : .current
        self.onShown = onShown
        self.compositor = compositor
        self.maximumRate = maximumRate
        self.background = background
        self.provide = provide
        super.init()
        metal.device = compositor.device
        metal.pixelFormat = Compositor.pixelFormat
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.framebufferOnly = true
        metal.isOpaque = true
        metal.maximumDrawableCount = 3
        metal.displaySyncEnabled = screen == nil || pacing.direct == .sync
        // The screen's own colours: nothing left for macOS to convert.
        if pacing.direct != .off, let own = screen?.colorSpace?.cgColorSpace { metal.colorspace = own }
    }

    var statistics: FrameStatistics { lock.withLock { var s = stats; s.margin = margin * 1000; s.seams = seams; return s } }
    func resetStatistics() { lock.withLock { stats = FrameStatistics(); seams = SeamFinder(); lastPresented = 0 } }

    var rests: Bool {
        get { lock.withLock { isResting } }
        set {
            lock.withLock { isResting = newValue }
            if !newValue { wake.signal() }
        }
    }

    func resize(_ size: CGSize, in bounds: CGRect) {
        metal.drawableSize = size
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
            if let refresh = self.refresh { return self.runDirect(refresh) }
            let link = CAMetalDisplayLink(metalLayer: self.metal)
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
        wake.signal()
        if let loop { CFRunLoopStop(loop) }
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        _ = draw(on: { update.drawable }, for: update.targetPresentationTimestamp, period: max(update.targetPresentationTimestamp - update.targetTimestamp, 1.0 / 240))
    }

    /// One picture for each refresh, sent `margin` before it. With the layer's own synchronising off it goes out at once
    /// instead of waiting behind the last one, so the head is about 5 ms old when the picture appears, not 25 to 33.
    /// Sent well before the refresh it would tear across the picture; sent at the refresh, the seam falls at its edge.
    private func runDirect(_ refresh: RefreshClock) {
        refresh.start()
        defer { refresh.stop() }
        let fixed = ProcessInfo.processInfo.environment["HORIZON_MARGIN"].flatMap(Double.init).map { $0 / 1000 }
        lock.withLock { margin = fixed ?? 0.005; adapts = fixed == nil }
        let warmer = pacing.warm ? Warmer(device: compositor.device) : nil
        var last = 0.0, drawable: CAMetalDrawable?, realtimeFor = 0.0, drew = false, heldAt = 0.0
        func wait(until time: Double) {
            let spare = time - CACurrentMediaTime()
            guard spare > 0 else { return }
            if realtimeFor > 0 { Pacing.wait(until: time) } else { Thread.sleep(forTimeInterval: spare) }
        }
        while lock.withLock({ running }) {
            if rests {
                _ = wake.wait(timeout: .now() + 0.5)
                continue
            }
            autoreleasepool {
                let (at, period) = refresh.now, now = CACurrentMediaTime()
                // The screen is gone, asleep or changing.
                guard at > 0, now - at < 0.25, period > 0.002 else { drawable = nil; Thread.sleep(forTimeInterval: 0.02); return }
                if pacing.realtime, abs(period - realtimeFor) > 0.001, Pacing.makeRealtime(period: period) { realtimeFor = period }
                let (margin, slip) = lock.withLock { (self.margin, self.slip) }
                var next = at + ((now + margin - Self.tolerance - at) / period).rounded(.up) * period
                if next < last + period / 2 { next += period }
                last = next
                // Fetched early: this may wait for a picture to leave the screen.
                if drawable == nil {
                    let asked = CACurrentMediaTime()
                    drawable = metal.nextDrawable()
                    lock.withLock { stats.drawableWait.add((CACurrentMediaTime() - asked) * 1000) }
                }
                if drew, let warmer, next - margin - Warmer.lead > CACurrentMediaTime() {
                    wait(until: next - margin - Warmer.lead)
                    warmer.run()
                }
                wait(until: next - margin)
                lock.withLock { stats.tardy.add((CACurrentMediaTime() - next + margin) * 1000) }
                guard let d = drawable else { return }
                // One refresh without a new picture lets the late one through. Not again before that can have helped.
                if lock.withLock({ defer { backedUp = false }; return backedUp }), next - heldAt > 5 * period {
                    heldAt = next
                    lock.withLock { stats.held += 1 }
                    return
                }
                drew = draw(on: { d }, for: next + slip, refreshAt: next, period: period)
                if drew { drawable = nil }
            }
        }
    }

    /// False when nothing changed and nothing was drawn.
    private func draw(on target: () -> CAMetalDrawable, for expected: CFTimeInterval, refreshAt: CFTimeInterval? = nil, period: Double) -> Bool {
        let began = CACurrentMediaTime()
        let input = provide(expected)
        let version = compositor.version
        let forced = lock.withLock { () -> Bool in defer { forceDraw = false }; return forceDraw }
        guard last.isNew(input, version, forced: forced) else {
            lock.withLock { stats.skipped += 1; lastPresented = 0 }
            return false
        }

        guard let buffer = compositor.queue.makeCommandBuffer() else { return false }
        buffer.label = "Horizon frame"
        let drawable = target()
        compositor.encode(into: drawable.texture, buffer: buffer, panels: input.panels, head: input.rows?.first ?? input.head,
                          optics: input.optics, highlighted: input.highlighted, noteOpacity: input.noteOpacity, enhance: input.enhance,
                          scanOut: input.rows?.scan, comfort: input.comfort, background: background)
        let parts = Parts()
        buffer.addCompletedHandler { [weak self] b in
            self?.lock.withLock {
                self?.stats.gpu.add((b.gpuEndTime - b.gpuStartTime) * 1000)
                self?.stats.gpuWait.add((b.gpuStartTime - began) * 1000)
                parts.end = b.gpuEndTime
                parts.busy = b.gpuEndTime - b.gpuStartTime
                parts.wait = b.gpuStartTime - began
            }
        }
        buffer.addScheduledHandler { [weak self] _ in
            let t = CACurrentMediaTime()
            self?.lock.withLock { self?.stats.handed.add((t - began) * 1000) }
        }
        let head = input.head
        drawable.addPresentedHandler { [weak self] d in
            guard let self else { return }
            let t = d.presentedTime
            guard t > 0 else {
                if self.onShown != nil { self.lock.withLock { if !self.wasSeen { self.forceDraw = true } } }
                return
            }
            self.lock.withLock {
                self.wasSeen = true
                let missed = t - expected > period / 2
                if missed { self.stats.missed += 1; if self.lastMissed { self.stats.missedAgain += 1 } }
                self.lastMissed = missed
                if let refreshAt {
                    let off = t - refreshAt
                    self.stats.slip.add(off * 1000)
                    self.seams.appeared(head, at: t, refresh: refreshAt, period: period)
                    let near = abs(off) < period / 2
                    if self.pacing.direct == .sync, !near, off > 0 { self.backedUp = true }
                    if self.adapts, near || self.pacing.waitsForRefresh { self.margin = self.pacing.adapted(self.margin, off: off, period: period) }
                    if near {
                        // The middle one, not the mean: a few very late ones must not spoil the aim of all others.
                        self.slip += off > self.slip ? 5e-5 : -5e-5
                    }
                }
                self.stats.poseToGlass.add((t - began) * 1000)
                if parts.end > 0 {
                    self.stats.flip.add((t - parts.end) * 1000)
                    // What held up the slow ones.
                    if let refreshAt, t - refreshAt > 0.002 { self.stats.slow.append(SIMD3(parts.wait, parts.busy, t - parts.end) * 1000) }
                }
                if self.lastPresented > 0 {
                    let gap = t - self.lastPresented
                    self.stats.interval.add(gap * 1000)
                    if gap > max(period, 1 / Double(self.maximumRate)) * 1.5 { self.stats.late += 1 }
                }
                self.lastPresented = t
            }
            self.onShown?(head, t)
        }
        if pacing.timed, let refreshAt { buffer.present(drawable, atTime: refreshAt) } else { buffer.present(drawable) }
        buffer.commit()
        let cpu = (CACurrentMediaTime() - began) * 1000
        lock.withLock {
            stats.cpu.add(cpu)
            stats.drawn += 1
        }
        return true
    }
}
