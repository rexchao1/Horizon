import Foundation

/// Recorded head motion: what HORIZON_RECORD_MOTION wrote (.f64), or the glasses' raw stream (.bin).
public enum Recording {
    public static func read(_ url: URL) throws -> [IMUSample] {
        let data = try Data(contentsOf: url)
        if url.pathExtension == "f64" {
            let v = data.withUnsafeBytes { raw in (0..<raw.count / 8).map { raw.loadUnaligned(fromByteOffset: $0 * 8, as: Double.self) } }
            return stride(from: 0, to: v.count - 7, by: 8).map {
                IMUSample(time: v[$0], gyro: SIMD3(v[$0 + 1], v[$0 + 2], v[$0 + 3]), accel: SIMD3(v[$0 + 4], v[$0 + 5], v[$0 + 6]), temperature: v[$0 + 7])
            }
        }
        var parser = IMUStreamParser(), out: [IMUSample] = [], at = data.startIndex
        while at < data.endIndex { let end = min(at + 4096, data.endIndex); out += parser.append(data[at..<end]); at = end }
        return out
    }
}
