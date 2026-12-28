import Foundation

/// The order things are set up, and therefore the reverse order they are taken down.
/// Every step is undone by the process ending; nothing here is written to macOS permanently.
public enum SessionStep: Int, CaseIterable, Sendable {
    case virtualDisplays, arrangement, capture, tracking, presentation
}

public enum SessionPhase: Equatable, Sendable {
    case idle
    case starting(SessionStep)
    case running
    /// The glasses went away. Virtual displays stay until the deadline so windows do not scatter.
    case waitingForGlasses(until: TimeInterval)
    case stopping
    case failed(String)
}

/// Decides; the app acts. Kept free of AppKit so every path can be tested.
public struct SessionModel: Sendable {
    public enum Event: Equatable, Sendable {
        case start(needsGlasses: Bool)
        case finished(SessionStep)
        case failed(SessionStep, String)
        case glassesLost(at: TimeInterval)
        case glassesReturned
        case tick(TimeInterval)
        case stop
        case stopped
    }

    public enum Action: Equatable, Sendable {
        case perform(SessionStep)
        case undo([SessionStep])
        case suspendOutput
        case resumeOutput
    }

    public private(set) var phase: SessionPhase = .idle
    public private(set) var completed: [SessionStep] = []
    public private(set) var needsGlasses = false
    public static let grace: TimeInterval = 30
    private var failure: String?

    public init() {}

    public var isActive: Bool {
        switch phase {
        case .idle, .failed: false
        default: true
        }
    }

    public mutating func handle(_ event: Event) -> [Action] {
        switch (phase, event) {
        case (.idle, .start(let needs)), (.failed, .start(let needs)):
            needsGlasses = needs
            failure = nil
            completed = []
            phase = .starting(.virtualDisplays)
            return [.perform(.virtualDisplays)]

        case (.starting(let step), .finished(let done)) where step == done:
            completed.append(done)
            guard let next = SessionStep(rawValue: done.rawValue + 1) else {
                phase = .running
                return []
            }
            phase = .starting(next)
            return [.perform(next)]

        case (.starting(let step), .failed(let failed, let message)) where step == failed:
            failure = message
            phase = .stopping
            // The failed step may have done part of its work, so it is undone too.
            return [.undo([failed] + completed.reversed())]

        case (.running, .glassesLost(let now)) where needsGlasses:
            phase = .waitingForGlasses(until: now + Self.grace)
            return [.suspendOutput]

        case (.starting(let step), .glassesLost) where needsGlasses:
            failure = "The glasses were unplugged while starting."
            phase = .stopping
            return [.undo([step] + completed.reversed())]

        case (.waitingForGlasses, .glassesReturned):
            phase = .running
            return [.resumeOutput]

        case (.waitingForGlasses(let deadline), .tick(let now)) where now >= deadline:
            phase = .stopping
            return [.undo(completed.reversed())]

        case (.starting(let step), .stop):
            phase = .stopping
            return [.undo([step] + completed.reversed())]

        case (.running, .stop), (.waitingForGlasses, .stop):
            phase = .stopping
            return [.undo(completed.reversed())]

        case (.stopping, .stopped):
            completed = []
            phase = failure.map { .failed($0) } ?? .idle
            return []

        default:
            return []
        }
    }
}

/// Rolling timings. Fixed size, so measuring costs nothing noticeable.
public struct Timings: Sendable {
    private var values: [Double] = []
    private var next = 0
    private let capacity: Int
    public private(set) var total = 0

    public init(capacity: Int = 600) { self.capacity = capacity }

    public mutating func add(_ v: Double) {
        total += 1
        if values.count < capacity { values.append(v) } else {
            values[next] = v
            next = (next + 1) % capacity
        }
    }

    public var count: Int { values.count }
    public var mean: Double { values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count) }
    public func percentile(_ p: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
    }
}
