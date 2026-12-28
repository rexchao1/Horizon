import CoreMotion
import Foundation
import simd

/// One reading in head axes: +x right, +y up, −z forward.
public struct HeadMotionSample: Equatable, Sendable {
    /// Seconds since boot.
    public var time: TimeInterval
    /// rad/s.
    public var angularVelocity: SIMD3<Double>
    /// In g, pointing down: about (0, −1, 0) with the head upright if the axis mapping is right.
    public var gravity: SIMD3<Double>

    /// From Core Motion's headphone frame.
    ///
    /// Documented by Apple: `rotationRate` is in rad/s and `gravity` in g, both in the sensor's
    /// right-handed frame.
    ///
    /// Assumed, not documented for headphones and not yet checked on real AirPods: that frame has
    /// +x out of the wearer's right ear, +y forward and +z up. To check it, sit upright and confirm
    /// `gravity` is near (0, −1, 0); look up and confirm x is positive; turn left and confirm y is.
    static func headAxes(_ v: SIMD3<Double>) -> SIMD3<Double> { SIMD3(v.x, v.z, -v.y) }
}

public enum AirPodsMotionError: Error, Equatable, Sendable {
    /// This Mac cannot provide headphone motion.
    case unavailable
    case denied
    case missingUsageDescription
    case failed(String)
}

/// Head motion from AirPods, as a source for `HeadGestures`. The glasses' own sensor stays in
/// charge of tracking: earbuds shift in the ear and know nothing about where the displays are.
///
/// Stem presses need nothing from here. macOS already sends them to the playing app, and Horizon
/// leaves them alone.
@MainActor
public final class AirPodsMotion: NSObject {
    public var onSample: ((HeadMotionSample) -> Void)?
    public var onConnectionChange: ((Bool) -> Void)?
    /// Failures after `start`, including the wearer refusing the permission prompt.
    public var onError: ((AirPodsMotionError) -> Void)?
    public private(set) var isRunning = false

    /// Made on first use, so creating this object touches nothing.
    private lazy var manager: CMHeadphoneMotionManager = {
        let manager = CMHeadphoneMotionManager()
        manager.delegate = self
        return manager
    }()

    /// Reading this never prompts.
    public static var authorization: CMAuthorizationStatus { CMHeadphoneMotionManager.authorizationStatus() }

    public var isAvailable: Bool { manager.isDeviceMotionAvailable }

    /// May show the motion permission prompt.
    public func start() throws(AirPodsMotionError) {
        guard !isRunning else { return }
        guard Privacy.declares(Privacy.motion) else { throw .missingUsageDescription }
        if Self.authorization == .denied || Self.authorization == .restricted { throw .denied }
        guard isAvailable else { throw .unavailable }
        isRunning = true
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, error in
            MainActor.assumeIsolated { self?.receive(motion, error) }
        }
    }

    public func stop() {
        guard isRunning else { return }
        isRunning = false
        manager.stopDeviceMotionUpdates()
    }

    private func receive(_ motion: CMDeviceMotion?, _ error: Error?) {
        // Readings already queued when `stop` ran are dropped.
        guard isRunning else { return }
        if let error {
            stop()
            onError?(Self.authorization == .denied ? .denied : .failed(error.localizedDescription))
            return
        }
        guard let motion else { return }
        let w = motion.rotationRate, g = motion.gravity
        onSample?(HeadMotionSample(
            time: motion.timestamp,
            angularVelocity: HeadMotionSample.headAxes(SIMD3(w.x, w.y, w.z)),
            gravity: HeadMotionSample.headAxes(SIMD3(g.x, g.y, g.z))))
    }
}

extension AirPodsMotion: CMHeadphoneMotionManagerDelegate {
    public nonisolated func headphoneMotionManagerDidConnect(_ manager: CMHeadphoneMotionManager) {
        Task { @MainActor in self.onConnectionChange?(true) }
    }

    public nonisolated func headphoneMotionManagerDidDisconnect(_ manager: CMHeadphoneMotionManager) {
        Task { @MainActor in self.onConnectionChange?(false) }
    }
}
