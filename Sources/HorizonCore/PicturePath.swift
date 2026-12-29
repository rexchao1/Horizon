import Foundation
import simd

/// Where a finished picture belongs at each of the next refreshes, so that macOS can place it for the one it is drawing.
///
/// The picture is drawn for the head at step 0, the refresh it is meant for, and is then shown exactly as drawn: no text is filtered twice.
/// Only when no newer picture came in time does a later step move it.
public struct PicturePath: Sendable {
    /// Steps before the refresh it is meant for: macOS sometimes takes one early.
    public static let early = 1
    /// How far ahead the head is taken at each step, in refreshes. Two at full pace, then slower until it rests: a hand-over that stalls
    /// must not let the picture run away on an old guess.
    public static let ahead: [Double] = [-1, 0, 1, 2, 2.75, 3.25, 3.5]
    /// Glasses pixels drawn beyond each side of the view, for when a later step moves the picture. The most a wearer's recorded head
    /// moves it is 38 in one refresh at 120 Hz, 81 in two and 119 in three.
    public static let margin = 96

    /// The head at each step. The picture never moves by more than the margin, so its edge cannot come into view.
    public let heads: [simd_quatd]
    private let optics: Optics

    /// `drawnFor` is the head the picture was drawn for; `head` tells it for a number of refreshes later.
    public init(drawnFor base: simd_quatd, optics: Optics, margin: Int = Self.margin, head: ((Double) -> simd_quatd)?) {
        self.optics = optics
        guard let head else { heads = [base]; return }
        // What is predicted for the refresh itself may differ from `base` by a sample that came meanwhile. The path begins at the picture.
        let correction = base * head(0).inverse
        heads = Self.ahead.map { k in
            guard k != 0 else { return base }
            let there = (correction * head(k)).normalized, far = Self.shift(from: base, to: there, optics)
            return far <= Double(margin) ? there : simd_slerp(base, there, Double(margin) / far)
        }
    }

    public var isStill: Bool { heads.count == 1 }
    /// The head the picture stands for, `late` refreshes after the one it was meant for.
    public func head(late: Int) -> simd_quatd { isStill ? heads[0] : heads[min(max(late + Self.early, 0), heads.count - 1)] }
    /// How far it still goes after step 0, degrees.
    public var travel: Double { isStill ? 0 : Angles.between(heads[Self.early], heads[heads.count - 1]) }

    public struct Part: Equatable, Sendable { public var x, y, width, height: Int }
    /// More than the path itself needs on each side: macOS reads between two pixels when it moves the picture.
    static let spare = 8
    /// The part of the picture, margin and all, that this path can bring into view. With a still head hardly more than the view.
    public func seen(margin: Int = Self.margin) -> Part {
        let w = Double(optics.pixelsWide), h = Double(optics.pixelsHigh), whole = Part(x: 0, y: 0, width: optics.pixelsWide + 2 * margin, height: optics.pixelsHigh + 2 * margin)
        var low = SIMD2(-w / 2, -h / 2), high = -low
        // The view's corners, laid back onto the picture. What is between them stays between them.
        if !isStill { for there in heads {
            let back = Self.placement(from: there, to: heads[Self.early], focal: optics.focal)
            for c in [SIMD2(1, 1), SIMD2(-1, 1), SIMD2(1, -1), SIMD2(-1, -1)] as [SIMD2<Double>] {
                let q = back * SIMD3(c.x * w / 2, c.y * h / 2, 1)
                guard q.z > 0.1 else { return whole }
                (low, high) = (simd_min(low, SIMD2(q.x, q.y) / q.z), simd_max(high, SIMD2(q.x, q.y) / q.z))
            }
        } }
        // Rows count from the top.
        func inside(_ v: Double, _ size: Int) -> Int { min(max(Int(v.rounded(.down)) + margin, 0), size) }
        let s = Double(Self.spare), left = inside(low.x + w / 2 - s, whole.width), right = inside(high.x + w / 2 + s + 1, whole.width)
        let top = inside(h / 2 - high.y - s, whole.height), bottom = inside(h / 2 - low.y + s + 1, whole.height)
        return Part(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// How far a corner or the middle of the view moves, pixels.
    static func shift(from: simd_quatd, to: simd_quatd, _ optics: Optics) -> Double {
        let h = placement(from: from, to: to, focal: optics.focal), w = Double(optics.pixelsWide) / 2, t = Double(optics.pixelsHigh) / 2
        return [SIMD2(0, 0), SIMD2(w, t), SIMD2(-w, t), SIMD2(w, -t), SIMD2(-w, -t)].map { (p: SIMD2<Double>) in
            let q = h * SIMD3(p.x, p.y, 1)
            guard q.z > 0.1 else { return 1e6 }
            return simd_reduce_max(simd_abs(SIMD2(q.x, q.y) / q.z - p))
        }.max()!
    }

    /// Turns a picture drawn for one head into what another sees: points from the middle of the view, x right, y up, divided by z.
    /// `focal` may be in any unit, as long as the points are too.
    public static func placement(from: simd_quatd, to: simd_quatd, focal f: SIMD2<Double>) -> simd_double3x3 {
        simd_double3x3(diagonal: SIMD3(f.x, f.y, -1)) * simd_double3x3((to.inverse * from).normalized) * simd_double3x3(diagonal: SIMD3(1 / f.x, 1 / f.y, -1))
    }
}

/// Pictures that appear while the glasses read the screen: above that row the one before still shows. Known only from the times macOS
/// tells, against its own refreshes; that the glasses begin at the top then, without delay, is assumed.
public struct SeamFinder: Sendable {
    public private(set) var moved = 0, steps: [Double] = []
    private var last: (head: simd_quatd, at: Double)?
    /// So near a refresh, 0.6 ms at 120 Hz, it does not count: macOS's times for whole pictures were seen 0.4 ms before the refresh.
    /// A seam in the outermost 7% of the rows is therefore missed.
    static let near = 0.07
    public init() {}

    public mutating func appeared(_ head: simd_quatd, at time: Double, refresh: Double, period: Double, focal: Double = Optics.xreal1S.focal.x) {
        defer { last = (head, time) }
        guard let last, period > 0, time - last.at < 5 * period else { return }
        let d = (last.head.inverse * head).act(SIMD3(0, 0, -1)), step = simd_length(SIMD2(d.x, d.y)) * focal
        guard step > 1 else { return }
        moved += 1
        let phase = (time - refresh) / period, row = phase - phase.rounded(.down)
        if row > Self.near, row < 1 - Self.near { steps.append(step) }
    }
    /// Share of the pictures that moved by over a pixel and appeared in the middle of the glasses' reading.
    public var share: Double { moved == 0 ? 0 : Double(steps.count) / Double(moved) }
    public var middleStep: Double { steps.isEmpty ? 0 : steps.sorted()[steps.count / 2] }
}
