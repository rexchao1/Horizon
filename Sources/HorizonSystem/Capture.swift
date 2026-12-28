import CoreMedia
import CoreVideo
import Foundation
import HorizonCore
import ScreenCaptureKit

public enum ScreenRecording {
    /// Checks without prompting.
    public static var isAllowed: Bool { CGPreflightScreenCaptureAccess() }
    /// Shows macOS's own prompt. Only ever called from a button the user presses.
    @discardableResult public static func request() -> Bool { CGRequestScreenCaptureAccess() }
}

/// Control methods are called from one task at a time; frames arrive on the capture's own queue.
///
/// One stream per virtual monitor, because a ScreenCaptureKit display filter covers exactly
/// one display. Streams deliver only changed frames, and slow down when out of view.
public final class MonitorCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public struct Statistics: Sendable {
        public var frames = 0
        public var idle = 0
        /// Display time stamped by macOS to arrival here.
        public var delay = Timings()
        public var interval = Timings()
    }

    public let slot: Int
    private var stream: SCStream?
    private let queue: DispatchQueue
    private let onFrame: @Sendable (Int, CVPixelBuffer) -> Void
    private let onStop: @Sendable (Int, Error) -> Void
    private let lock = NSLock()
    private var stats = Statistics()
    private var lastArrival: Double = 0
    private var stopping = false
    private var pixels: (Int, Int)
    private var rate = 60

    public init(slot: Int, pixels: (Int, Int), onFrame: @escaping @Sendable (Int, CVPixelBuffer) -> Void, onStop: @escaping @Sendable (Int, Error) -> Void) {
        self.slot = slot
        self.onFrame = onFrame
        self.onStop = onStop
        self.pixels = pixels
        queue = DispatchQueue(label: "Horizon capture \(slot + 1)", qos: .userInteractive)
    }

    public var statistics: Statistics { lock.withLock { stats } }
    public func resetStatistics() { lock.withLock { stats = Statistics(); lastArrival = 0 } }

    private func configuration() -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = pixels.0
        c.height = pixels.1
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.colorSpaceName = CGColorSpace.sRGB
        c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(rate))
        c.queueDepth = 4
        c.showsCursor = true
        c.capturesAudio = false
        return c
    }

    public func start(displayID: CGDirectDisplayID, content: SCShareableContent) async throws {
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw SystemError("Screen recording cannot see monitor \(slot + 1).")
        }
        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: configuration(), delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    public func setRate(_ rate: Int) async throws {
        self.rate = rate
        try await stream?.updateConfiguration(configuration())
    }

    /// After the monitor's resolution changed.
    public func setPixels(_ pixels: (Int, Int)) async throws {
        self.pixels = pixels
        try await stream?.updateConfiguration(configuration())
    }

    public func stop() async {
        lock.withLock { stopping = true }
        try? await stream?.stopCapture()
        stream = nil
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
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
            if lastArrival > 0 { stats.interval.add((now - lastArrival) * 1000) }
            lastArrival = now
        }
        onFrame(slot, buffer)
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        if !lock.withLock({ stopping }) { onStop(slot, error) }
    }
}

public enum SCShareable {
    public static func content() async throws -> SCShareableContent {
        try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    }
}
