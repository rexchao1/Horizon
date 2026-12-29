import CoreGraphics
@testable import Horizon
import HorizonCore
import HorizonRender
import HorizonSystem
import QuartzCore
import XCTest
import simd

/// The whole way from the 1S's raw readings to the pixels macOS hands to the glasses, with a rolled head: a monitor must stay level
/// with the room, so its edges must turn in the picture by exactly what the head turned, the other way.
final class LevelTests: XCTestCase {
    private let compositor = try! Compositor()

    /// As the factory data of a 1S looks: a turn of about half a degree between sensor and picture, another for each eye. Made up.
    private static let calibration: GlassesCalibration = {
        let k = "[2487,0,970,0,2467,590,0,0,1]", one = "[1,0,0,0,1,0,0,0,1]"
        func eye(_ x: Double, _ y: Double, _ z: Double) -> String {
            let v = SIMD3(x, y, z) * .pi / 180, q = simd_quatd(angle: simd_length(v), axis: simd_normalize(v))
            return "[\(q.imag.x),\(q.imag.y),\(q.imag.z),\(q.real)]"
        }
        return GlassesCalibration(json: """
        {"IMU":{"device_1":{"imu_intrinsics":{"gyro_bias":[0,0,0],"gyro_calib_mat":\(one),"accl_bias":[0,0,0],"accl_calib_mat":\(one)}}},"display":{"resolution":[1920,1200],
        "k_left_display":\(k),"k_right_display":\(k),"target_q_left_display":\(eye(-0.6, 0.4, 0.05)),"target_q_right_display":\(eye(-0.6, -0.2, 0.05))}}
        """)!
    }()

    /// What a 1S sends: right is +X, up −Y, back −Z, then the factory's turn. Written out here, not taken from `SensorMount`.
    private func reading(_ t: Double, _ head: (Double) -> simd_quatd) -> IMUSample {
        let h = 1e-4, turn = head(t - h).inverse * head(t + h), up = head(t).inverse.act(SIMD3(0, 9.81, 0))
        func sensor(_ v: SIMD3<Double>) -> SIMD3<Double> { Self.calibration.sensorFromPicture.act(SIMD3(v.x, -v.y, -v.z)) }
        return IMUSample(time: t + 1000, gyro: sensor(turn.imag * 2 / (2 * h)), accel: sensor(up))
    }

    /// Positive with the right ear down.
    private func rolled(_ degrees: Double) -> simd_quatd { simd_quatd(angle: -degrees * .pi / 180, axis: SIMD3(0, 0, 1)) }

    /// How far the monitor's upper edge is turned in the view, degrees, positive the other way from the head's.
    private func angle(_ b: [UInt8]) -> Double {
        var points: [(Double, Double)] = []
        for x in stride(from: 860, through: 1060, by: 10) {
            func at(_ y: Int) -> Double { Double(b[(y * 1920 + x) * 4 + 1]) }
            guard let y = (1..<600).first(where: { at($0) >= 128 && at($0 - 1) < 128 }) else { XCTFail("no edge at \(x)"); return .nan }
            points.append((Double(x), Double(y) - (at(y) - 128) / (at(y) - at(y - 1))))
        }
        let n = Double(points.count), mx = points.reduce(0) { $0 + $1.0 } / n, my = points.reduce(0) { $0 + $1.1 } / n
        // Rows count downwards, and a pixel is not quite as wide as high.
        let f = Self.calibration.focal
        return -atan(f.x / f.y * points.reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) } / points.reduce(0) { $0 + ($1.0 - mx) * ($1.0 - mx) }) * 180 / .pi
    }

    /// Reads the head until `until`, draws the picture meant for `ahead` later and measures it on time and `late` refreshes late.
    /// Returns what was measured and what is right.
    private func shown(_ roll: @escaping (Double) -> Double, until: Double, late: Double = 0, rows: Double = 1) throws -> (got: Double, right: Double) {
        let pose = PoseStore(), layout = MonitorLayout(name: "", placements: [Placement(slot: 0, yaw: 0, pitch: 0, width: 0.7)]), scene = SceneState(layout: layout, pose: pose)
        pose.calibrate(Self.calibration)
        scene.optics = Optics(Self.calibration)
        scene.begin(layout, havePictures: true)
        scene.usesGlassesMotion = true
        scene.trackingMode = .around
        scene.rowCorrection = rows
        let start = QuartzCore.CACurrentMediaTime(), head = { (t: Double) in self.rolled(roll(t)) }, ahead = 0.0125
        for i in 0...Int(until * 1000) { let t = Double(i) / 1000; pose.ingest([reading(t, head)], at: start + t) }
        scene.place(level: true)
        let white = CGContext(data: nil, width: 64, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
        white.setFillColor(CGColor(gray: 1, alpha: 1)); white.fill(CGRect(x: 0, y: 0, width: 64, height: 40))
        compositor.update(slot: 0, image: white.makeImage()!)
        // As `PlacedOutput.draw` does.
        let expected = start + until + ahead, input = scene.frame(at: expected), period = 1.0 / 120
        XCTAssertFalse(input.panels.isEmpty)
        let path = PicturePath(drawnFor: input.head, optics: input.optics, head: input.headAt.map { at in { at(expected + $0 * period) } })
        let picture = try XCTUnwrap(PlacedPicture(compositor, optics: input.optics))
        let bytes = picture.bytes(panels: input.panels, drawnFor: input.head, path: path, at: late, enhance: input.enhance, scanOut: input.rows.map { ($0.first, $0.scan) })
        return (angle(bytes), roll(until + ahead + pose.displayLead + late * period))
    }

    func testLevelWithTheHeadHeldRolled() throws {
        for degrees in [-30.0, -20, -5, 0, 5, 20, 30] {
            let a = try shown({ _ in degrees }, until: 1)
            XCTAssertEqual(a.got, a.right, accuracy: 0.05, "head rolled \(degrees)°")
        }
    }

    /// Shown smaller by the glasses, a picture must be drawn for that, or monitors follow the head by the difference.
    func testOpticsMatchTheSizeTheGlassesShow() {
        let o = Optics(Self.calibration)
        XCTAssertEqual(o.shown(percent: 100), o)
        for percent in [80, 96, 130] {
            // A point 10° to the side, in the picture, and then on the panel once the glasses have resized it.
            let drawn = tan(10 * .pi / 180) * o.shown(percent: percent).focal.x, onPanel = drawn * Double(percent) / 100
            XCTAssertEqual(onPanel, tan(10 * .pi / 180) * o.focal.x, accuracy: 1e-9)
        }
    }

    /// Rolling from rest to about 80° a second, as heads do.
    func testLevelWhileRolling() throws {
        let roll = { (t: Double) in t < 0.5 ? 0 : 20 * (1 - cos((t - 0.5) * 4)) }
        for until in [0.7, 0.9, 1.1, 1.3, 1.6] { for late in [0.0, 1, 2] { for rows in [0.0, 1] {
            let a = try shown(roll, until: until, late: late, rows: rows)
            // The upper edge lies 3 ms from the middle row; with the rows corrected it is drawn for its own time.
            XCTAssertEqual(a.got, a.right, accuracy: late < 2 ? 0.45 : 0.9, "after \(until) s, \(late) late, rows \(rows)")
        } } }
    }
}
