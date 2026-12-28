import Foundation

/// Tells when the wearer looks past the monitors at the Mac's own screen, from the direction of the head alone. Pitch is true
/// to gravity, so it works from the first moment and does not drift.
public struct LookAway: Sendable {
    /// A monitor's middle and half its size, in degrees of the world.
    public typealias Monitor = (yaw: Double, pitch: Double, halfWidth: Double, halfHeight: Double)

    public private(set) var isAway = false
    /// Where the Mac's screen was found to be, as far as known. Only the pitch: it moves with the wearer's chair less than the yaw.
    public private(set) var macPitch: Double?
    /// Without knowing the Mac's place: this far below the lowest edge, where little of the monitor is left in view.
    static let usual = 9.0
    static let nearest = 5.0, furthest = 12.0
    /// Longer than a glance at the keyboard or the clock, which is to change nothing. With the pointer moving there it is no glance.
    static let dwell = 0.6, dwellWithPointer = 0.12
    private var since: TimeInterval?
    private var pointing: TimeInterval?
    /// While the glasses hold the picture nobody says where it is: where the head has rested, which rises quickly and sinks slowly.
    private var home: Double?
    private var last: TimeInterval?

    public init() {}

    /// The direction the wearer looks in when something is known to have their eyes on the Mac, such as pressing Start.
    public mutating func sawMac(pitch: Double) { macPitch = macPitch.map { $0 + (pitch - $0) * 0.3 } ?? pitch }

    /// `pitchSpeed` in degrees a second, up is positive. `monitors` is nil while the glasses hold the picture themselves.
    /// `usesMac` while the pointer moves on the Mac's own screen.
    public mutating func update(yaw: Double, pitch: Double, pitchSpeed: Double, monitors: [Monitor]?, usesMac: Bool, at time: TimeInterval) -> Bool {
        let step = last.map { min(max(time - $0, 0), 0.1) } ?? 0
        last = time
        let all: [Monitor]
        if let monitors { all = monitors; home = nil } else {
            var h = home ?? pitch
            if !isAway, abs(pitchSpeed) < 10 { h += (pitch - h) * (1 - exp(-step / (pitch > h ? 0.7 : 40))) }
            home = h
            all = [(yaw, h, 21, 13.6)]
        }
        // How far the middle of the view is outside the nearest monitor, and how far below the lowest one near it.
        // Only monitors the wearer might be turning between count for "below".
        var nearest = Double.infinity, below = Double.infinity, belowAny = Double.infinity
        for m in all {
            let turn = abs(Angles.wrap(yaw - m.yaw)), under = m.pitch - m.halfHeight - pitch, over = pitch - m.pitch - m.halfHeight
            nearest = min(nearest, hypot(max(0, turn - m.halfWidth), max(0, max(under, over))))
            belowAny = min(belowAny, under)
            if turn < m.halfWidth + 25 { below = min(below, under) }
        }
        if below == .infinity { below = belowAny }
        guard below < .infinity else { isAway = false; return false }
        let lowest = below + pitch
        // Half way to the Mac when that is known, so that a Mac close under the monitors is found too.
        // One that would be behind the monitors tells nothing: Start was pressed without looking.
        let needed = macPitch.flatMap { lowest - $0 < 6 ? nil : min(max((lowest - $0) / 2, Self.nearest), Self.furthest) } ?? Self.usual

        if isAway {
            // Looks where the head will be in a moment: the monitors are to be there when the eyes are.
            let ahead = max(0, pitchSpeed) * 0.08
            if min(nearest, below) - ahead < needed - 3 { isAway = false; since = nil }
        } else if below > needed, nearest > needed, abs(pitchSpeed) < 60 {
            if let since { isAway = time - since >= (usesMac ? Self.dwellWithPointer : Self.dwell) } else { since = time }
        } else { since = nil }

        // Someone who moves the pointer there with a still head, looking below the monitors, looks at it.
        if usesMac, abs(pitchSpeed) < 8, below > 3, nearest > 3 {
            if let p = pointing { if time - p > 0.4 { sawMac(pitch: pitch); pointing = time } } else { pointing = time }
        } else { pointing = nil }
        return isAway
    }
}
