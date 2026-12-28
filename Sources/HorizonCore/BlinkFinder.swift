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
    /// How fast each quarter of the picture changed at each time, in brightness per second, and in how many cells.
    private var pace: [(time: Double, speed: [Double], leeway: Double, cells: Int)] = []

    /// `moving`: the picture as a whole slides, turns or fades to black, so each cell may come and go as things pass through it.
    /// Then only the pace tells, give or take the 25 ms by which a picture of the film may be late: a cut, or one wrong picture, changes several times as much as the pictures around it.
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
            var speed = [0.0, 0, 0, 0]
            for (i, c) in changes.enumerated() { speed[(i < cells.count / 2 ? 0 : 2) + (i % 16 < 8 ? 0 : 1)] += Double(c) * 4 / Double(cells.count) / dt }
            pace.append((time, speed, max(3, 1 + 0.025 / dt), changes.filter { $0 > 0.05 }.count))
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
        pace.enumerated().compactMap { i, p in
            // Pictures long before or after say nothing about the pace now: then nothing moved.
            let near = (max(0, i - 4)...min(pace.count - 1, i + 4)).filter { $0 != i }
            let isCut = p.speed.indices.contains { q in
                let around = near.map { abs(pace[$0].time - p.time) < 0.15 ? pace[$0].speed[q] : 0 }.sorted()
                return p.speed[q] > 1.5 + p.leeway * (around.isEmpty ? 0 : around[around.count / 2])
            }
            return isCut ? Event(time: p.time, blink: false, cells: p.cells) : nil
        }
    }
}
