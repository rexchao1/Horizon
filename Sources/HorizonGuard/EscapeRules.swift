/// When the guardian ends a session, and how. Told everything, asks nothing, so that every path can be tested.
/// Times are in seconds the Mac was awake.
public struct EscapeRules: Sendable {
    public enum Reason: CaseIterable, Sendable {
        /// Horizon's main thread did not take up the request.
        case noAnswer
        /// It did, but did not finish.
        case tooSlow
        case pressedAgain
        /// Nobody pressed anything: Horizon has been stuck for long.
        case stuck
    }
    public enum Action: Equatable, Sendable { case ask, force(Reason) }

    /// Longer than macOS holds up the main thread while displays change.
    static let answer = 2.0
    /// An orderly stop takes one or two seconds; macOS has up to about five to take the monitors away.
    static let finish = 7.0
    /// A press by someone who sees that nothing happens, not one key pressed twice.
    static let impatience = 1.0
    /// Longer than `StuckWatch` in Horizon itself, which knows more and goes first.
    static let stuck = 25.0

    private var asked: Double?, heard: Double?
    private var lastTick: Double?, silence: Double?

    public init() {}

    public mutating func pressed(at now: Double) -> Action? {
        guard let asked else { asked = now; return .ask }
        return now - asked >= Self.impatience ? .force(.pressedAgain) : nil
    }

    /// Horizon's main thread has begun to stop.
    public mutating func stopping(at now: Double) { if heard == nil { heard = now } }

    /// Horizon's main thread is alive. Only from the first one on is it missed.
    public mutating func beat() { silence = 0 }

    /// A few times a second. `isHeld`: a debugger or a signal has stopped Horizon on purpose.
    public mutating func tick(at now: Double, isHeld: Bool = false) -> Action? {
        // Only time this process saw itself counts: after a pause of its own, whatever the cause, nothing is known about Horizon.
        let step = now - (lastTick ?? now)
        lastTick = now
        if isHeld || step > 1 { if silence != nil { silence = 0 } } else if let s = silence { silence = s + step }
        if let asked {
            if let heard { if now - max(asked, heard) >= Self.finish { return .force(.tooSlow) } }
            else if now - asked >= Self.answer { return .force(.noAnswer) }
        }
        if let silence, silence >= Self.stuck { return .force(.stuck) }
        return nil
    }
}
