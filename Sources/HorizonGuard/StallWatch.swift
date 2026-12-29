import Foundation

/// Asks the main thread four times a second whether it is there, writes down when it was not, and passes its answers on.
/// It ends nothing itself. Its own thread, because shared ones may all be waiting for macOS.
public final class StallWatch: @unchecked Sendable {
    /// Shorter ones are ordinary while displays change.
    static let worthNoting = 0.5
    private let lock = NSLock()
    private var asked: Double?, answered: Double?, isRunning = true
    private let onStuck: @Sendable () -> Void, onBack: @Sendable (Double) -> Void, onBeat: @Sendable () -> Void

    /// `onStuck` as soon as it is noticed, since it may never end; `onBack` with how long it was, in seconds; `onBeat` about once a second. On its own thread.
    public init(onStuck: @escaping @Sendable () -> Void, onBack: @escaping @Sendable (Double) -> Void, onBeat: @escaping @Sendable () -> Void = {}) {
        (self.onStuck, self.onBack, self.onBeat) = (onStuck, onBack, onBeat)
        let t = Thread { [weak self] in
            var isStuck = false, nextBeat = 0.0
            while let self, self.look(&isStuck, &nextBeat) { Thread.sleep(forTimeInterval: 0.25) }
        }
        t.name = "Horizon stall watch"
        t.qualityOfService = .userInitiated
        t.start()
    }
    public func stop() { lock.withLock { isRunning = false } }

    private func look(_ isStuck: inout Bool, _ nextBeat: inout Double) -> Bool {
        let now = upSeconds()
        let (runs, asked, answered) = lock.withLock { (isRunning, self.asked, self.answered) }
        guard runs else { return false }
        if let asked {
            if let answered {
                if answered - asked >= Self.worthNoting {
                    if !isStuck { onStuck() }
                    onBack(answered - asked)
                }
                isStuck = false
                if now >= nextBeat { nextBeat = now + 1; onBeat() }
            } else {
                if now - asked >= Self.worthNoting, !isStuck { isStuck = true; onStuck() }
                return true
            }
        }
        lock.withLock { (self.asked, self.answered) = (now, nil) }
        onMain { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.answered = upSeconds() }
        }
        return true
    }
}
