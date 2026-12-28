import Foundation

/// Finds what the eye catches in a picture that should change calmly: something that goes and comes back at once (a blink),
/// or changes from one picture to the next instead of fading (a jump). Fed with the brightness, 0 to 1, of a grid of cells.
public struct BlinkFinder: Sendable {
    public struct Event: Equatable, Sendable {
        public var time: Double, blink: Bool, cells: Int
    }
    private var found: [Event] = []
    private var past: [(time: Double, cells: [Float])] = []
    private let isMoving: Bool
    /// How much each quarter of the picture changed from one picture to the next, and in how many cells.
    private var steps: [(time: Double, gap: Double, change: [Double], cells: Int)] = []
    /// A picture of the film can show what was there this long before its time, so the next may show that much more change than its own.
    static let lateness = 0.025

    /// `moving`: the picture as a whole slides, turns or fades to black, so each cell may come and go as things pass through it.
    /// Then only the pace tells: a cut, or one wrong picture, is more change at once than the movement around it makes in that time.
    public init(moving: Bool = false) { isMoving = moving }

    public var events: [Event] { isMoving ? cuts : found }

    public mutating func add(_ cells: [Float], at time: Double) {
        defer {
            past.append((time, cells))
            past.removeAll { time - $0.time > 0.5 }
        }
        guard let last = past.last, last.cells.count == cells.count else { past = []; return }
        // After a while without pictures the change still came within one.
        let dt = max(0.004, min(time - last.time, 0.05))
        let changes = zip(last.cells, cells).map { abs($0 - $1) }
        if isMoving {
            // The grid is 16 wide.
            var change = [0.0, 0, 0, 0]
            for (i, c) in changes.enumerated() { change[(i < cells.count / 2 ? 0 : 2) + (i % 16 < 8 ? 0 : 1)] += Double(c) * 4 / Double(cells.count) }
            steps.append((time, dt, change, changes.filter { $0 > 0.05 }.count))
            return
        }
        // A fade may use two or three refreshes when a picture of the film itself is missing; a jump shows more than that.
        let allowed = Float(max(0.12, dt * 6.5))
        let jumped = changes.filter { $0 > allowed }.count
        if jumped > 0 { found.append(Event(time: time, blink: false, cells: jumped)) }
        var blinked = 0
        for i in cells.indices {
            // As it was a moment ago, but away in between.
            if past.enumerated().contains(where: { k, a in abs(a.cells[i] - cells[i]) < 0.03 && past[k...].contains { abs($0.cells[i] - cells[i]) > 0.08 } }) { blinked += 1 }
        }
        if blinked > 0 { found.append(Event(time: time, blink: true, cells: blinked)) }
    }

    private var cuts: [Event] {
        steps.indices.compactMap { i in
            (0..<4).contains { isCut(i, $0) } ? Event(time: steps[i].time, blink: false, cells: steps[i].cells) : nil
        }
    }

    private func isCut(_ i: Int, _ q: Int) -> Bool {
        let s = steps[i], change = s.change[q]
        guard change > 0.0125 else { return false }
        /// How fast it changes on one side of this step. Without the largest one, which may be the way back from a wrong picture.
        func pace(_ near: some Collection<Int>) -> Double {
            // Near only: something may pass through a quarter in less than a tenth of a second, and rest before and after that.
            let some = near.filter { abs(steps[$0].time - s.time) < 0.06 }
            guard let largest = some.max(by: { steps[$0].change[q] < steps[$1].change[q] }), some.count > 1 else { return 0 }
            return some.filter { $0 != largest }.reduce(0) { $0 + steps[$1].change[q] } / some.reduce(0) { $0 + ($1 == largest ? 0 : steps[$1].gap) }
        }
        if change > 0.0125 + 1.8 * max(pace(0..<i), pace((i + 1)..<steps.count)) * (s.gap + Self.lateness) { return true }
        // A movement begins slowly. One whose first pictures were never seen begins in its middle, at its own pace.
        guard change > 0.03, !steps[..<i].contains(where: { s.time - $0.time < 0.08 && $0.change[q] > 0.004 }) else { return false }
        var whole = 0.0, last = s.time
        for t in steps[i...] where t.change[q] > 0.004 { if t.time - last > 0.08 { break }; whole += t.change[q]; last = t.time }
        return change > 0.16 * whole
    }
}
