// Adapted from Pocket XR for Mac (GPL-3.0), Sources/PocketXRCore/HeadPredictor.swift.
// https://github.com/pocket-xr/pocket-xr-mac at 1231572. Changed for Horizon, December 2026.
import Foundation
import simd

private func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double { min(max(x, lo), hi) }
private func smooth(_ x: Double) -> Double { let c = clamp(x, 0, 1); return c * c * (3 - 2 * c) }
private func toward(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ k: Double) -> SIMD3<Double> { a + (b - a) * k }
private func turned(_ q: simd_quatd, by v: SIMD3<Double>) -> simd_quatd {
    let angle = simd_length(v)
    return angle < 1e-12 ? q : (q * simd_quatd(angle: angle, axis: v / angle)).normalized
}

/// The glasses' sample times on the Mac's clock.
///
/// Samples arrive in bursts, so arrival says little about when one was taken. The glasses' clock runs steadily, so the
/// Mac's time is theirs plus an offset: the smallest seen, from the sample that waited least on the way. The offset may
/// creep up, as the two clocks differ a little, and starts again when the glasses' clock jumps.
public struct SampleClock: Sendable {
    /// Seconds of creep per sample.
    var creep = 1e-7
    var jump = 0.5
    private var offset: Double?

    public init() {}

    public mutating func toHost(_ device: Double, arrived: Double) -> Double {
        let seen = arrived - device
        if let o = offset, abs(seen - o) <= jump { offset = seen < o ? seen : o + min(creep, seen - o) } else { offset = seen }
        return device + offset!
    }

    public mutating func reset() { offset = nil }
}

/// The head pose at a display frame's light time (Pocket XR 0.5.10 to 0.5.30).
///
/// Each fused sample comes with its host time. The rate is smoothed (raw 1 kHz gyro samples carry a few degrees a
/// second of noise, which a 30 ms prediction turns into visible shake) and so is its change, the angular acceleration.
/// [predict] turns the newest orientation on by the rate, plus the acceleration's share, to the target time, never
/// further than [maxAheadMs].
public struct HeadPredictor: Sendable {
    /// The rate filter when the head moves, ms (a 106 Hz low pass). This and the next were 3 and 10, chosen for a 30 ms
    /// prediction; at 17 ms their own delay costs more than the noise they take away.
    static let rateTauMs: Double = 1.5
    static let accelTauMs: Double = 3
    static let maxAheadMs: Double = 80
    /// Angular acceleration above this (rad/s^2) is noise or a knock, not a head.
    static let maxAccel: Double = 400
    static let activityMs: Double = 300
    /// The acceleration term counts fully once the head's recent peak rate reaches this (rad/s, about 17 deg/s).
    static let accelFullRate: Double = 0.3

    // The One Euro rate filter (0.5.18): 6 Hz at rest, opening with the head's speed and acceleration to rateTauMs.
    static let euroMinHz: Double = 6
    static let euroBetaRate: Double = 40000
    static let euroRateFloor: Double = 0.002
    static let euroBetaAccel: Double = 40
    static let euroAccelFloor: Double = 2

    // The still head mode (0.5.18): under stillEnter rad/s prediction fades over stillRiseMs to stillShare of itself,
    // back in full by stillExit.
    static let stillEnter: Double = 0.0025
    static let stillExit: Double = 0.005
    static let stillShare: Double = 0.05
    static let stillRiseMs: Double = 300
    static let stillFallMs: Double = 20

    // The still blend (0.5.30): the prediction scaled by the share of it that came true. Every sample's prediction
    // blendRefMs ahead is set, once that time has passed, against the turn the gyro then made; the least squares gain
    // over the last blendTauMs (0 to 1) scales the prediction, and a move lets it go to 1 at once.
    static let blendRefMs: Double = 30
    static let blendTauMs: Double = 160
    static let blendReleaseLow: Double = 3
    static let blendReleaseHigh: Double = 6
    static let blendSpeedLow: Double = 0.1
    static let blendSpeedHigh: Double = 0.25
    static let blendCap: Int = 256
    static let blendWarmup: Int = 200
    static let turnSpeedMs: Double = 100

    var stillHead: Bool = true
    var stillBlend: Bool = true

    /// The newest sample's orientation and host time (seconds); nil before the first.
    private(set) var orientation: simd_quatd?
    private(set) var sampleTime: Double = 0

    private var rate = SIMD3<Double>(0, 0, 0)
    private var accel = SIMD3<Double>(0, 0, 0)
    private var activity: Double = 0
    private var fastRate = SIMD3<Double>(0, 0, 0)
    private var fastAccel: Double = 0
    private var stillSlide: Double = 0
    private var stillWanted: Bool = false
    /// The still head mode's weight: 0 moving, 1 still.
    private(set) var stillWeight: Double = 0
    /// The gyro's peak speed, falling away over 0.1 s, rad/s.
    private(set) var turnSpeed: Double = 0

