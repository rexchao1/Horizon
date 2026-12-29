import Foundation
import HorizonCore
import simd

/// What each row of the glasses would have shown, for different ways of getting pictures out, replaying recorded motion. Simulated.
///
///     horizon-probe slices RECORDING [--glasses-delay MS]
///
/// `steadiness` judges a picture once, when it appears. A picture that appears while the glasses read the screen shows only below that row,
/// with the one before it above: a seam. So here five rows are judged apart, each at its own time, and the step at a seam is counted.
/// How long after a refresh pictures appear is made up, in the shape measured on the 1S (`Way.unsynced`).
enum Slices {
    static let period = 1.0 / 120, scan = 0.008
    static let rows = [0.05, 0.275, 0.5, 0.725, 0.95]

    private struct Picture { var top: simd_quatd, bottom: simd_quatd, moved = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        func row(_ x: Double) -> simd_quatd { moved * simd_slerp(top, bottom, x) } }

    /// How a design gets a picture to the glasses.
    private enum Way {
        /// Display sync off: from `early` before to `spread` after its refresh, and this share a refresh later still.
        case unsynced(late: Double)
        /// At a refresh, always, `age` after the head was read. `lost`: share of refreshes that repeat the picture before.
        case whole(age: Double, lost: Double)
        /// `PlacedOutput`, with the app's own `PicturePath`. `late` hand-overs miss their refresh, and the picture before goes on along its path.
        /// `stale` pictures are placed for their refresh but shown at the next, as the recording of 28 December has it.
        case placed(age: Double, late: Double, stale: Double)
        /// As `whole`, but hand-overs that come late are shown one refresh after the one they were aimed at.
        case wholeLate(age: Double, late: Double)
    }

