/// Who keeps the picture still. Decided from what comes from the glasses, never asked.
public struct Holding: Equatable, Sendable {
    /// The head's motion drives the view.
    public var usesMotion: Bool
    /// Horizon draws all monitors around the wearer; otherwise the glasses' own chip holds what fits into their picture.
    public var isAround: Bool

    /// `motionAge`: seconds since the last reading, nil before the first. A short gap changes nothing, and motion that comes back must be fresh.
    /// `chipHolds`: Anchor or Ultrawide is on in the glasses, so drawing with the head as well would move everything twice.
    public init(motionAge: Double?, usedMotion: Bool, chipHolds: Bool, wantsAround: Bool = true) {
        usesMotion = motionAge.map { $0 < (usedMotion ? 1.5 : 0.3) } ?? false
        isAround = usesMotion && !chipHolds && wantsAround
    }
}
