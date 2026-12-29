/// What to do about the monitors macOS has, compared with those wanted. By slot.
public enum MonitorStep: Equatable, Sendable {
    case none
    /// Made, but macOS keeps them off, for instance until its question "mirror or extend?" is answered on the Mac's screen.
    case wait(Set<Int>)
    /// macOS has turned on some that were waited for.
    case adopt
    /// Remove these, then make what is missing.
    case change(remove: Set<Int>)

    /// `made`: all that Horizon asked for and still holds. `listed`: those already in use. `online`: those macOS shows by now.
    /// `refused`: what macOS would not make, so that it is not asked again and again.
    public static func next<Shape: Equatable>(wanted: [Int: Shape], made: [Int: Shape], listed: Set<Int>, online: Set<Int>, refused: [Int: Shape]? = nil) -> MonitorStep {
        if made != wanted, wanted != refused { return .change(remove: Set(made.filter { wanted[$0.key] != $0.value }.keys)) }
        let missing = Set(made.keys).subtracting(listed)
        return missing.isEmpty ? .none : missing.isDisjoint(with: online) ? .wait(missing) : .adopt
    }
}

/// Apps that ended up on the glasses' own display, where Horizon's picture covers them: thrown there in Mission Control, or put there by macOS.
public struct Strays: Sendable {
    public enum Action: Equatable, Sendable { case bringBack, tell([String]), clear }
    private var last: [String] = [], tries = 0, told: [String] = []
    public init() {}

    /// Every few seconds. Nothing is touched before it was seen twice, nor while something is being dragged.
    public mutating func look(_ apps: [String], canMove: Bool, isDragging: Bool) -> Action? {
        guard !isDragging else { last = []; return nil }
        defer { last = apps }
        guard !apps.isEmpty else {
            tries = 0
            guard !told.isEmpty else { return nil }
            told = []
            return .clear
        }
        guard apps == last else { return nil }
        if canMove, tries < 2 { tries += 1; return .bringBack }
        guard told != apps else { return nil }
        told = apps
        return .tell(apps)
    }
}
