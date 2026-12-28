import CoreGraphics
import CoreVideo
import HorizonCore
import IOSurface
import Metal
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

    func render(_ c: Compositor, _ panels: [PanelState], _ head: simd_quatd, _ optics: Optics = .xreal1S) throws -> (Int, (Int, Int) -> [UInt8]) {
        let target = try XCTUnwrap(c.makeOffscreenTarget(optics: optics))
        let b = try XCTUnwrap(c.queue.makeCommandBuffer())
        let n = c.encode(into: target, buffer: b, panels: panels, head: head, optics: optics)
        b.commit()
        b.waitUntilCompleted()
        return (n, { x, y in
            var p = [UInt8](repeating: 0, count: 4)
            target.getBytes(&p, bytesPerRow: optics.pixelsWide * 4, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
            return p  // BGRA
        })
    }

    func testUltrawideShowsTwoSideBySide() throws {
        let c = try Compositor()
        c.update(slot: 0, image: solid(1, 0, 0))
        c.update(slot: 1, image: solid(0, 0, 1))
        let canvas = Optics.canvas(wide: 3840, high: 1080)
        let (n, pixel) = try render(c, SpatialScene.widePanels([0, 1], canvas: canvas), Angles.orientation(yawDegrees: 0, pitchDegrees: 0), canvas)
        XCTAssertEqual(n, 2)
        for (x, y) in [(200, 540), (1880, 540), (1000, 3), (1000, 1076)] { XCTAssertGreaterThan(pixel(x, y)[2], 200) }
        for (x, y) in [(1960, 540), (3640, 540)] { XCTAssertGreaterThan(pixel(x, y)[0], 200) }
        for x in [90, 1920, 3750] { XCTAssertLessThan(pixel(x, 540).prefix(3).max()!, 40) }
    }

    func testMonitorsAppearWhereTheLayoutSays() throws {
        let c = try Compositor()
        c.update(slot: 0, image: solid(1, 0, 0))
        c.update(slot: 2, image: solid(0, 0, 1))
        c.update(slot: 3, image: solid(0, 1, 0))
        let panels = SpatialScene(layout: MonitorLayout.presets[1], optics: .xreal1S).panels(at: 0)
        // Between centre and right: red on the left of the view, blue on the right, a gap between.
        var (n, pixel) = try render(c, panels, Angles.orientation(yawDegrees: 22, pitchDegrees: 0))
        XCTAssertEqual(n, 2)
        XCTAssertGreaterThan(pixel(400, 600)[2], 200)
        XCTAssertGreaterThan(pixel(1500, 600)[0], 200)
        XCTAssertLessThan(pixel(960, 600).prefix(3).max()!, 40)
        // Looking up between centre and top: green above.
        (n, pixel) = try render(c, panels, Angles.orientation(yawDegrees: 0, pitchDegrees: 14.5))
        XCTAssertGreaterThan(pixel(960, 200)[1], 200)
        XCTAssertGreaterThan(pixel(960, 1000)[2], 200)
        // Behind: nothing drawn.
        (n, pixel) = try render(c, panels, Angles.orientation(yawDegrees: 180, pitchDegrees: 0))
        XCTAssertEqual(n, 0)
    }

    func testFocusedMonitorIsPixelExact() throws {
        for scale in [1, 2] { try checkPixelExact(scale: scale) }
    }

    func checkPixelExact(scale: Int) throws {
        let c = try Compositor()
        c.update(slot: 0, image: RehearsalPicture.make(slot: 0, scale: scale))
        var scene = SpatialScene(layout: MonitorLayout.presets[0], optics: .xreal1S)
        scene.setFocus(0, head: Angles.orientation(yawDegrees: 0, pitchDegrees: 0), at: 0)
        let (_, pixel) = try render(c, scene.panels(at: 1), Angles.orientation(yawDegrees: 0, pitchDegrees: 0))
        // One-point line pairs survive only if monitor pixels land on glasses pixels, upright.
        let row = (1084..<1184).map { Int(pixel($0, 1200 - 730)[1]) }
        let contrast = zip(row, row.dropFirst()).map { abs($0 - $1) }.min()!
        XCTAssertGreaterThan(contrast, 180, "at \(scale)x")
    }

    /// Captured surfaces are drawn from directly, so macOS must see each one as in use until the last draw is done.
    func testCapturedSurfaceIsHeldUntilNothingDrawsIt() throws {
        let c = try Compositor()
        func surface(_ grey: Int32) throws -> IOSurface {
            let s = try XCTUnwrap(IOSurface(properties: [.width: 1920, .height: 1200, .bytesPerElement: 4, .bytesPerRow: 7680,
                                                         .pixelFormat: kCVPixelFormatType_32BGRA]))
            s.lock(options: [], seed: nil)
            memset(s.baseAddress, grey, s.allocationSize)
            s.unlock(options: [], seed: nil)
            return s
        }
        func show(_ s: IOSurface, slot: Int) {
            var b: Unmanaged<CVPixelBuffer>?
            CVPixelBufferCreateWithIOSurface(nil, s, nil, &b)
            c.update(slot: slot, pixelBuffer: b!.takeRetainedValue())
        }
        func isReleased(_ s: IOSurface) -> Bool {
            for _ in 0..<200 where s.isInUse { usleep(5000) }
            return !s.isInUse
        }
        let first = try surface(200), second = try surface(100)
        let target = try XCTUnwrap(c.makeOffscreenTarget(optics: .xreal1S)), buffer = try XCTUnwrap(c.queue.makeCommandBuffer())
        autoreleasepool {
            show(first, slot: 0)
            // Encoded with the first picture; other pictures arrive on every monitor before it is drawn.
            c.encode(into: target, buffer: buffer, panels: SpatialScene(layout: MonitorLayout.presets[0], optics: .xreal1S).panels(at: 0),
                     head: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), optics: .xreal1S)
            for _ in 0..<3 { for slot in 0..<4 { show(second, slot: slot) } }
        }
        usleep(100_000)
        XCTAssertTrue(first.isInUse)
        buffer.commit()
        buffer.waitUntilCompleted()
        var pixel = [UInt8](repeating: 0, count: 4)
        target.getBytes(&pixel, bytesPerRow: 7680, from: MTLRegionMake2D(960, 600, 1, 1), mipmapLevel: 0)
        XCTAssertEqual(Int(pixel[1]), 200, accuracy: 1)
        XCTAssertTrue(isReleased(first))
        XCTAssertTrue(second.isInUse)
        c.removeAllPictures()
        XCTAssertTrue(isReleased(second))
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
