/// When macOS's display service stops, the app's main thread can wait for it without end, as seen on 28 December 2026: the monitors are gone,
/// Stop does nothing, and the glasses keep the settings Horizon only borrowed. Ending the process puts all of that right.
/// Counts its own calls instead of the time, so that a Mac that slept or a debugger does not look like a stuck thread.
public struct StuckWatch: Sendable {
    public static let interval = 0.5
    /// Without an answer for this long, and the monitors gone.
    static let whenGone = 4.0
    /// Whatever else is true: nobody can stop the session any more.
    static let always = 20.0
    private var silent = 0

    public init() {}

    /// Every `interval` seconds. `areMonitorsGone` is asked only when needed.
    public mutating func shouldEnd(answered: Bool, areMonitorsGone: () -> Bool) -> Bool {
        silent = answered ? 0 : silent + 1
        let seconds = Double(silent) * Self.interval
        return seconds >= Self.always || (seconds >= Self.whenGone && areMonitorsGone())
    }
}