    // The still blend's ring of predictions waiting for their turn to finish, and the gyro's integral.
    private var blendT: [Double]
    private var blendP: [SIMD3<Double>]
    private var blendI: [SIMD3<Double>]
    private var blendHead: Int = 0
    private var blendTail: Int = 0
    private var integral = SIMD3<Double>(0, 0, 0)
    private var blendMade: Double = 0
    private var blendPred: Double = 0
    private var blendWeight: Double = 0
    private var blendNow: Double = 0
    private var blendCount: Int = 0
    /// The still blend's fitted gain (0 to 1) and the share of the prediction it gives now.
    private(set) var blendGain: Double = 1
    private(set) var blendShare: Double = 1

    public init() {
        blendT = [Double](repeating: 0, count: HeadPredictor.blendCap)
        blendP = [SIMD3<Double>](repeating: SIMD3<Double>(0, 0, 0), count: HeadPredictor.blendCap)
        blendI = [SIMD3<Double>](repeating: SIMD3<Double>(0, 0, 0), count: HeadPredictor.blendCap)
    }

    /// The smoothed rate in the head's axes, rad/s.
    var angularVelocity: SIMD3<Double> { return rate }

    /// The share of the prediction the still head mode gives now (1 moving, stillShare still).
    var predictionShare: Double { return 1 - stillWeight * (1 - HeadPredictor.stillShare) }

    /// One fused sample: the orientation [q], the rate [omega] in the head's axes (rad/s), taken at [host] seconds.
    public mutating func add(_ q: simd_quatd, _ omega: SIMD3<Double>, _ host: Double) {
        let hadPose: Bool = orientation != nil
        let dtMs: Double = hadPose ? (host - sampleTime) * 1000 : 0
        let steady: Bool = hadPose && dtMs > 0 && dtMs <= 100
        if !steady {
            let speed: Double = simd_length(omega)
            rate = omega
            accel = SIMD3<Double>(0, 0, 0)
            activity = speed
            fastRate = omega
            fastAccel = 0
            stillSlide = 0
            stillWanted = false
            stillWeight = 0
            turnSpeed = speed
            blendClear()
        } else {
            // The rate through the open filter and its change, which open the One Euro filter.
            let kf: Double = dtMs / (HeadPredictor.rateTauMs + dtMs)
            let nextFast: SIMD3<Double> = toward(fastRate, omega, kf)
            let fastChange: Double = simd_length(nextFast - fastRate) * (1000 / dtMs)
            fastAccel += (fastChange - fastAccel) * (dtMs / (HeadPredictor.accelTauMs + dtMs))
            fastRate = nextFast

            let k: Double = dtMs / (rateTau() + dtMs)
            let next: SIMD3<Double> = toward(rate, omega, k)
            let change: SIMD3<Double> = (next - rate) * (1000 / dtMs)
            let ka: Double = dtMs / (HeadPredictor.accelTauMs + dtMs)
            accel = toward(accel, change, ka)
            let accelLength: Double = simd_length(accel)
            if accelLength > HeadPredictor.maxAccel { accel = accel * (HeadPredictor.maxAccel / accelLength) }
            rate = next
            activity = max(simd_length(rate), activity * exp(-dtMs / HeadPredictor.activityMs))
            turnSpeed = max(simd_length(omega), turnSpeed * exp(-dtMs / HeadPredictor.turnSpeedMs))
            if stillHead { stillStep(dtMs) } else { stillWeight = 0 }
            if stillBlend { blendStep(omega, host, dtMs) }
        }
        orientation = q
        sampleTime = host
    }

    /// The orientation at [target] (host seconds), or nil before the first sample.
    public func predict(_ target: Double) -> simd_quatd? {
        guard let q = orientation else { return nil }
        let dt: Double = clamp(target - sampleTime, 0, HeadPredictor.maxAheadMs / 1000)
        if dt <= 0 { return q }
        let share: Double = stillHead ? predictionShare : 1
        let blend: Double = stillBlend ? blendShare : 1
        let scale: Double = share * blend
        let whole: SIMD3<Double> = classicStep(dt)
        let step = SIMD3<Double>(whole.x * scale, whole.y * scale, whole.z * scale)
        return turned(q, by: step)
    }

    public mutating func reset() {
        orientation = nil
        sampleTime = 0
        rate = SIMD3<Double>(0, 0, 0)
        accel = SIMD3<Double>(0, 0, 0)
        activity = 0
        fastRate = SIMD3<Double>(0, 0, 0)
        fastAccel = 0
        stillSlide = 0
        stillWanted = false
        stillWeight = 0
        turnSpeed = 0
        blendClear()
    }

