import Foundation

/// Decides how often each monitor needs new pixels. Raising is immediate; lowering waits,
/// so looking back after a glance finds the monitor still at full rate.
public struct CapturePolicy: Sendable {
    public var visibleRate = 60
    public var nearRate = 10
    public var hiddenRate = 1
    public var lowerAfter: TimeInterval = 3.0
    private var current: [Int: Visibility] = [:]
    private var lowerSince: [Int: TimeInterval] = [:]

    public init() {}

    public func rate(for v: Visibility) -> Int {
        switch v {
        case .visible: visibleRate
        case .near: nearRate
        case .hidden: hiddenRate
        case .asleep: 0
        }
    }

    /// The rates themselves changed, so say all of them again.
    public mutating func forgetAll() { current = [:]; lowerSince = [:] }

    /// The monitor's stream is new, so say its rate again.
    public mutating func forget(_ slot: Int) {
        current[slot] = nil
        lowerSince[slot] = nil
    }

    /// Returns only the slots whose rate changes.
    public mutating func update(_ wanted: [Int: Visibility], at time: TimeInterval) -> [Int: Int] {
        var changes: [Int: Int] = [:]
        for (slot, target) in wanted {
            guard let now = current[slot] else {
                current[slot] = target
                changes[slot] = rate(for: target)
                continue
            }
            if target > now {
                current[slot] = target
                lowerSince[slot] = nil
                changes[slot] = rate(for: target)
            } else if target < now {
                let since = lowerSince[slot] ?? time
                lowerSince[slot] = since
                if target == .asleep || time - since >= lowerAfter {
                    current[slot] = target
                    lowerSince[slot] = nil
                    changes[slot] = rate(for: target)
                }
            } else {
                lowerSince[slot] = nil
            }
        }
        for slot in current.keys where wanted[slot] == nil {
            current[slot] = nil
            lowerSince[slot] = nil
        }
        return changes
    }
}
