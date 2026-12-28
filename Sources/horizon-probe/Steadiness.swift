import Foundation
import HorizonCore
import HorizonSystem
import simd

/// How far monitors would have been from where they belong, replaying recorded motion through the app's own tracking.
/// Nobody has to wear anything: where the head really was when a frame lit up is read from the samples that came after.
/// It judges prediction and delay. It cannot see a fault in the fusion itself, the lens or the field of view.
///
///     horizon-probe steadiness RECORDING [--glasses-delay MS] [--read-to-shown MS]
///
/// RECORDING is what HORIZON_RECORD_MOTION wrote (.f64), or the glasses' raw stream (.bin).
enum Steadiness {
    static let rate = 120.0

    static func samples(_ url: URL) throws -> [IMUSample] {
        let data = try Data(contentsOf: url)
        if url.pathExtension == "f64" {
            let v = data.withUnsafeBytes { Array($0.bindMemory(to: Double.self)) }
            return stride(from: 0, to: v.count - 7, by: 8).map {
                IMUSample(time: v[$0], gyro: SIMD3(v[$0 + 1], v[$0 + 2], v[$0 + 3]), accel: SIMD3(v[$0 + 4], v[$0 + 5], v[$0 + 6]), temperature: v[$0 + 7])
            }
        }
        var parser = IMUStreamParser(), out: [IMUSample] = [], at = data.startIndex
        while at < data.endIndex { let end = min(at + 4096, data.endIndex); out += parser.append(data[at..<end]); at = end }
        return out
    }

    static func main(_ path: String) throws {
        let s = try samples(URL(fileURLWithPath: path))
        guard s.count > 3000 else { return print("Too short: \(s.count) samples.") }
        let glasses = (option("glasses-delay").flatMap(Double.init) ?? 12) / 1000, shown = (option("read-to-shown").flatMap(Double.init) ?? 20) / 1000
        print("\(s.count) samples, \(f(s.last!.time - s[0].time, 0)) s. Pixels of the glasses; shake is what changes faster than 3 Hz.")
        for lead in [0, 4, 8, 12, 16, 20] as [Double] { report("look-ahead \(Int(lead)) ms", s, actual: shown + glasses, aimed: shown + lead / 1000) }
        for all in [0.012, 0.003] { report("were the whole delay \(Int(all * 1000)) ms", s, actual: all, aimed: all) }
    }

    private static func report(_ name: String, _ s: [IMUSample], actual: Double, aimed: Double) {
        var tracker = HeadTracker(), poses: [simd_quatd] = [], speeds: [Double] = []
        for x in s { tracker.add(x); poses.append(tracker.orientation); speeds.append(tracker.angularSpeed) }
        var predictor = HeadPredictor(), again = HeadTracker(), next = 0, low = SIMD2<Double>.zero
        var still: [Double] = [], moving: [Double] = [], away: [Double] = []
        let start = s[0].time, scale = Optics.xreal1S.focal.x
        for frame in 0..<Int((s.last!.time - start - 0.3) * rate) {
            let read = start + 0.1 + Double(frame) / rate
            while next < s.count, s[next].time <= read { again.add(s[next]); predictor.add(again.orientation, again.rate, s[next].time); next += 1 }
            guard next > 0, let drawn = predictor.predict(read + aimed) else { continue }
            var i = next
            while i < s.count - 1, s[i].time < read + actual { i += 1 }
            let d = (poses[i].inverse * drawn).act(SIMD3(0, 0, -1)), e = SIMD2(d.x, d.y) * scale
            low = frame == 0 ? e : low + (e - low) * (1 - exp(-2 * .pi * 3 / rate))
            guard frame > 120 else { continue }
            let shake = simd_length_squared(e - low)
            if speeds[next - 1] < 5 { still.append(shake) } else if speeds[next - 1] > 20 { moving.append(shake); away.append(simd_length(e)) }
        }
        func rms(_ a: [Double]) -> String { a.count < 60 ? "–" : f((a.reduce(0, +) / Double(a.count)).squareRoot()) }
        away.sort()
        print("\(name.padding(toLength: 32, withPad: " ", startingAt: 0)) near still: shake \(rms(still)) | turning: shake \(rms(moving)), away from its place \(away.count < 60 ? "–" : "\(f(away[away.count / 2], 1)), at worst \(f(away.last!, 0))")")
    }
}
