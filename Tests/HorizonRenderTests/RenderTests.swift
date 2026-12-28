import CoreGraphics
import HorizonCore
import simd
import XCTest
@testable import HorizonRender

final class RenderTests: XCTestCase {
    func solid(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGImage {
        let c = CGContext(data: nil, width: 1920, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
        c.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: 1920, height: 1200))
        return c.makeImage()!
    }

    func render(_ c: Compositor, _ panels: [PanelState], _ head: simd_quatd) throws -> (Int, (Int, Int) -> [UInt8]) {
        let target = try XCTUnwrap(c.makeOffscreenTarget(optics: .xreal1S))
        let b = try XCTUnwrap(c.queue.makeCommandBuffer())
        let n = c.encode(into: target, buffer: b, panels: panels, head: head, optics: .xreal1S)
        b.commit()
        b.waitUntilCompleted()
        return (n, { x, y in
            var p = [UInt8](repeating: 0, count: 4)
            target.getBytes(&p, bytesPerRow: 1920 * 4, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
            return p  // BGRA
        })
    }

    func testMonitorsAppearWhereTheLayoutSays() throws {
        let c = try Compositor()
        c.update(slot: 0, image: solid(1, 0, 0))
        c.update(slot: 2, image: solid(0, 0, 1))
        c.update(slot: 3, image: solid(0, 1, 0))
        let panels = SpatialScene(layout: MonitorLayout.presets[1], optics: .xreal1S).panels(at: 0)
        // Between centre and right: red on the left of the view, blue on the right, a gap between.
        var (n, pixel) = try render(c, panels, Angles.orientation(yawDegrees: 23.5, pitchDegrees: 0))
        XCTAssertEqual(n, 2)
        XCTAssertGreaterThan(pixel(400, 600)[2], 200)
        XCTAssertGreaterThan(pixel(1500, 600)[0], 200)
        XCTAssertLessThan(pixel(960, 600).prefix(3).max()!, 40)
        // Looking up between centre and top: green above.
        (n, pixel) = try render(c, panels, Angles.orientation(yawDegrees: 0, pitchDegrees: 15.5))
        XCTAssertGreaterThan(pixel(960, 200)[1], 200)
        XCTAssertGreaterThan(pixel(960, 1000)[2], 200)
        // Behind: nothing drawn.
        (n, pixel) = try render(c, panels, Angles.orientation(yawDegrees: 180, pitchDegrees: 0))
        XCTAssertEqual(n, 0)
    }

    func testFocusedMonitorIsPixelExact() throws {
        let c = try Compositor()
        let picture = RehearsalPicture.make(slot: 0)
        c.update(slot: 0, image: picture)
        var scene = SpatialScene(layout: MonitorLayout.presets[0], optics: .xreal1S)
        scene.setFocus(0, head: Angles.orientation(yawDegrees: 0, pitchDegrees: 0), at: 0)
        let (_, pixel) = try render(c, scene.panels(at: 1), Angles.orientation(yawDegrees: 0, pitchDegrees: 0))
        // One-point line pairs survive only if monitor pixels land on glasses pixels, upright.
        let row = (1084..<1184).map { Int(pixel($0, 1200 - 730)[1]) }
        let contrast = zip(row, row.dropFirst()).map { abs($0 - $1) }.min()!
        XCTAssertGreaterThan(contrast, 180)
    }

    func testUploadsChangeVersionOnly() throws {
        let c = try Compositor()
        let v = c.version
        c.update(slot: 0, image: solid(1, 1, 1))
        XCTAssertEqual(c.version, v + 1)
        c.removeAllPictures()
        XCTAssertEqual(try render(c, SpatialScene(layout: MonitorLayout.presets[0], optics: .xreal1S).panels(at: 0), simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)).0, 0)
    }
}
