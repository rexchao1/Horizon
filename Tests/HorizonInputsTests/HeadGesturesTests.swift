import Foundation
import simd
import Testing
@testable import HorizonInputs

private let rate = 100.0
private let degree = Double.pi / 180

/// Angular velocity as a function of time, fed to an armed detector. Returns what it reported.
private func run(_ detector: inout HeadGestures, seconds: Double, from start: Double = 0,
                 _ velocity: (Double) -> SIMD3<Double>) -> [HeadGesture] {
    (0...Int(seconds * rate)).compactMap { i in
        let t = Double(i) / rate
        return detector.add(time: start + t, angularVelocity: velocity(t))
    }
}

private func gestures(seconds: Double, _ velocity: (Double) -> SIMD3<Double>) -> [HeadGesture] {
    var detector = HeadGestures()
    detector.isArmed = true
    return run(&detector, seconds: seconds, velocity)
}

/// `cycles` of an oscillation of ±`amplitude` degrees at `hz`, then stillness.
private func oscillation(_ amplitude: Double, _ hz: Double, cycles: Double = 2, axis: SIMD3<Double>)
    -> (Double) -> SIMD3<Double> {
    { t in
        let u = t - 0.3
        guard u >= 0, u < cycles / hz else { return .zero }
        return axis * (amplitude * degree * 2 * .pi * hz * cos(2 * .pi * hz * u))
    }
}

/// Down and back, `cycles` times, never past the starting pose: how a nod is often made.
private func dips(_ depth: Double, _ hz: Double, cycles: Double, axis: SIMD3<Double>) -> (Double) -> SIMD3<Double> {
    { t in
        let u = t - 0.3
        guard u >= 0, u < cycles / hz else { return .zero }
        return axis * (-depth * degree * .pi * hz * sin(2 * .pi * hz * u))
    }
}

/// One smooth turn of `angle` degrees.
private func turn(_ angle: Double, at start: Double, over duration: Double, axis: SIMD3<Double>)
    -> (Double) -> SIMD3<Double> {
    { t in
        let u = (t - start) / duration
        guard u >= 0, u < 1 else { return .zero }
        return axis * (angle * degree / duration * (1 - cos(2 * .pi * u)))
    }
}

private let pitch = SIMD3<Double>(1, 0, 0), yaw = SIMD3<Double>(0, 1, 0), roll = SIMD3<Double>(0, 0, 1)

@Suite struct HeadGesturesTests {
    @Test(arguments: [1.8, 2.5, 3.0], [8.0, 14.0])
    func deliberateGestures(hz: Double, amplitude: Double) {
        #expect(gestures(seconds: 3, oscillation(amplitude, hz, axis: pitch)) == [.doubleNod])
        #expect(gestures(seconds: 3, oscillation(amplitude, hz, axis: yaw)) == [.doubleShake])
        #expect(gestures(seconds: 3, dips(amplitude * 1.3, hz, cycles: 2, axis: pitch)) == [.doubleNod])
    }

    @Test func toleratesSomeOffAxisMotion() {
        let tilted = simd_normalize(SIMD3<Double>(1, 0.25, 0.15))
        #expect(gestures(seconds: 3, oscillation(12, 2.5, axis: tilted)) == [.doubleNod])
    }

    @Test(arguments: [pitch, yaw])
    func singleNodOrShake(axis: SIMD3<Double>) {
        for hz in [1.8, 2.5, 3.5] {
            #expect(gestures(seconds: 3, dips(20, hz, cycles: 1, axis: axis)).isEmpty)
            #expect(gestures(seconds: 3, oscillation(12, hz, cycles: 1, axis: axis)).isEmpty)
        }
    }

    @Test func lookingBetweenMonitors() {
        // Out and back across two monitors, pausing on each.
        let looks = [turn(35, at: 0.2, over: 0.4, axis: yaw), turn(-35, at: 1.0, over: 0.4, axis: yaw),
                     turn(35, at: 1.8, over: 0.4, axis: yaw), turn(-35, at: 2.6, over: 0.4, axis: yaw)]
        #expect(gestures(seconds: 4) { t in looks.reduce(.zero) { $0 + $1(t) } }.isEmpty)
        // Fast sweeps with no pause, far wider than a shake.
        #expect(gestures(seconds: 3, oscillation(30, 1.8, axis: yaw)).isEmpty)
        // Diagonal glances between stacked monitors.
        #expect(gestures(seconds: 3, oscillation(12, 2.5, axis: simd_normalize(pitch + yaw))).isEmpty)
        #expect(gestures(seconds: 3, oscillation(12, 2.5, axis: roll)).isEmpty)
    }

    @Test func walkingBob() {
        #expect(gestures(seconds: 20) { t in
            SIMD3(0.5 * sin(2 * .pi * 2 * t), 0.35 * sin(2 * .pi * t), 0.2 * sin(2 * .pi * t + 1))
        }.isEmpty)
    }

    @Test func slowMotion() {
        #expect(gestures(seconds: 4, turn(80, at: 0.2, over: 3, axis: yaw)).isEmpty)
        #expect(gestures(seconds: 10, oscillation(20, 0.6, cycles: 5, axis: yaw)).isEmpty)
        // Big enough and fast enough, but two cycles do not fit the window.
        #expect(gestures(seconds: 5, oscillation(15, 1.3, axis: pitch)).isEmpty)
    }

    @Test func pausedNodsAreNotADoubleNod() {
        let first = dips(18, 2.5, cycles: 1, axis: pitch)
        #expect(gestures(seconds: 3) { t in first(t) + first(t - 0.8) }.isEmpty)
    }

    @Test func onlyWhenArmed() {
        var detector = HeadGestures()
        #expect(run(&detector, seconds: 3, oscillation(12, 2.5, axis: pitch)).isEmpty)
        // Arming halfway through a gesture does not count the half already made.
        let nod = oscillation(12, 2.5, axis: pitch)
        #expect(run(&detector, seconds: 0.7, from: 10, nod).isEmpty)
        detector.isArmed = true
        #expect(run(&detector, seconds: 2, from: 10.71) { nod($0 + 0.71) }.isEmpty)
    }

    @Test func refractoryPeriod() {
        var detector = HeadGestures()
        detector.isArmed = true
        let long = oscillation(12, 2.5, cycles: 4, axis: yaw)
        #expect(run(&detector, seconds: 2, long) == [.doubleShake])
        // Allowed again once it has passed.
        #expect(run(&detector, seconds: 3, from: 4, oscillation(12, 2.5, axis: pitch)) == [.doubleNod])
    }

    @Test func gapBreaksTheRun() {
        var detector = HeadGestures()
        detector.isArmed = true
        let nod = oscillation(12, 2.5, axis: pitch)
        #expect(run(&detector, seconds: 0.7, nod).isEmpty)
        #expect(run(&detector, seconds: 1, from: 0.9) { nod($0 + 0.7) }.isEmpty)
    }
}
