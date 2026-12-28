import Foundation
import simd

/// How far each picture was from where it belonged, in pixels of the glasses.
///
/// A frame is drawn for a predicted head. A moment later the sensor tells where the head really was when the frame lit
/// up, and the difference is what the eye saw move. So the app can be judged while a recording plays, with nobody
/// wearing the glasses, and also in normal use. It cannot see what the glasses add after the Mac's last step (it takes
/// the look-ahead for that), nor a fault in the fusion, the lens or the field of view.
public struct PictureJudge: Sendable {
    public struct Score: Equatable, Sendable {
        public var frames = 0
        /// Root mean square of what changes faster than 3 Hz, head slower than 5°/s and faster than 20°/s.
        public var stillShake = 0.0, turningShake = 0.0
        /// Distance from the right place in a turn: middle and 99th percentile.
        public var turningOff = 0.0, turningWorst = 0.0
    }
    private struct Pose { var time: Double, q: simd_quatd, speed: Double }
    private var poses: [Pose] = []
    private var waiting: [(lit: Double, head: simd_quatd)] = []
    private var low = SIMD2<Double>.zero, last: Double?
    private var still = (sum: 0.0, n: 0), turning = (sum: 0.0, n: 0), off: [Double] = []
    private let scale: Double

    public init(pixelsPerRadian: Double = Optics.xreal1S.focal.x) { scale = pixelsPerRadian }

    /// Where the head really was. In order of time.
    public mutating func really(_ q: simd_quatd, at time: Double, speed: Double) {
        if let l = poses.last, time <= l.time { poses = []; waiting = []; last = nil }
        poses.append(Pose(time: time, q: q, speed: speed))
        if poses.count > 1200 { poses.removeFirst(600) }
        while let f = waiting.first, f.lit <= time { waiting.removeFirst(); judge(f.lit, f.head) }
    }

    /// A frame drawn for `head` whose light left at `lit`.
    public mutating func drew(_ head: simd_quatd, lit: Double) {
        if let l = poses.last, lit <= l.time { judge(lit, head) } else if waiting.count < 60 {
            waiting.insert((lit, head), at: waiting.firstIndex { $0.lit > lit } ?? waiting.count)
        }
    }

    private mutating func judge(_ lit: Double, _ head: simd_quatd) {
        guard let j = poses.lastIndex(where: { $0.time <= lit }), j + 1 < poses.count, poses[j + 1].time - poses[j].time < 0.02 else { return }
        let a = poses[j], b = poses[j + 1]
        let real = simd_slerp(a.q, b.q, (lit - a.time) / (b.time - a.time)), d = (real.inverse * head).act(SIMD3(0, 0, -1))
        // Recentring turns the world between drawing and judging.
        guard d.z < -0.99 else { last = nil; return }
        let e = SIMD2(d.x, d.y) * scale
        defer { last = lit }
        guard let before = last, lit > before, lit - before < 0.1 else { low = e; return }
        low += (e - low) * (1 - exp(-2 * .pi * 3 * (lit - before)))
        let shake = simd_length_squared(e - low)
        if a.speed < 5 { still.sum += shake; still.n += 1 } else if a.speed > 20 { turning.sum += shake; turning.n += 1; off.append(simd_length(e)) }
    }

    public var score: Score {
        let o = off.sorted()
        func at(_ f: Double) -> Double { o.isEmpty ? 0 : o[min(o.count - 1, Int(Double(o.count) * f))] }
        return Score(frames: still.n + turning.n, stillShake: still.n > 0 ? (still.sum / Double(still.n)).squareRoot() : 0,
                     turningShake: turning.n > 0 ? (turning.sum / Double(turning.n)).squareRoot() : 0, turningOff: at(0.5), turningWorst: at(0.99))
    }
    public mutating func startOver() { still = (0, 0); turning = (0, 0); off = [] }
}
