import simd
import XCTest
@testable import HorizonCore

final class IMUStreamTests: XCTestCase {
    static let recording = try! Data(contentsOf: Bundle.module.url(forResource: "Fixtures/one-series-stream-2s", withExtension: "bin")!)

    func testRecordedHardwareStream() {
        var p = IMUStreamParser()
        let s = p.append(Self.recording)
        XCTAssertEqual(p.counters.skippedBytes, 0)
        XCTAssertEqual(p.counters.rejected, 0)
        XCTAssertEqual(p.counters.imu + p.counters.otherReports, 2800)
        XCTAssertEqual(Double(s.count - 1) / (s.last!.time - s.first!.time), 1000, accuracy: 5)
        let g = s.map { simd_length($0.accel) }.reduce(0, +) / Double(s.count)
        XCTAssertEqual(g, 9.8, accuracy: 0.2)
    }

    func testAnyChunkingGivesTheSameSamples() {
        let data = Self.recording.prefix(134 * 200)
        var whole = IMUStreamParser()
        let expected = whole.append(data)
        for size in [1, 7, 133, 1000] {
            var p = IMUStreamParser()
            var got: [IMUSample] = []
            var i = data.startIndex
            while i < data.endIndex {
                let e = min(i + size, data.endIndex)
                got += p.append(data[i..<e])
                i = e
            }
            XCTAssertEqual(got, expected)
        }
    }

    func testResynchronisesAfterGarbage() {
        var p = IMUStreamParser()
        let s = p.append([0x28, 0x36, 9, 9, 0x28] + Array(Self.recording.dropFirst(50).prefix(134 * 20)))
        XCTAssertGreaterThan(s.count, 8)
        XCTAssertGreaterThan(p.counters.skippedBytes, 0)
    }

    func testRecordedMotionKeepsGravityUpright() {
        // Integrating the recorded gyro must agree with where the accelerometer says up is.
        var parser = IMUStreamParser()
        var tracker = HeadTracker()
        var worst = 0.0
        for s in parser.append(Self.recording) {
            tracker.add(s)
            let up = tracker.orientation.act(tracker.mount.toHead.act(simd_normalize(s.accel)))
            worst = max(worst, acos(min(1, up.y)) * 180 / .pi)
        }
        XCTAssertTrue(tracker.isReady)
        XCTAssertLessThan(worst, 12)
    }
}

final class HeadTrackerTests: XCTestCase {
    /// Feeds a scripted head motion through a simulated One series sensor.
    func simulate(_ tracker: inout HeadTracker, from t0: Double, seconds: Double, rate: Double = 1000, bias: SIMD3<Double> = .zero,
                  tilt: Double = 0, pose: (Double) -> simd_quatd) {
        let mount = SensorMount(sensorFromPicture: simd_quatd(angle: tilt * .pi / 180, axis: SIMD3(1, 0, 0))).toHead
        let dt = 1 / rate
        for i in 0..<Int(seconds * rate) {
            let t = Double(i) * dt
            let q0 = pose(t), q1 = pose(t + dt)
            let d = q0.inverse * q1
            let half = min(1, abs(d.real)), angle = 2 * acos(half)
            let axis = simd_length(d.imag) > 1e-12 ? simd_normalize(d.imag) * (d.real < 0 ? -1 : 1) : .zero
            let up = q1.inverse.act(SIMD3(0, 9.81, 0))
            tracker.add(IMUSample(time: t0 + t, gyro: mount.inverse.act(axis * angle / dt) + bias, accel: mount.inverse.act(up)))
        }
    }

    func still(_ yaw: Double = 0, _ pitch: Double = 0) -> (Double) -> simd_quatd { { _ in Angles.orientation(yawDegrees: yaw, pitchDegrees: pitch) } }

    func testTurningRightReadsAsYawRight() {
        var t = HeadTracker()
        simulate(&t, from: 1, seconds: 1, pose: still())
        simulate(&t, from: 2, seconds: 1) { Angles.orientation(yawDegrees: 40 * $0, pitchDegrees: 0) }
        XCTAssertEqual(Angles.yawPitch(of: t.orientation).yaw, 40, accuracy: 0.2)
        simulate(&t, from: 3, seconds: 1) { Angles.orientation(yawDegrees: 40, pitchDegrees: 20 * $0) }
        XCTAssertEqual(Angles.yawPitch(of: t.orientation).pitch, 20, accuracy: 0.2)
    }

