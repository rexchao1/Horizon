import Foundation
import HorizonCore
import HorizonSystem
import simd

/// How far monitors would have been from where they belong, replaying recorded motion through the app's own tracking.
/// Nobody has to wear anything: where the head really was when a frame lit up is read from the samples that came after.
/// It judges prediction, delay and pictures that come a refresh late, with the same `PictureJudge` as the live check.
/// It cannot see a fault in the fusion itself, the lens or the field of view.
///
///     horizon-probe steadiness RECORDING [--glasses-delay MS] [--read-to-shown MS]
///
/// RECORDING is what HORIZON_RECORD_MOTION wrote (.f64), or the glasses' raw stream (.bin).
/// Both halves are scored apart: tune on one, believe the other.
enum Steadiness {
    static let rate = 120.0
    /// Which pictures are late is chance, so each share is tried this often.
    static let tries = 8

    private struct Motion {
        var samples: [IMUSample], poses: [simd_quatd] = [], rates: [SIMD3<Double>] = [], speeds: [Double] = []
        init(_ s: [IMUSample]) {
            samples = s
            var tracker = HeadTracker()
            for x in s { tracker.add(x); poses.append(tracker.orientation); rates.append(tracker.rate); speeds.append(tracker.angularSpeed) }
        }
    }
    private struct Frame { var read: Double, head: simd_quatd }

    static func main(_ path: String) throws {
        let s = try Recording.read(URL(fileURLWithPath: path))
        guard s.count > 3000 else { return print("Too short: \(s.count) samples.") }
        let glasses = (option("glasses-delay").flatMap(Double.init) ?? 12) / 1000, shown = (option("read-to-shown").flatMap(Double.init) ?? 5.5) / 1000
        let m = Motion(s), whole = shown + glasses
        print("""
        \(s.count) samples, \(f(s.last!.time - s[0].time, 0)) s. From reading the head to its picture \(f(shown * 1000, 1)) ms, then \(f(glasses * 1000, 1)) ms in the glasses.
        Pixels of the glasses, first half / second half. Shake is what changes faster than 3 Hz; off is the middle distance from the right place.
        """)
        for lead in [0, 4, 8, 12, 16, 20] as [Double] { report("look-ahead \(Int(lead)) ms", m, frames(m, aimed: shown + lead / 1000), actual: whole) }
        for all in [0.012, 0.003] { report("were the whole delay \(Int(all * 1000)) ms", m, frames(m, aimed: all), actual: all) }
        let right = frames(m, aimed: whole)
        print("\nWith the right look-ahead, and this share of pictures one refresh late.")
        print("Judged: each picture once, when it appears, as the live check does. Seen: every refresh, with the picture before standing in for a late one.")
        for share in [0, 0.02, 0.04, 0.07, 0.10] {
            report("\(Int((share * 100).rounded()))% late, judged", m, right, actual: whole, late: share)
            report("\(Int((share * 100).rounded()))% late, seen", m, right, actual: whole, late: share, seen: true)
        }
    }

    /// One picture for each refresh, drawn for where the head should be `aimed` after it is read.
    private static func frames(_ m: Motion, aimed: Double) -> [Frame] {
        var predictor = HeadPredictor(), next = 0, out: [Frame] = []
        let start = m.samples[0].time
        for frame in 0..<Int((m.samples.last!.time - start - 0.3) * rate) {
            let read = start + 0.1 + Double(frame) / rate
            while next < m.samples.count, m.samples[next].time <= read { predictor.add(m.poses[next], m.rates[next], m.samples[next].time); next += 1 }
            if let head = predictor.predict(read + aimed) { out.append(Frame(read: read, head: head)) }
        }
        return out
    }

    private static func report(_ name: String, _ m: Motion, _ frames: [Frame], actual: Double, late: Double = 0, seen: Bool = false) {
        var halves: [[PictureJudge.Score]] = [[], []]
        for seed in 0..<(late > 0 ? tries : 1) {
            // The same luck for every version of the code, so that versions can be compared.
            var luck = UInt64(seed + 1) &* 0x9E37_79B9_7F4A_7C15
            func isLate() -> Bool {
                luck ^= luck << 13; luck ^= luck >> 7; luck ^= luck << 17
                return Double(luck >> 11) / Double(1 << 53) < late
            }
            var lit: [(at: Double, head: simd_quatd)] = [], showing = frames[0].head
            for x in frames {
                let slow = isLate()
                if !slow { showing = x.head }
                // A late picture appears just before the next one, which then takes its place.
                if seen { lit.append((x.read + actual, showing)) } else { lit.append((x.read + actual + (slow ? 1 / rate - 0.0001 : 0), x.head)) }
            }
            lit.sort { $0.at < $1.at }
            let start = m.samples[0].time, middle = (start + m.samples.last!.time) / 2
            for half in 0..<2 {
                var judge = PictureJudge(), next = lit.firstIndex { half == 0 || $0.at > middle } ?? lit.count
                for i in m.samples.indices where (m.samples[i].time <= middle) == (half == 0) {
                    judge.really(m.poses[i], at: m.samples[i].time, speed: m.speeds[i])
                    // Handed over once it can be judged.
                    while next < lit.count, lit[next].at <= m.samples[i].time { judge.drew(lit[next].head, lit: lit[next].at); next += 1 }
                }
                halves[half].append(judge.score)
            }
        }
        func rms(_ k: KeyPath<PictureJudge.Score, Double>) -> String {
            halves.map { h in f((h.reduce(0) { $0 + $1[keyPath: k] * $1[keyPath: k] } / Double(h.count)).squareRoot()) }.joined(separator: " / ")
        }
        print("\(name.padding(toLength: 30, withPad: " ", startingAt: 0)) still: shake \(rms(\.stillShake)) | turning: shake \(rms(\.turningShake)), off \(rms(\.turningOff)), p99 \(rms(\.turningWorst))")
    }
}
