import Foundation
import simd

public struct IMUSample: Equatable, Sendable {
    /// Seconds on the glasses' own clock.
    public var time: Double
    /// rad/s and m/s², in the sensor's axes.
    public var gyro: SIMD3<Double>
    public var accel: SIMD3<Double>
    public var temperature: Double

    public init(time: Double, gyro: SIMD3<Double>, accel: SIMD3<Double>, temperature: Double = 25) {
        self.time = time
        self.gyro = gyro
        self.accel = accel
        self.temperature = temperature
    }
}

/// Splits the One series sensor stream (TCP 169.254.2.1:52998) into motion samples.
///
/// Wire facts come from the MIT-licensed one-xr and xreal-one-cli projects and were checked
/// against one-xr's recorded stream: magic 28 36 (or 27 36), big-endian length 128, then a
/// little-endian body. Whether the 1S sends the same frames is a hardware test.
public struct IMUStreamParser: Sendable {
    public struct Counters: Equatable, Sendable {
        public var imu = 0
        public var otherReports = 0
        public var rejected = 0
        public var skippedBytes = 0
        public init() {}
    }

    public private(set) var counters = Counters()
    private var buffer: [UInt8] = []
    private static let header = 6
    private static let body = 128

    public init() {}

    public mutating func append(_ data: some Collection<UInt8>) -> [IMUSample] {
        buffer.append(contentsOf: data)
        var samples: [IMUSample] = []
        var at = 0
        while buffer.count - at >= Self.header {
            guard (buffer[at] == 0x28 || buffer[at] == 0x27), buffer[at + 1] == 0x36,
                  buffer[at + 2] == 0, buffer[at + 3] == 0, buffer[at + 4] == 0, buffer[at + 5] == UInt8(Self.body) else {
                at += 1
                counters.skippedBytes += 1
                continue
            }
            guard buffer.count - at >= Self.header + Self.body else { break }
            decode(at: at + Self.header, into: &samples)
            at += Self.header + Self.body
        }
        buffer.removeFirst(at)
        return samples
    }

    private mutating func decode(at o: Int, into samples: inout [IMUSample]) {
        buffer.withUnsafeBytes { raw in
            func u32(_ i: Int) -> UInt32 { UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: o + i, as: UInt32.self)) }
            func f(_ i: Int) -> Double { Double(Float(bitPattern: u32(i))) }
            guard u32(0x18) == 0x0B else {
                counters.otherReports += 1
                return
            }
            let nanos = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: o + 8, as: UInt64.self))
            let s = IMUSample(time: Double(nanos) / 1e9, gyro: SIMD3(f(0x1C), f(0x20), f(0x24)),
                              accel: SIMD3(f(0x28), f(0x2C), f(0x30)), temperature: f(0x40))
            // Also rejects NaN, for which every comparison is false.
            guard simd_length(s.gyro) < 60, simd_length(s.accel) < 160 else {
                counters.rejected += 1
                return
            }
            samples.append(s)
            counters.imu += 1
        }
    }
}
