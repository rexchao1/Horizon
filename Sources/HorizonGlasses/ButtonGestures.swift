import Foundation

/// The numbers are the glasses' own, seen on the One Pro. That the 1S uses the same ones is a hypothesis.
public enum GlassesButton: Int, CaseIterable, Sendable {
    case bottom = 1, frontRocker = 2, backRocker = 3, top = 4
}

public struct ButtonGesture: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case short, long, double }
    public var button: GlassesButton
    public var kind: Kind

    public init(_ button: GlassesButton, _ kind: Kind) {
        self.button = button
        self.kind = kind
    }
}

/// Turns presses and releases into gestures. Pure: the caller supplies the time and calls `tick` at `deadline`.
public struct ButtonGestures: Sendable {
    public static let longPress: TimeInterval = 0.6
    /// From the first release to the second press.
    public static let doubleGap: TimeInterval = 0.3

    /// Only these buttons wait to see if a second press comes, so a single press on any other is instant.
    public var doubleButtons: Set<GlassesButton> = []

    private enum Phase {
        case held(since: TimeInterval)
        /// The gesture was already reported; the release means nothing.
        case spent
        case releasedOnce(at: TimeInterval)
    }
    private var phases: [GlassesButton: Phase] = [:]

    public init() {}

    public mutating func reset() { phases = [:] }

    public mutating func handle(_ button: GlassesButton, down: Bool, at time: TimeInterval) -> [ButtonGesture] {
        var out = tick(time)
        switch (phases[button], down) {
        case (nil, true):
            phases[button] = .held(since: time)
        case (.releasedOnce, true):
            phases[button] = .spent
            out.append(.init(button, .double))
        case (.held, false):
            if doubleButtons.contains(button) {
                phases[button] = .releasedOnce(at: time)
            } else {
                phases[button] = nil
                out.append(.init(button, .short))
            }
        case (.spent, false):
            phases[button] = nil
        case (.held, true), (.spent, true), (nil, false), (.releasedOnce, false):
            break // A repeat, or the other half was before we listened.
        }
        return out
    }

    /// A long press is reported while the button is still held.
    public mutating func tick(_ time: TimeInterval) -> [ButtonGesture] {
        var out: [ButtonGesture] = []
        for button in GlassesButton.allCases {
            guard let due = due(button), time >= due else { continue }
            if case .held = phases[button] {
                phases[button] = .spent
                out.append(.init(button, .long))
            } else {
                phases[button] = nil
                out.append(.init(button, .short))
            }
        }
        return out
    }

    public var deadline: TimeInterval? { GlassesButton.allCases.compactMap(due).min() }

    private func due(_ button: GlassesButton) -> TimeInterval? {
        switch phases[button] {
        case .held(let since): since + Self.longPress
        case .releasedOnce(let at): at + Self.doubleGap
        case .spent, nil: nil
        }
    }
}
