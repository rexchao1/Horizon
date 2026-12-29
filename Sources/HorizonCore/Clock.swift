import Foundation

/// The time and every wait of the app go through here, so that a test can run hours of sessions in seconds: see docs/robot.md.
/// Without a stand-in, which only tests set, everything is macOS's own.
public protocol StandInClock: AnyObject {
    var now: Double { get }
    /// Once, on the main thread. What it returns takes it back.
    @discardableResult func after(_ seconds: Double, _ act: @escaping () -> Void) -> () -> Void
    /// A thread of its own that only runs while nothing else does, and gives way in `wait`.
    func thread(_ body: @escaping () -> Void)
    /// Like `poll`, on such a thread.
    func wait(_ fds: [Int32], timeout: Double) -> [Bool]
    /// On the main thread: lets those threads go on until `done`.
    func hold(_ seconds: Double, until done: () -> Bool)
}

public enum Clock {
    nonisolated(unsafe) public static var standIn: StandInClock?

    public static func sleep(for d: Duration) async throws {
        guard let c = standIn else { return try await Task.sleep(for: d, tolerance: nil, clock: .continuous) }
        try Task.checkCancellation()
        let box = Box()
        await withTaskCancellationHandler {
            await withCheckedContinuation { k in
                box.resume = { k.resume() }
                box.cancel = c.after(Double(d.components.seconds) + Double(d.components.attoseconds) * 1e-18) { box.finish() }
                if Task.isCancelled { box.finish() }
            }
        } onCancel: { box.finish() }
        try Task.checkCancellation()
    }
    /// Only used where all runs on the main thread.
    private final class Box: @unchecked Sendable {
        var resume: (() -> Void)?, cancel: (() -> Void)?
        func finish() { cancel?(); cancel = nil; let r = resume; resume = nil; r?() }
    }

    public static func after(_ seconds: Double, _ act: @escaping @Sendable () -> Void) {
        if let c = standIn { c.after(seconds, act) } else { DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: act) }
    }

}

/// So every `Task.sleep(for:)` of the app does, as it is always written.
extension Task where Success == Never, Failure == Never {
    public static func sleep(for d: Duration) async throws { try await Clock.sleep(for: d) }
}

/// A timer on the main thread that also runs while a menu is open or something is dragged.
@MainActor
public final class Ticker {
    private var timer: Timer?, cancel: (() -> Void)?

    public init(every seconds: Double, tolerance: Double, _ act: @escaping @MainActor () -> Void) {
        if Clock.standIn != nil { again(seconds, act); return }
        let t = Timer(timeInterval: seconds, repeats: true) { _ in MainActor.assumeIsolated { act() } }
        t.tolerance = tolerance
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    private func again(_ seconds: Double, _ act: @escaping @MainActor () -> Void) {
        cancel = Clock.standIn?.after(seconds) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.cancel != nil else { return }
                self.again(seconds, act)
                act()
            }
        }
    }
    public func invalidate() { timer?.invalidate(); timer = nil; cancel?(); cancel = nil }
}