    /// The rate filter's time constant for this step, ms: the One Euro rule.
    private func rateTau() -> Double {
        let overRate: Double = max(0, simd_length(fastRate) - HeadPredictor.euroRateFloor)
        let overAccel: Double = max(0, fastAccel - HeadPredictor.euroAccelFloor)
        let speed: Double = HeadPredictor.euroBetaRate * overRate + HeadPredictor.euroBetaAccel * overAccel
        let openHz: Double = 1000 / (2 * Double.pi * HeadPredictor.rateTauMs)
        let hz: Double = clamp(HeadPredictor.euroMinHz + speed, HeadPredictor.euroMinHz, openHz)
        return 1000 / (2 * Double.pi * hz)
    }

    /// The still head weight. The filtered rate decides with hysteresis whether the head is still; the weight slides
    /// toward that over stillRiseMs (in) or stillFallMs (out), and a move on the fast rate takes it down at once,
    /// smoothly from stillEnter to none left at stillExit.
    private mutating func stillStep(_ dtMs: Double) {
        let slow: Double = simd_length(rate)
        if slow <= HeadPredictor.stillEnter {
            stillWanted = true
        } else if slow >= HeadPredictor.stillExit {
            stillWanted = false
        }
        if stillWanted {
            stillSlide += (1 - stillSlide) * (dtMs / (HeadPredictor.stillRiseMs + dtMs))
        } else {
            stillSlide *= 1 - dtMs / (HeadPredictor.stillFallMs + dtMs)
        }
        let band: Double = HeadPredictor.stillExit - HeadPredictor.stillEnter
        let gate: Double = 1 - smooth((simd_length(fastRate) - HeadPredictor.stillEnter) / band)
        stillWeight = min(stillSlide, gate)
    }

    /// Rate integration with the acceleration's share: angle = w t + a w' t^2 / 2.
    private func classicStep(_ dt: Double) -> SIMD3<Double> {
        let accelShare: Double = clamp(activity / HeadPredictor.accelFullRate, 0, 1)
        return rate * dt + accel * (accelShare * dt * dt / 2)
    }

    private mutating func blendClear() {
        blendHead = 0
        blendTail = 0
        integral = SIMD3<Double>(0, 0, 0)
        blendMade = 0
        blendPred = 0
        blendWeight = 0
        blendNow = 0
        blendCount = 0
        blendGain = 1
        blendShare = 1
    }

    /// One sample of the still blend, after the filters have the sample.
    private mutating func blendStep(_ omega: SIMD3<Double>, _ host: Double, _ dtMs: Double) {
        let cap: Int = HeadPredictor.blendCap
        let refS: Double = HeadPredictor.blendRefMs / 1000
        integral += omega * (dtMs / 1000)
        let k: Double = dtMs / (HeadPredictor.blendTauMs + dtMs)
        while blendTail != blendHead && blendT[blendTail] + refS <= host {
            let p: SIMD3<Double> = blendP[blendTail]
            let turned: SIMD3<Double> = integral - blendI[blendTail]
            let made: Double = turned.x * p.x + turned.y * p.y + turned.z * p.z
            let pp: Double = p.x * p.x + p.y * p.y + p.z * p.z
            blendMade += (made - blendMade) * k
            blendPred += (pp - blendPred) * k
            blendWeight += (1 - blendWeight) * k
            blendCount += 1
            blendTail = (blendTail + 1) % cap
        }
        // Before 0.2 s of finished turns the gain is not trusted: 1.
        if blendCount < HeadPredictor.blendWarmup || blendPred <= 1e-18 {
            blendGain = 1
        } else {
            blendGain = clamp(blendMade / blendPred, 0, 1)
        }
        let now: SIMD3<Double> = classicStep(refS)
        blendT[blendHead] = host
        blendP[blendHead] = now
        blendI[blendHead] = integral
        blendHead = (blendHead + 1) % cap
        if blendHead == blendTail { blendTail = (blendTail + 1) % cap }
        blendNow = now.x * now.x + now.y * now.y + now.z * now.z
        blendShare = blendShareNow()
    }

    /// The fitted gain, let go to 1 by a move (the prediction against its own recent size, or the gyro's peak).
    private func blendShareNow() -> Double {
        let rms: Double = blendWeight > 0 ? (blendPred / blendWeight).squareRoot() : 0
        let z: Double = rms > 0 ? blendNow.squareRoot() / rms : Double.greatestFiniteMagnitude
        let low: Double = HeadPredictor.blendReleaseLow
        let high: Double = HeadPredictor.blendReleaseHigh
        let byPrediction: Double = smooth((z - low) / (high - low))
        let speedBand: Double = HeadPredictor.blendSpeedHigh - HeadPredictor.blendSpeedLow
        let bySpeed: Double = smooth((turnSpeed - HeadPredictor.blendSpeedLow) / speedBand)
        return blendGain + (1 - blendGain) * max(byPrediction, bySpeed)
    }
}
