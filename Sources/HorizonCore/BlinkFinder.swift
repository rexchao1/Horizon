import Foundation

/// Finds what the eye catches in a picture that should change calmly: something that goes and comes back at once (a blink),
/// or changes from one picture to the next instead of fading (a jump). Fed with the brightness, 0 to 1, of a grid of cells.
public struct BlinkFinder: Sendable {
    public struct Event: Equatable, Sendable {
        public var time: Double, blink: Bool, cells: Int
    }
    public private(set) var events: [Event] = []
    private var past: [(time: Double, cells: [Float])] = []

    public init() {}

    public mutating func add(_ cells: [Float], at time: Double) {
        defer {
            past.append((time, cells))
            past.removeAll { time - $0.time > 0.5 }
        }
        guard let last = past.last, last.cells.count == cells.count else { past = []; return }
        // A fade may use two or three refreshes when a picture of the film itself is missing; a jump shows more than that.
        let allowed = Float(max(0.12, min(time - last.time, 0.05) * 6.5))
        let jumped = zip(last.cells, cells).filter { abs($0 - $1) > allowed }.count
        if jumped > 0 { events.append(Event(time: time, blink: false, cells: jumped)) }
        var blinked = 0
        for i in cells.indices {
            // As it was a moment ago, but away in between.
            if past.enumerated().contains(where: { k, a in abs(a.cells[i] - cells[i]) < 0.03 && past[k...].contains { abs($0.cells[i] - cells[i]) > 0.08 } }) { blinked += 1 }
        }
        if blinked > 0 { events.append(Event(time: time, blink: true, cells: blinked)) }
    }
}
