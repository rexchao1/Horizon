import Foundation
import simd

/// How the motion sensor sits against the picture: sensor axes to head axes (+x right, +y up, −z forward).
public struct SensorMount: Equatable, Sendable {
    /// From the factory calibration. A wrong value here makes monitors swing in arcs as the head turns, so it is never
    /// guessed from how the wearer happens to hold their head.
    public var sensorFromPicture: simd_quatd
    public init(sensorFromPicture: simd_quatd = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)) { self.sensorFromPicture = sensorFromPicture }

    /// XREAL 1S: right = +X, up = −Y, back = −Z. Measured on a worn 1S (firmware 1.8.1): turning right,
    /// looking up and looking down all read true. Drivers for the One have right = −X and back = +Z,
    /// which on the 1S turns up into down.
    public var toHead: simd_quatd { simd_quatd(angle: .pi, axis: SIMD3(1, 0, 0)) * sensorFromPicture.inverse }
}

/// 3DoF orientation from gyro and accelerometer.
///
/// Gravity corrects pitch and roll. Nothing observes yaw, so it drifts by whatever gyro bias
/// remains; bias is relearned whenever the head is still, and recentring removes the rest.
public struct HeadTracker: Sendable {
    public private(set) var mount: SensorMount
    public private(set) var isReady = false
    public private(set) var bias = SIMD3<Double>.zero
    public private(set) var isStill = false

    private var calibration: GlassesCalibration?
    private var world = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
    /// Which way the accelerometer has pointed lately, in the world.
    private var steadyUp = SIMD3<Double>(0, 1, 0)
    private var yawOffset = 0.0
    private var lastTime: Double?
    /// rad/s in head axes, lightly smoothed.
    public private(set) var angularVelocity = SIMD3<Double>.zero

    private var windowCount = 0
    private var gyroSum = SIMD3<Double>.zero
    private var gyroSquares = SIMD3<Double>.zero
    private var accelSum = SIMD3<Double>.zero
    private var windowStart = 0.0
    private var hasBias = false
    private var previousMean: SIMD3<Double>?

    static let gravity = 9.81
    static let stillWindow = 0.5
    /// rad/s of spread within a window; the recorded stream shows about 0.01 when held still.
    static let stillSpread = 0.02
    static let restAgreement = 0.003
    /// A still head cannot be told from a very slow turn, so only accept plausible bias.
    static let plausibleBias = 0.05
    /// What the factory correction may leave over.
    static let plausibleRest = 0.012
    /// Seconds over which the accelerometer is averaged in the world, where a head's own accelerations cancel out.
    /// The idea is VQF's (Laidig and Seel, 2023).
    static let gravityMemory = 3.0

    public init(mount: SensorMount = SensorMount()) { self.mount = mount }

    /// Head orientation in the recentred world at the last sample. `HeadPredictor` takes it further.
    public var orientation: simd_quatd { (simd_quatd(angle: yawOffset, axis: SIMD3(0, 1, 0)) * world).normalized }
    /// The last sample's rate without bias, in head axes, rad/s.
    public private(set) var rate = SIMD3<Double>.zero

    /// The same glasses, better known: what they show goes on without a jump of more than the correction itself.
    public mutating func calibrate(_ c: GlassesCalibration) {
        guard c != calibration else { return }
        let old = mount.toHead
        calibration = c
        mount = SensorMount(sensorFromPicture: c.sensorFromPicture)
        world = (world * (old * mount.toHead.inverse)).normalized
        bias = .zero
        hasBias = true
        previousMean = nil
        resetWindow(at: lastTime ?? 0)
    }

    /// Degrees per second.
    public var angularSpeed: Double { simd_length(angularVelocity) * 180 / .pi }

