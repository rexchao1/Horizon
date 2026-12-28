import Foundation
import simd

public enum HeadGesture: Equatable, Sendable {
    /// Yes.
    case doubleNod
    /// No.
    case doubleShake
}

/// Finds a double nod or a double shake in head angular velocity (+x right, +y up, −z forward).
///
/// A swing is one stretch of turning in one direction about one axis. A gesture is four swings in
/// alternating directions (two full cycles), back to back, inside `window`. Anything that is not a
/// clean swing breaks the run, because a missed gesture costs a retry and a false "yes" does not.
public struct HeadGestures: Sendable {
    /// Set only while something is waiting for an answer. Changing it forgets all motion so far.
    public var isArmed = false {
        didSet { if isArmed != oldValue { reset() } }
    }

    /// rad/s. A swing starts and ends here.
    static let edge = 0.4
    /// rad/s. Walking bob stays well under this.
    static let minPeak = 1.0
    /// Radians turned in one swing: about 3 to 34 degrees. Wider is looking somewhere.
    static let swingAngle = 0.05...0.6
    static let swingDuration = 0.05...0.45
    /// How far the gesture axis must outweigh the other two together.
    static let dominance = 2.0
    /// Longest pause between swings.
    static let maxPause = 0.15
    static let window = 1.2
    static let refractory = 1.5
    static let swingsNeeded = 4

    private struct Swing: Sendable {
        var sign: Double
        var start: Double
        var end: Double
        var peak = 0.0
        var onAxis = 0.0
        var offAxis = 0.0
    }

    private struct Axis: Sendable {
        var current: Swing?
        var run: [Swing] = []

        /// True when this sample completes a gesture.
        mutating func add(time: Double, dt: Double, on: Double, off: Double) -> Bool {
            var complete = false
            if let swing = current, abs(on) < HeadGestures.edge || (on > 0) != (swing.sign > 0) {
                current = nil
                complete = finish(swing)
            }
            guard abs(on) >= HeadGestures.edge else { return complete }
            var swing = current ?? Swing(sign: on > 0 ? 1 : -1, start: time - dt, end: time)
            swing.end = time
            swing.peak = max(swing.peak, abs(on))
            swing.onAxis += abs(on) * dt
            swing.offAxis += off * dt
            current = swing
            return complete
        }

        private mutating func finish(_ swing: Swing) -> Bool {
            guard swing.peak >= HeadGestures.minPeak,
                  HeadGestures.swingAngle.contains(swing.onAxis),
                  HeadGestures.swingDuration.contains(swing.end - swing.start),
                  swing.onAxis >= HeadGestures.dominance * swing.offAxis
            else {
                run = []
                return false
            }
            if let last = run.last, last.sign == swing.sign || swing.start - last.end > HeadGestures.maxPause {
                run = []
            }
            run.append(swing)
            // Drop the oldest until what is left fits, so a slow start does not spoil a good finish.
            while let first = run.first, swing.end - first.start > HeadGestures.window { run.removeFirst() }
            return run.count >= HeadGestures.swingsNeeded
        }
    }

    private var pitch = Axis()
    private var yaw = Axis()
    private var lastTime: Double?
    private var quietUntil = -Double.infinity

    public init() {}

    /// `time` in seconds on any steady clock, `angularVelocity` in rad/s.
    public mutating func add(time: TimeInterval, angularVelocity w: SIMD3<Double>) -> HeadGesture? {
        guard isArmed else { return nil }
        defer { lastTime = time }
        guard let last = lastTime else { return nil }
        let dt = time - last
        // A gap or a clock that went backwards: what came before is not the same movement.
        guard dt > 0, dt < 0.1 else {
            clearSwings()
            // A restarted clock must not leave the refractory period stuck in the future.
            if dt <= 0 { quietUntil = -.infinity }
            return nil
        }
        guard time >= quietUntil else { return nil }

        let nod = pitch.add(time: time, dt: dt, on: w.x, off: hypot(w.y, w.z))
        let shake = yaw.add(time: time, dt: dt, on: w.y, off: hypot(w.x, w.z))
        guard nod || shake else { return nil }
        clearSwings()
        quietUntil = time + Self.refractory
        return nod ? .doubleNod : .doubleShake
    }

    private mutating func clearSwings() {
        pitch = Axis()
        yaw = Axis()
    }

    private mutating func reset() {
        clearSwings()
        lastTime = nil
        quietUntil = -.infinity
    }
}
