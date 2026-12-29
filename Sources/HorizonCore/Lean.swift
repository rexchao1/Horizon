import Foundation

/// A monitor's top tipped away from the wearer or towards them, like a laptop's screen, about the level line through its middle. In degrees
/// from facing the wearer, which every monitor does by itself however high it hangs; above zero the top is further away.
/// The line it turns about stays, so what the wearer looks at neither moves nor changes size.
public enum Lean {
    /// Further, and text at the far edge gets too low and soft to read: at 20° a 13 point x of large text is 9.9 arc minutes high there and 83%
    /// as sharp as on a real monitor, at 30° 8.7 and 78%, and 9 is the least there should be (docs/comfort.md). `horizon-probe text --leaning`.
    public static let range = -20.0...20.0
    /// Below this nobody could tell it from facing the wearer, and it is drawn so.
    static let least = 0.01

    /// Turns a place on an upright monitor: how far above its middle, and how far beyond the plane of its middle.
    static func turned(high: Double, beyond: Double, by degrees: Double) -> (high: Double, beyond: Double) {
        let s = sin(degrees * .pi / 180), c = cos(degrees * .pi / 180)
        return (high * c - beyond * s, high * s + beyond * c)
    }
}

extension Placement {
    public var isLeaning: Bool { abs(lean) > Lean.least }
    /// Neither bent nor leaning.
    var isPlain: Bool { curve <= Curve.least && !isLeaning }

    /// A place on the monitor, this many metres along and above its middle, for someone who looks straight at that.
    func place(_ along: Double, _ high: Double) -> (aside: Double, high: Double, ahead: Double) {
        let p = Curve.place(along, distance: distance, curve: curve)
        guard isLeaning else { return (p.aside, high, p.ahead) }
        let t = Lean.turned(high: high, beyond: p.ahead - distance, by: lean)
        return (p.aside, t.high, distance + t.beyond)
    }

    /// Degrees from its middle up to its upper edge and down to its lower one. They differ when it leans: the nearer edge looks further off.
    public var heightInView: (up: Double, down: Double) {
        guard isLeaning else { return (apparentHeightDegrees / 2, apparentHeightDegrees / 2) }
        let top = place(0, height / 2), bottom = place(0, -height / 2)
        return (atan2(top.high, top.ahead) * 180 / .pi, -atan2(bottom.high, bottom.ahead) * 180 / .pi)
    }
}

extension MonitorLayout {
    /// Every monitor leaning this much.
    public func leaning(_ degrees: Double) -> MonitorLayout {
        var copy = self
        for i in placements.indices { copy.placements[i].lean = degrees }
        return copy
    }
}