    public mutating func add(_ raw: IMUSample) {
        let sample = calibration?.corrected(raw) ?? raw
        let m = mount.toHead
        let gyro = m.act(sample.gyro), accel = m.act(sample.accel)
        guard let last = lastTime else {
            start(sample.time, accel)
            return
        }
        let dt = sample.time - last
        // A gap or a clock that went backwards: keep the pose, do not integrate across it.
        guard dt > 0, dt < 0.1 else {
            lastTime = sample.time
            resetWindow(at: sample.time)
            previousMean = nil
            angularVelocity = .zero
            rate = .zero
            // After a long gap the head may be anywhere. Take pitch and roll from gravity at once:
            // easing towards them would be slow, and would be learned as bias.
            let size = simd_length(accel)
            if dt <= 0 || dt >= 1, size > 1 {
                world = (simd_quatd(from: simd_normalize(world.act(accel / size)), to: SIMD3(0, 1, 0)) * world).normalized
                steadyUp = SIMD3(0, 1, 0)
            }
            return
        }
        lastTime = sample.time
        observeStillness(gyro: gyro, accel: accel, time: sample.time)

        rate = gyro - bias
        // About 4 ms of smoothing, only for prediction; integration uses the raw rate.
        angularVelocity += (rate - angularVelocity) * min(1, dt / 0.004)
        let speed = simd_length(rate)
        if speed > 1e-9 { world = world * simd_quatd(angle: speed * dt, axis: rate / speed) }

        steadyUp += (world.act(accel / Self.gravity) - steadyUp) * min(1, dt / Self.gravityMemory)
        let size = simd_length(steadyUp)
        if size > 0.5 {
            let axis = simd_cross(steadyUp / size, SIMD3(0, 1, 0)), sine = simd_length(axis)
            if sine > 1e-9 {
                // Lasting disagreement with gravity is gyro bias. This covers pitch and roll only:
                // the error never has a component about the vertical.
                if simd_length(rate) < 1 { bias -= world.inverse.act(axis) * 0.03 * dt }
                let turn = simd_quatd(angle: asin(min(1, sine)) * min(1, dt), axis: axis / sine)
                world = turn * world
                steadyUp = turn.act(steadyUp)
            }
        }
        world = world.normalized
    }

    /// Whatever the wearer faces becomes straight ahead. Pitch stays true to gravity.
    public mutating func recenter() {
        yawOffset = 0
        yawOffset = Angles.yawPitch(of: world).yaw * .pi / 180
    }

    private mutating func start(_ time: Double, _ accel: SIMD3<Double>) {
        lastTime = time
        let size = simd_length(accel)
        guard size > 1 else { lastTime = nil; return }
        world = simd_quatd(from: accel / size, to: SIMD3(0, 1, 0))
        steadyUp = SIMD3(0, 1, 0)
        resetWindow(at: time)
        recenter()
        isReady = true
    }

    private mutating func resetWindow(at time: Double) {
        windowCount = 0
        gyroSum = .zero
        gyroSquares = .zero
        accelSum = .zero
        windowStart = time
    }

    private mutating func observeStillness(gyro: SIMD3<Double>, accel: SIMD3<Double>, time: Double) {
        windowCount += 1
        gyroSum += gyro
        gyroSquares += gyro * gyro
        accelSum += accel
        guard time - windowStart >= Self.stillWindow else { return }
        let n = Double(windowCount)
        let mean = gyroSum / n
        let variance = gyroSquares / n - mean * mean
        let spread = max(0, variance.max()).squareRoot()
        isStill = n > 20 && spread < Self.stillSpread && simd_length(mean) < (calibration == nil ? Self.plausibleBias : Self.plausibleRest)
            && abs(simd_length(accelSum / n) - Self.gravity) < 0.6
        // One quiet window can be a slow, smooth turn, and learning that as bias makes the view
        // drift. A resting sensor repeats the same reading; two windows must agree.
        if isStill, let previous = previousMean, simd_length(mean - previous) < Self.restAgreement {
            bias += ((mean + previous) / 2 - bias) * (hasBias ? 0.2 : 1)
            hasBias = true
        }
        previousMean = isStill ? mean : nil
        resetWindow(at: time)
    }
}
