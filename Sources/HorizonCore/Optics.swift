import Foundation
import simd

/// What the glasses can show. World axes everywhere: +x right, +y up, −z forward.
public struct Optics: Equatable, Sendable {
    public var pixelsWide: Int
    public var pixelsHigh: Int
    public var diagonalFOVDegrees: Double

    public init(pixelsWide: Int, pixelsHigh: Int, diagonalFOVDegrees: Double) {
        self.pixelsWide = pixelsWide
        self.pixelsHigh = pixelsHigh
        self.diagonalFOVDegrees = diagonalFOVDegrees
    }

    /// Published XREAL 1S figures: 1920 × 1200 per eye, 52° diagonal.
    public static let xreal1S = Optics(pixelsWide: 1920, pixelsHigh: 1200, diagonalFOVDegrees: 52)

    /// Tangents of half the horizontal and vertical field of view.
    public var halfTangents: SIMD2<Double> {
        let diagonal = tan(diagonalFOVDegrees * .pi / 360)
        let w = Double(pixelsWide), h = Double(pixelsHigh)
        let length = (w * w + h * h).squareRoot()
        return SIMD2(diagonal * w / length, diagonal * h / length)
    }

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