    static func main(_ path: String) throws {
        let s = try Recording.read(URL(fileURLWithPath: path)), glasses = (option("glasses-delay").flatMap(Double.init) ?? 12) / 1000
        guard s.count > 3000 else { return print("Too short.") }
        var tracker = HeadTracker(), poses: [simd_quatd] = [], rates: [SIMD3<Double>] = [], speeds: [Double] = []
        for x in s { tracker.add(x); poses.append(tracker.orientation); rates.append(tracker.rate); speeds.append(tracker.angularSpeed) }
        print("Simulated, \(f(s.last!.time - s[0].time, 0)) s, \(f(glasses * 1000, 0)) ms in the glasses. Pixels. Seams: share of refreshes in turns with a step over 1 pixel, and the step.")
        let ways: [(String, Way)] = [
            ("now, 8% late", .unsynced(late: 0.08)), ("now, 22% late", .unsynced(late: 0.22)), ("now, none late", .unsynced(late: 0)),
            ("whole, 5 ms", .whole(age: 0.005, lost: 0)), ("whole, 1 refresh", .whole(age: period, lost: 0)), ("whole, 1.5 refreshes", .whole(age: 1.5 * period, lost: 0)),
            ("whole, 2 refreshes", .whole(age: 2 * period, lost: 0)), ("whole, 3 refreshes", .whole(age: 3 * period, lost: 0)), ("whole, 4 refreshes", .whole(age: 4 * period, lost: 0)),
            ("whole, 2 refreshes, 10% late", .wholeLate(age: 2 * period, late: 0.1)), ("whole, 2 refreshes, 1% late", .wholeLate(age: 2 * period, late: 0.01)),
            ("placed, all on time", .placed(age: 0.0109, late: 0, stale: 0)), ("placed, 10% handed over late", .placed(age: 0.0109, late: 0.1, stale: 0)),
            ("placed, 1.9% shown late", .placed(age: 0.0109, late: 0, stale: 0.019)), ("placed, 7.2% shown late", .placed(age: 0.0109, late: 0, stale: 0.072)),
            ("placed, 1.9% and 10%", .placed(age: 0.0109, late: 0.1, stale: 0.019)),
        ]
        let start = s[0].time + 0.2, count = Int((s.last!.time - start - 0.3) / period)
        for (name, way) in ways {
            var luck: UInt64 = 0x9E37_79B9_7F4A_7C15
            func random() -> Double { luck ^= luck << 13; luck ^= luck >> 7; luck ^= luck << 17; return Double(luck >> 11) / Double(1 << 53) }
            // In order: when the head is read, for which refresh, and when the picture appears.
            var predictor = HeadPredictor(), next = 0
            func draw(readAt: Double, for refresh: Double) -> Picture {
                while next < s.count, s[next].time <= readAt { predictor.add(poses[next], rates[next], s[next].time); next += 1 }
                let light = refresh + glasses
                return Picture(top: predictor.predict(light) ?? poses[0], bottom: predictor.predict(light + scan) ?? poses[0])
            }
            var flips: [(at: Double, picture: Picture)] = [], before: (picture: Picture, path: PicturePath, late: Int)?
            for n in 0..<count {
                let refresh = start + Double(n) * period
                switch way {
                case .unsynced(let late):
                    let u = random(), slip = u < 0.5 ? -0.001 + 0.002 * u : 0.003 * (u - 0.5) * 2 + 0.0002
                    flips.append((refresh + slip + (random() < late ? 0.0055 : 0), draw(readAt: refresh - 0.005, for: refresh)))
                case .whole(let age, let lost):
                    let p = draw(readAt: refresh - age, for: refresh)
                    if random() >= lost { flips.append((refresh, p)) }
                case .wholeLate(let age, let late):
                    let p = draw(readAt: refresh - age, for: refresh)
                    flips.append((refresh + (random() < late ? period - 1e-5 : 0), p))
                case .placed(let age, let late, let stale):
                    var p = draw(readAt: refresh - age, for: refresh)
                    let middle = predictor.predict(refresh + glasses + scan / 2) ?? poses[0]
                    let path = PicturePath(drawnFor: middle, optics: .xreal1S) { [predictor] in predictor.predict(refresh + glasses + scan / 2 + $0 * period) ?? middle }
                    let isLate = random() < late, isStale = random() < stale
                    if isLate { p = before.map { x in Picture(top: x.picture.top, bottom: x.picture.bottom, moved: x.path.head(late: x.late + 1) * x.path.head(late: 0).inverse) } ?? p }
                    before = isLate ? before.map { ($0.picture, $0.path, $0.late + 1) } : (p, path, 0)
                    flips.append((refresh + (isStale ? period - 1e-5 : 0), p))
                }
            }
            flips.sort { $0.at < $1.at }
            var judges = rows.map { _ in PictureJudge() }, lit = rows.map { _ in [(at: Double, head: simd_quatd)]() }
            var seams: [Double] = [], turning = 0, at = -1, sample = 0
            for n in 1..<count {
                let refresh = start + Double(n) * period
                while sample + 1 < s.count, s[sample].time < refresh { sample += 1 }
                let turns = speeds[sample] > 20
                if turns { turning += 1 }
                while at + 1 < flips.count, flips[at + 1].at <= refresh { at += 1 }
                guard at >= 0 else { continue }
                var k = at
                for (i, row) in rows.enumerated() {
                    let t = refresh + row * scan
                    while k + 1 < flips.count, flips[k + 1].at <= t { k += 1 }
                    lit[i].append((t + glasses, flips[k].picture.row(row)))
                }
                var j = at, step = 0.0
                while j + 1 < flips.count, flips[j + 1].at < refresh + scan {
                    let row = (flips[j + 1].at - refresh) / scan
                    let d = (flips[j].picture.row(row).inverse * flips[j + 1].picture.row(row)).act(SIMD3(0, 0, -1))
                    if row > 0 { step = max(step, simd_length(SIMD2(d.x, d.y)) * Optics.xreal1S.focal.x) }
                    j += 1
                }
                if turns, step > 1 { seams.append(step) }
            }
            var sum = SIMD4<Double>.zero
            for i in rows.indices {
                var n = 0
                for k in s.indices {
                    judges[i].really(poses[k], at: s[k].time, speed: speeds[k])
                    while n < lit[i].count, lit[i][n].at <= s[k].time { judges[i].drew(lit[i][n].head, lit: lit[i][n].at); n += 1 }
                }
                let x = judges[i].score
                sum += SIMD4(x.stillShake * x.stillShake, x.turningShake * x.turningShake, x.turningOff, x.turningWorst) / Double(rows.count)
            }
            seams.sort()
            let step = seams.isEmpty ? "none" : "\(f(100 * Double(seams.count) / Double(max(turning, 1)), 0))%, middle \(f(seams[seams.count / 2], 1)), p95 \(f(seams[Int(Double(seams.count) * 0.95)], 1))"
            print("\(name.padding(toLength: 30, withPad: " ", startingAt: 0)) still \(f(sum.x.squareRoot())) | turning: shake \(f(sum.y.squareRoot())), off \(f(sum.z)), p99 \(f(sum.w, 1)) | seams \(step)")
        }
    }
}
