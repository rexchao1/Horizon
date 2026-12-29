import CoreVideo
import Foundation
import HorizonRender
import QuartzCore

/// Between the streams and the compositor. A new monitor is shown only once it has sent a real picture, and while a monitor
/// changes its size the last picture stays until the first one of the new size is there.
final class PictureDesk: @unchecked Sendable {
    private struct Desk {
        var key: Int
        /// Nil while pictures go straight on.
        var waiting: Waiting?
    }
    private struct Waiting {
        var since: Double
        var size: (Int, Int)?
        var picture: CVPixelBuffer?
        /// Since when there has been something to see in it.
        var good: Double?
        /// Nothing has been shown for this monitor yet.
        var isNew: Bool
        /// Pictures count only after the monitor's `Marker` was seen in them and is gone again.
        var proof: Proof?
    }
    private enum Proof { case wanted(Marker.Colours), seen }
    private let lock = NSLock()
    private var desks: [Int: Desk] = [:]
    private let compositor: Compositor
    private let scene: SceneState

    init(compositor: Compositor, scene: SceneState) { (self.compositor, self.scene) = (compositor, scene) }

    func reset() { lock.withLock { desks = [:] } }
    func forget(_ slot: Int) { lock.withLock { desks[slot] = nil } }

    /// Taken away again before macOS had even made it.
    func forget(except slots: Set<Int>) { lock.withLock { desks = desks.filter { slots.contains($0.key) } } }

    var isWaiting: Bool { lock.withLock { desks.values.contains { $0.waiting != nil } } }
    /// For `Session.state`.
    var waits: String {
        lock.withLock {
            desks.sorted { $0.key < $1.key }.compactMap { slot, d in
                d.waiting.map { "\(slot + 1)\($0.isNew ? " new" : "") for \($0.size.map { "\($0.0)x\($0.1)" } ?? "a size")\($0.picture == nil ? "" : ", has a picture")\($0.proof == nil ? "" : ", asked")" }
            }.joined(separator: "; ")
        }
    }
    func brightness(of slot: Int) -> Double? { lock.withLock { desks[slot]?.key }.flatMap(compositor.brightness) }
    func isLive(_ slot: Int) -> Bool { lock.withLock { desks[slot].map { $0.waiting == nil } ?? false } }

    /// The next pictures belong to something else than the one on show.
    func hold(_ slot: Int, isNew: Bool = false) {
        lock.withLock {
            let old = desks[slot]
            // What was asked is still to be answered: macOS may change a monitor's size in the middle of that, and a wrong picture would stay for good.
            desks[slot] = Desk(key: old?.key ?? slot, waiting: Waiting(since: CACurrentMediaTime(), isNew: isNew, proof: old?.waiting?.proof))
        }
    }

    /// From now on its stream has to show this first.
    func ask(_ slot: Int, for colours: Marker.Colours, _ size: (Int, Int)) {
        lock.withLock {
            var desk = desks[slot] ?? Desk(key: slot)
            var w = desk.waiting ?? Waiting(since: CACurrentMediaTime(), isNew: false)
            (w.size, w.picture, w.good, w.proof) = (size, nil, nil, .wanted(colours))
            desk.waiting = w
            desks[slot] = desk
        }
    }
    /// Whether the marker was seen, and whether the pictures after it have come.
    func answer(_ slot: Int) -> (seen: Bool, clean: Bool) {
        lock.withLock {
            guard let w = desks[slot]?.waiting else { return (true, true) }
            return switch w.proof { case .wanted: (false, false); case .seen: (true, false); case nil: (true, true) }
        }
    }
    func stopAsking(_ slot: Int) { lock.withLock { desks[slot]?.waiting?.proof = nil } }

    /// How large its pictures are from now on.
    func expect(_ slot: Int, _ size: (Int, Int)) {
        lock.withLock {
            guard var w = desks[slot]?.waiting, w.size == nil || w.size! != size else { return }
            w.size = size
            if let p = w.picture, !Self.fits(p, size) { (w.picture, w.good) = (nil, nil) }
            desks[slot]!.waiting = w
        }
    }

    private static func fits(_ b: CVPixelBuffer, _ size: (Int, Int)) -> Bool { CVPixelBufferGetWidth(b) == size.0 && CVPixelBufferGetHeight(b) == size.1 }

    /// On the stream's own thread.
    func received(_ slot: Int, _ b: CVPixelBuffer) {
        let key = lock.withLock { () -> Int? in
            guard let desk = desks[slot] else { return nil }
            guard var w = desk.waiting else { return desk.key }
            guard let size = w.size else {
                // It may be the last one for a long time, since a still monitor sends none. `expect` tells whether it is of the right size.
                w.picture = b
                w.good = Self.isBlack(b) ? nil : CACurrentMediaTime()
                desks[slot]!.waiting = w
                return nil
            }
            guard Self.fits(b, size) else { return nil }
            if let proof = w.proof {
                switch proof {
                case .wanted(let colours):
                    if Marker.isIn(b, colours) { desks[slot]!.waiting!.proof = .seen }
                    return nil
                case .seen:
                    if Marker.isAny(in: b) { return nil }
                    w.proof = nil
                }
            }
            w.picture = b
            if w.good == nil, !Self.isBlack(b) { w.good = CACurrentMediaTime() }
            desks[slot]!.waiting = w
            return nil
        }
        if let key { compositor.update(slot: key, pixelBuffer: b) }
    }

    /// Often, on the main thread. `isBusy` while macOS rearranges displays: every picture may then stop for a moment, also in
    /// the middle of a fade, so new ones wait a little for that to be over.
    func tick(at now: Double, isBusy: Bool) {
        for key in scene.finishedPictures() { compositor.removePicture(slot: key) }
        lock.withLock {
            for (slot, desk) in desks {
                guard let w = desk.waiting else { continue }
                if w.size != nil, let p = w.picture, w.good.map({ now - $0 > (isBusy ? 1.5 : 0.05) }) ?? (now - w.since > 1) {
                    let key = scene.freePictureKey(slot)
                    // Uploaded before anyone is told, and before the stream may send its next one.
                    compositor.update(slot: key, pixelBuffer: p)
                    scene.show(picture: key, of: slot)
                    desks[slot] = Desk(key: key)
                } else if !w.isNew, now - w.since > 3 {
                    // Nothing came: whatever comes later is better than a picture that stands still.
                    desks[slot]!.waiting = nil
                    scene.show(picture: desk.key, of: slot)
                }
            }
        }
    }

    /// A monitor that was just made is black until macOS has drawn its desktop. Looks at 64 places only.
    private static func isBlack(_ b: CVPixelBuffer) -> Bool {
        guard CVPixelBufferLockBaseAddress(b, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(b)?.assumingMemoryBound(to: UInt8.self) else { return false }
        let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b)
        for i in 0..<64 {
            let p = base + (i / 8 * 2 + 1) * h / 16 * row + (i % 8 * 2 + 1) * w / 16 * 4
            if max(p[0], p[1], p[2]) > 6 { return false }
        }
        return true
    }
}
