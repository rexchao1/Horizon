import Foundation

/// When to ask again. Steady while healthy, backing off with jitter while not.
public struct ReconnectPolicy: Sendable {
    public var steady: TimeInterval
    public var ceiling: TimeInterval
    public private(set) var failures = 0

    public init(steady: TimeInterval = 15, ceiling: TimeInterval = 300) { self.steady = steady; self.ceiling = ceiling }

    public mutating func succeeded() -> TimeInterval { failures = 0; return steady }

    /// `nil` means stop: retrying cannot help until the user signs in.
    public mutating func failed(_ error: any Error, jitter: Double = .random(in: 0...1)) -> TimeInterval? {
        if case MCPError.signInNeeded = error { return nil }
        failures += 1
        let base = min(ceiling, 2 * pow(2, Double(min(failures, 10) - 1)))
        let delay = base * (0.5 + 0.5 * jitter)
        if case MCPError.busy(let wait?) = error { return max(delay, min(wait, 3600)) }
        return delay
    }

    /// The network came back or the Mac woke, so try straight away.
    public mutating func reset() { failures = 0 }
}