    /// Through the tracker, so a wrong axis or sign in the forecast shows.
    func testForecastPreparesTheMonitorAheadAndOnlyThat() {
        let scene = SpatialScene(layout: MonitorLayout.presets[1], optics: .xreal1S)
        for (yaw, pitch, ahead) in [(1.0, 0.0, 2), (-1, 0, 1), (0, 1, 3)] {
            var t = HeadTracker(), forecast = HeadForecast(), time = 1.0
            simulate(&t, from: 1, seconds: 2, pose: still())
            time = 3
            _ = forecast.poses(head: t.orientation, velocity: t.angularVelocity, at: time)
            XCTAssertEqual(scene.visibility(head: t.orientation, forecast: forecast.poses(head: t.orientation, velocity: t.angularVelocity, at: time + 0.008), at: time),
                           [0: .visible, 1: .near, 2: .near, 3: .near])
            // A turn of 100°/s, caught after 1°, before the neighbour 2.3° away is in view.
            simulate(&t, from: time, seconds: 0.01) { Angles.orientation(yawDegrees: yaw * 100 * $0, pitchDegrees: pitch * 100 * $0) }
            let head = t.orientation
            XCTAssertNotEqual(SpatialScene.visibility(of: scene.panels(at: 0).first { $0.slot == ahead }!, head: head, optics: .xreal1S), .visible)
            let wanted = scene.visibility(head: head, forecast: forecast.poses(head: head, velocity: t.angularVelocity, at: time + 0.016), at: time)
            XCTAssertEqual(wanted.filter { $0.value == .visible }.keys.sorted(), [0, ahead])
        }
    }

    func testLearnsBiasWhenStillAndStopsDrifting() {
        var t = HeadTracker()
        let bias = SIMD3(0.007, 0.003, -0.0024)  // measured in the recorded stream
        simulate(&t, from: 0, seconds: 3, bias: bias, pose: still())
        t.recenter()
        simulate(&t, from: 3, seconds: 60, bias: bias, pose: still())
        XCTAssertLessThan(Angles.between(t.orientation, Angles.orientation(yawDegrees: 0, pitchDegrees: 0)), 0.1)
    }

    func testSlowUnevenTurnIsNotLearnedAsBias() {
        var t = HeadTracker()
        simulate(&t, from: 0, seconds: 3, pose: still())
        // Speeds up gently from rest: quiet within each half second, different between them.
        simulate(&t, from: 3, seconds: 4) { Angles.orientation(yawDegrees: 0.35 * $0 * $0, pitchDegrees: 0) }
        XCTAssertEqual(Angles.yawPitch(of: t.orientation).yaw, 5.6, accuracy: 0.3)
        XCTAssertLessThan(simd_length(t.bias), 0.002)
    }

    func testRecenterKeepsPitchTrue() {
        var t = HeadTracker()
        simulate(&t, from: 0, seconds: 1, pose: still(0, 15))
        simulate(&t, from: 1, seconds: 1) { Angles.orientation(yawDegrees: 30 * $0, pitchDegrees: 15) }
        t.recenter()
        let r = Angles.yawPitch(of: t.orientation)
        XCTAssertEqual(r.yaw, 0, accuracy: 0.01)
        XCTAssertEqual(r.pitch, 15, accuracy: 0.2)
    }

    /// Seen on the glasses: a tilt of 7° taken from the wearer's posture made the monitor move in arcs.
    func testCalibrationKeepsTurnsLevel() throws {
        let c = try XCTUnwrap(GlassesCalibration(json: Self.json(pitch: -7)))
        XCTAssertNil(GlassesCalibration(json: Self.json(pitch: -7).replacingOccurrences(of: "2490", with: "24900")))
        let bias = SIMD3(0.001, 0.002, 0.003)
        func worst(_ calibrated: Bool) -> Double {
            var t = HeadTracker()
            if calibrated { t.calibrate(c) }
            simulate(&t, from: 0, seconds: 1, bias: bias, tilt: -7, pose: still())
            t.recenter()
            var worst = 0.0
            for i in 0..<8 {
                let from = 10.0 * Double(i)
                simulate(&t, from: 1 + Double(i) / 8, seconds: 0.125, bias: bias, tilt: -7) { Angles.orientation(yawDegrees: from + 80 * $0, pitchDegrees: 0) }
                worst = max(worst, Angles.between(t.orientation, Angles.orientation(yawDegrees: from + 10, pitchDegrees: 0)))
            }
            return worst
        }
        XCTAssertLessThan(worst(true), 0.05)
        XCTAssertGreaterThan(worst(false), 5)
    }

