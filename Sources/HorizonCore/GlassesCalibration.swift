import Foundation
import simd

/// What the factory measured on this very pair of glasses. Field meanings from xreal-spatial-desk (MIT).
/// The glasses' answer also holds their serial number: only these numbers may be kept or shown.
public struct GlassesCalibration: Equatable, Sendable {
    public struct Eye: Equatable, Sendable {
        /// Pixels: focal lengths and the picture's optical centre.
        public var focal: SIMD2<Double>
        public var centre: SIMD2<Double>
        /// The eye's picture to the motion sensor, in the sensor's axes.
        public var sensorFromPicture: simd_quatd
    }

    public var gyroBias: SIMD3<Double>
    /// Warmest last.
    public var gyroBiasByTemperature: [(temperature: Double, bias: SIMD3<Double>)]
    public var gyroMatrix: simd_double3x3
    public var accelBias: SIMD3<Double>
    public var accelMatrix: simd_double3x3
    public var pixels: SIMD2<Int>
    public var left: Eye
    public var right: Eye

    public static func == (a: Self, b: Self) -> Bool {
        a.gyroBias == b.gyroBias && a.gyroMatrix == b.gyroMatrix && a.accelBias == b.accelBias && a.accelMatrix == b.accelMatrix
            && a.pixels == b.pixels && a.left == b.left && a.right == b.right
            && a.gyroBiasByTemperature.elementsEqual(b.gyroBiasByTemperature) { $0 == $1 }
    }

    /// nil when anything is missing or cannot be true of real glasses, so that a misread never bends the picture.
    public init?(json: String) {
        guard let start = json.firstIndex(of: "{"), let raw = try? JSONDecoder().decode(Raw.self, from: Data(json[start...].utf8)) else { return nil }
        let device = raw.IMU.device_1, i = device.imu_intrinsics, d = raw.display
        guard let gb = Self.vector(i.gyro_bias), let ab = Self.vector(i.accl_bias), let gm = Self.matrix(i.gyro_calib_mat), let am = Self.matrix(i.accl_calib_mat),
              d.resolution.count == 2, let l = Self.eye(d.k_left_display, d.target_q_left_display), let r = Self.eye(d.k_right_display, d.target_q_right_display) else { return nil }
        (gyroBias, accelBias, gyroMatrix, accelMatrix, left, right) = (gb, ab, gm, am, l, r)
        pixels = SIMD2(d.resolution[0], d.resolution[1])
        gyroBiasByTemperature = (device.gyro_bias_temp_data ?? []).compactMap { t in Self.vector(t.bias).map { (t.temp, $0) } }.sorted { $0.0 < $1.0 }
        let biases = [gb] + gyroBiasByTemperature.map(\.bias)
        guard biases.allSatisfy({ simd_length($0) < 0.2 }), simd_length(ab) < 2, Self.nearIdentity(gm), Self.nearIdentity(am),
              [l, r].allSatisfy({ e in
                  (0.5...4).contains(e.focal.x / Double(pixels.x)) && abs(e.focal.x / e.focal.y - 1) < 0.1
                      && abs(e.centre.x / Double(pixels.x) - 0.5) < 0.1 && abs(e.centre.y / Double(pixels.y) - 0.5) < 0.1
                      && 2 * acos(min(1, abs(e.sensorFromPicture.real))) < 0.5
              }) else { return nil }
    }

    public func bias(at temperature: Double) -> SIMD3<Double> {
        let t = gyroBiasByTemperature
        guard let first = t.first, let last = t.last, temperature.isFinite else { return gyroBias }
        if temperature <= first.temperature { return first.bias }
        guard let i = t.firstIndex(where: { $0.temperature >= temperature }), i > 0 else { return last.bias }
        let a = t[i - 1], b = t[i], span = b.temperature - a.temperature
        return span > 0 ? a.bias + (b.bias - a.bias) * ((temperature - a.temperature) / span) : b.bias
    }

    public func corrected(_ s: IMUSample) -> IMUSample {
        IMUSample(time: s.time, gyro: gyroMatrix * (s.gyro - bias(at: s.temperature)), accel: accelMatrix * (s.accel - accelBias), temperature: s.temperature)
    }

    /// Between the two eyes: both are shown the same picture.
    public var sensorFromPicture: simd_quatd { simd_slerp(left.sensorFromPicture, right.sensorFromPicture, 0.5).normalized }
    public var focal: SIMD2<Double> { (left.focal + right.focal) / 2 }

    private static func vector(_ a: [Double]) -> SIMD3<Double>? { a.count == 3 && a.allSatisfy(\.isFinite) ? SIMD3(a[0], a[1], a[2]) : nil }
    private static func matrix(_ a: [Double]) -> simd_double3x3? {
        a.count == 9 && a.allSatisfy(\.isFinite) ? simd_double3x3(rows: [SIMD3(a[0], a[1], a[2]), SIMD3(a[3], a[4], a[5]), SIMD3(a[6], a[7], a[8])]) : nil
    }
    private static func eye(_ k: [Double], _ q: [Double]) -> Eye? {
        guard k.count == 9, q.count == 4, (k + q).allSatisfy(\.isFinite) else { return nil }
        let turn = simd_quatd(ix: q[0], iy: q[1], iz: q[2], r: q[3])
        guard abs(turn.length - 1) < 0.01, k[4] != 0 else { return nil }
        return Eye(focal: SIMD2(k[0], k[4]), centre: SIMD2(k[2], k[5]), sensorFromPicture: turn.normalized)
    }
    private static func nearIdentity(_ m: simd_double3x3) -> Bool {
        let d = m - matrix_identity_double3x3
        return [d.columns.0, d.columns.1, d.columns.2].allSatisfy { simd_reduce_max(simd_abs($0)) < 0.1 }
    }

    private struct Raw: Decodable {
        struct IMUPart: Decodable { var device_1: Device }
        struct Device: Decodable {
            struct Warm: Decodable { var bias: [Double], temp: Double }
            struct Intrinsics: Decodable { var gyro_bias, gyro_calib_mat, accl_bias, accl_calib_mat: [Double] }
            var gyro_bias_temp_data: [Warm]?
            var imu_intrinsics: Intrinsics
        }
        struct Display: Decodable {
            var resolution: [Int]
            var k_left_display, k_right_display, target_q_left_display, target_q_right_display: [Double]
        }
        var IMU: IMUPart
        var display: Display
    }
}
