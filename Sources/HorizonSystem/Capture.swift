import CoreMedia
import CoreVideo
import Foundation
import HorizonCore
import ScreenCaptureKit

public enum ScreenRecording {
    /// Checks without prompting.
    public static var isAllowed: Bool { Displays.standIn?.mayRecord ?? CGPreflightScreenCaptureAccess() }
    /// Shows macOS's own prompt. Only ever called from a button the user presses.
    @discardableResult public static func request() -> Bool { CGRequestScreenCaptureAccess() }
}

/// One stream per virtual monitor, because a ScreenCaptureKit display filter covers exactly
/// one display. Streams deliver only changed frames, and slow down when out of view.
public final class MonitorCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public struct Statistics: Sendable {
        public var frames = 0
        public var idle = 0
        /// Display time stamped by macOS to arrival here.
        public var delay = Timings()
        public var interval = Timings()
        /// Between the times macOS stamped on the frames. Long here means the frame was never made or was
        /// dropped by macOS; long only in `interval` means it was made in time and reached us late.
        public var shownInterval = Timings()
        /// Time spent in this callback, which holds up the next frame.
        public var handling = Timings()
    }

    public let slot: Int
    private var stream: SCStream?
    private var standIn: (() -> Void)?
    private let queue: DispatchQueue
    /// With when macOS showed it.
    private let onFrame: @Sendable (Int, CVPixelBuffer, Double) -> Void
    private let onStop: @Sendable (Int, Error) -> Void
    private let lock = NSLock()
    private var stats = Statistics()
    private var lastArrival: Double = 0
    private var lastShown: Double = 0
    private var stopping = false
    private var ended = false
    private struct Wanted: Equatable { var wide, high, rate: Int }
    private var wanted: Wanted
    private var isUpdating = false

    public init(slot: Int, pixels: (Int, Int), onFrame: @escaping @Sendable (Int, CVPixelBuffer, Double) -> Void, onStop: @escaping @Sendable (Int, Error) -> Void = { _, _ in }) {
        self.slot = slot
        self.onFrame = onFrame
        self.onStop = onStop
        wanted = Wanted(wide: pixels.0, high: pixels.1, rate: 60)
        queue = DispatchQueue(label: "Horizon capture \(slot + 1)", qos: .userInteractive)
    }

    public var statistics: Statistics { lock.withLock { stats } }
    public func resetStatistics() { lock.withLock { stats = Statistics(); lastArrival = 0 } }

    /// macOS ended the stream by itself. It cannot be used again.
    public var hasEnded: Bool { lock.withLock { ended } }

    private static func configuration(_ w: Wanted) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = w.wide
        c.height = w.high
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.colorSpaceName = CGColorSpace.sRGB
        // Zero means the display's own rate, which is 60. Asking for exactly 1/60 can drop a frame that comes slightly early.
        c.minimumFrameInterval = w.rate >= 60 ? .zero : w.rate <= 0 ? CMTime(value: 10, timescale: 1) : CMTime(value: 1, timescale: CMTimeScale(w.rate))
        // The compositor holds the picture on show instead of copying it, which leaves macOS three to work with.
        c.queueDepth = 4
        c.showsCursor = true
        c.capturesAudio = false
        return c
    }

    public func start(displayID: CGDirectDisplayID, content: Recordable) async throws {
        guard content.displays.contains(displayID) else { throw SystemError("Screen recording cannot see monitor \(slot + 1).") }
        guard let display = content.found?.displays.first(where: { $0.displayID == displayID }) else { return try await startStandIn(displayID) }
        let now = lock.withLock { wanted }
        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: Self.configuration(now), delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        do {
            try await limited(5, "Screen recording") { [self] in
                try await stream.startCapture()
                // It started after everyone stopped waiting for it.
                if lock.withLock({ stopping }) { try? await stream.stopCapture() }
            }
        } catch {
            lock.withLock { stopping = true }
            throw error
        }
        lock.withLock { self.stream = stream }
        update(from: now)
    }

    private func startStandIn(_ id: CGDirectDisplayID) async throws {
        let end = try await Displays.standIn?.record(id, pixels: { [self] in lock.withLock { (wanted.wide, wanted.high) } }, onFrame: { [self] b in
            guard !lock.withLock({ stats.frames += stopping ? 0 : 1; return stopping }) else { return }
            onFrame(slot, b, CACurrentMediaTime())
        }, onEnd: { [self] in lock.withLock { ended = true } })
        if lock.withLock({ if !stopping { standIn = end }; return stopping }) { end?() }
    }

    /// Pictures a second. 0 is as good as none: one in ten seconds, because starting a stream again takes much longer than speeding it up.
    public func setRate(_ rate: Int) { change { $0.rate = rate } }
    /// After the monitor's resolution changed.
    public func setPixels(_ pixels: (Int, Int)) { change { $0.wide = pixels.0; $0.high = pixels.1 } }

    private func change(_ edit: (inout Wanted) -> Void) {
        let old = lock.withLock { () -> Wanted in defer { edit(&wanted) }; return wanted }
        update(from: old)
    }

    /// One update at a time, always ending at the latest wish; a refused one is tried again.
    private func update(from applied: Wanted) {
        let stream = lock.withLock { () -> SCStream? in
            guard let stream = self.stream, !isUpdating, wanted != applied else { return nil }
            isUpdating = true
            return stream
        }
        guard let stream else { return }
        Task.detached { [self] in
            var applied = applied
            while true {
                let next = lock.withLock { () -> Wanted? in
                    if wanted == applied || stopping || ended { isUpdating = false; return nil }
                    return wanted
                }
                guard let next else { return }
                do {
                    try await limited(3, "Screen recording") { try await stream.updateConfiguration(Self.configuration(next)) }
                    applied = next
                } catch { try? await Task.sleep(for: .milliseconds(500)) }
            }
        }
    }

    /// No frame is handed on after this returns, even if macOS does not confirm the stop.
    public func stop() async {
        let old = lock.withLock { () -> SCStream? in
            stopping = true
            defer { stream = nil }
            return stream
        }
        standIn?()
        standIn = nil
        queue.sync {}
        if let old { try? await limited(3, "Screen recording") { try await old.stopCapture() } }
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid, !lock.withLock({ stopping }),
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, let status = SCFrameStatus(rawValue: raw) else { return }
        guard status == .complete, let buffer = sample.imageBuffer else {
            lock.withLock { stats.idle += 1 }
            return
        }
        let now = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        let shown = sample.presentationTimeStamp.seconds
        lock.withLock {
            stats.frames += 1
            stats.delay.add((now - shown) * 1000)
            if lastArrival > 0 {
                stats.interval.add((now - lastArrival) * 1000)
                stats.shownInterval.add((shown - lastShown) * 1000)
            }
            lastArrival = now
            lastShown = shown
        }
        onFrame(slot, buffer, shown)
        let done = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        lock.withLock { stats.handling.add((done - now) * 1000) }
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        if !lock.withLock({ ended = true; return stopping }) { onStop(slot, error) }
    }
}

/// What macOS lets Horizon record.
public struct Recordable: @unchecked Sendable {
    public var displays: Set<CGDirectDisplayID>
    var found: SCShareableContent?
}

public enum SCShareable {
    public static func content() async throws -> Recordable {
        if let s = Displays.standIn { return try await limited(5, "Screen recording") { Recordable(displays: try await s.recordable()) } }
        let c = try await found()
        return Recordable(displays: Set(c.displays.map(\.displayID)), found: c)
    }
    private static func found() async throws -> SCShareableContent {
        try await limited(5, "Screen recording") { try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) }
    }
}
