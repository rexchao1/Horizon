import Foundation
import simd

/// What the glasses can show. World axes everywhere: +x right, +y up, −z forward.
public struct Optics: Equatable, Sendable {
    public var pixelsWide: Int
    public var pixelsHigh: Int
    /// Focal lengths in pixels. Too short a focal length and monitors drift along with every turn of the head.
    public var focal: SIMD2<Double>

    public init(pixelsWide: Int, pixelsHigh: Int, focal: SIMD2<Double>) {
        self.pixelsWide = pixelsWide
        self.pixelsHigh = pixelsHigh
        self.focal = focal
    }

    /// The factory's figures of one 1S: 42.2° × 27.3°, 49° diagonal, not the advertised 52°. The connected glasses' own replace them.
    public static let xreal1S = Optics(pixelsWide: 1920, pixelsHigh: 1200, focal: SIMD2(2487, 2467))

    /// The calibration counts in the glasses' own pixels.
    public init(_ c: GlassesCalibration) {
        self.init(pixelsWide: 1920, pixelsHigh: 1200, focal: c.focal * (1920 / Double(c.pixels.x)))
    }

    /// The same picture shown by the glasses at another size, in percent of the view (their Screen Size). Monitors would otherwise follow every turn by the difference.
    public func shown(percent: Int) -> Optics { Optics(pixelsWide: pixelsWide, pixelsHigh: pixelsHigh, focal: focal * (100 / Double(min(max(percent, 50), 200)))) }

    /// The glasses' ultrawide picture, which their chip holds still. Drawn flat, so the focal length only sets the scale.
    public static func canvas(wide: Int, high: Int) -> Optics { Optics(pixelsWide: wide, pixelsHigh: high, focal: SIMD2(1554, 1554)) }

    /// Tangents of half the horizontal and vertical field of view.
    public var halfTangents: SIMD2<Double> { SIMD2(Double(pixelsWide), Double(pixelsHigh)) / 2 / focal }

    public var horizontalFOVDegrees: Double { atan(halfTangents.x) * 360 / .pi }
    public var verticalFOVDegrees: Double { atan(halfTangents.y) * 360 / .pi }

    /// Width at which one monitor point lands on one glasses pixel, looking straight at it.
    public func pixelExactWidth(distance: Double, pointsWide: Int) -> Double {
        2 * distance * halfTangents.x * Double(pointsWide) / Double(pixelsWide)
    }

    /// Width that exactly fills the view, which is pixel-exact for a 1920-point monitor.
    public func fillingWidth(distance: Double) -> Double { 2 * distance * halfTangents.x }

    /// Reverse-free, zero-to-one depth projection for Metal.
    public func projection(near: Double = 0.05, far: Double = 100) -> simd_double4x4 {
        let t = halfTangents
        return simd_double4x4(columns: (
            SIMD4(1 / t.x, 0, 0, 0),
            SIMD4(0, 1 / t.y, 0, 0),
            SIMD4(0, 0, far / (near - far), -1),
            SIMD4(0, 0, near * far / (near - far), 0)
        ))
    }
}

public enum Angles {
    /// Yaw right is positive, pitch up is positive: how people describe where a monitor is.
    public static func orientation(yawDegrees: Double, pitchDegrees: Double) -> simd_quatd {
        simd_quatd(angle: -yawDegrees * .pi / 180, axis: SIMD3(0, 1, 0))
            * simd_quatd(angle: pitchDegrees * .pi / 180, axis: SIMD3(1, 0, 0))
    }

    public static func yawPitch(of q: simd_quatd) -> (yaw: Double, pitch: Double) {
        let f = q.act(SIMD3(0, 0, -1))
        return (atan2(f.x, -f.z) * 180 / .pi, asin(max(-1, min(1, f.y))) * 180 / .pi)
    }

    public static func wrap(_ degrees: Double) -> Double {
        let r = (degrees + 180).truncatingRemainder(dividingBy: 360)
        return (r < 0 ? r + 360 : r) - 180
    }

    public static func between(_ a: simd_quatd, _ b: simd_quatd) -> Double {
        2 * acos(min(1, abs(simd_dot(a.vector, b.vector)))) * 180 / .pi
    }
}