    static func json(pitch: Double) -> String {
        let q = simd_quatd(angle: pitch * .pi / 180, axis: SIMD3(1, 0, 0)), k = "[2490,0,960,0,2470,600,0,0,1]", turn = "[\(q.imag.x),0,0,\(q.real)]", one = "[1,0,0,0,1,0,0,0,1]"
        return #"{"FSN":"x","IMU":{"device_1":{"gyro_bias_temp_data":[{"temp":24,"bias":[0.001,0.002,0.003]}],"imu_intrinsics":{"gyro_bias":[0,0,0],"gyro_calib_mat":\#(one),"accl_bias":[0,0,0],"accl_calib_mat":\#(one)}}},"display":{"resolution":[1920,1200],"k_left_display":\#(k),"k_right_display":\#(k),"target_q_left_display":\#(turn),"target_q_right_display":\#(turn)}}"#
    }

    func testPredictionReachesTheFrameAndIsBounded() {
        var p = HeadPredictor()
        let pose: (Double) -> simd_quatd = { Angles.orientation(yawDegrees: 100 * $0, pitchDegrees: 0) }
        for i in 0...500 { p.add(pose(Double(i) / 1000), SIMD3(0, -100 * .pi / 180, 0), Double(i) / 1000) }
        XCTAssertLessThan(Angles.between(p.predict(0.53)!, pose(0.53)), 0.05)
        XCTAssertLessThan(Angles.between(p.predict(5)!, pose(0.5)), 8.1)
    }

    func testSampleClockIgnoresBursts() {
        var c = SampleClock()
        _ = c.toHost(100, arrived: 7.002)
        XCTAssertEqual(c.toHost(100.001, arrived: 7.001), 7.001, accuracy: 1e-6)
        XCTAssertEqual(c.toHost(100.002, arrived: 7.012), 7.002, accuracy: 1e-5)
    }

    func testPlacingBringsTheMonitorToTheGaze() {
        var scene = SpatialScene(layout: MonitorLayout(name: "", placements: [Placement(slot: 0, yaw: 5, pitch: 8)]), optics: .xreal1S)
        scene.place(yaw: 0, pitch: -12)
        XCTAssertLessThan(Angles.between(scene.panels(at: 0)[0].orientation, Angles.orientation(yawDegrees: 0, pitchDegrees: -12)), 1e-4)
    }

    /// The sign was wrong until it was tried on a real 1S.
    func testAxesOfTheXREAL1S() {
        let m = SensorMount().toHead
        XCTAssertLessThan(simd_length(m.act(SIMD3(1, 0, 0)) - SIMD3(1, 0, 0)), 1e-9)
        XCTAssertLessThan(simd_length(m.act(SIMD3(0, -1, 0)) - SIMD3(0, 1, 0)), 1e-9)
    }

    func testLongGapTakesPitchFromGravityAtOnce() {
        var t = HeadTracker()
        simulate(&t, from: 0, seconds: 2, pose: still())
        let bias = t.bias
        simulate(&t, from: 10, seconds: 0.2, pose: still(0, -50))
        XCTAssertEqual(Angles.yawPitch(of: t.orientation).pitch, -50, accuracy: 0.5)
        XCTAssertLessThan(simd_length(t.bias - bias), 0.001)
    }

    func testGapDoesNotSpin() {
        var t = HeadTracker()
        simulate(&t, from: 0, seconds: 1, pose: still())
        let before = t.orientation
        t.add(IMUSample(time: 9, gyro: SIMD3(2, 2, 2), accel: SIMD3(0, -9.81, 0)))
        t.add(IMUSample(time: 3, gyro: SIMD3(2, 2, 2), accel: SIMD3(0, -9.81, 0)))
        XCTAssertLessThan(Angles.between(before, t.orientation), 0.01)
    }
}
