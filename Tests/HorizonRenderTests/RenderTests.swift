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

    private let ahead = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)

    private func draw(_ c: Compositor, _ panels: [PanelState], head: simd_quatd, scan: ScanOut? = nil, comfort: Comfort = Comfort()) throws -> [UInt8] {
        let target = try XCTUnwrap(c.makeOffscreenTarget(optics: .xreal1S)), b = try XCTUnwrap(c.queue.makeCommandBuffer())
        c.encode(into: target, buffer: b, panels: panels, head: head, optics: .xreal1S, enhance: 1, scanOut: scan, comfort: comfort)
        b.commit()
        b.waitUntilCompleted()
        var all = [UInt8](repeating: 0, count: 1920 * 1200 * 4)
        target.getBytes(&all, bytesPerRow: 7680, from: MTLRegionMake2D(0, 0, 1920, 1200), mipmapLevel: 0)
        return all
    }

    /// Each row must look as if the whole picture had been drawn for the head at that row's time.
    func testEachRowIsDrawnForItsOwnHead() throws {
        let c = try Compositor()
        c.update(slot: 0, image: solid(1, 1, 1))
        var small = SpatialScene(layout: MonitorLayout.presets[0], optics: .xreal1S).panels(at: 0)
        small[0].width = 0.9
        // Half a degree each way: a head turning at 120° a second.
        let first = Angles.orientation(yawDegrees: -0.5, pitchDegrees: -0.2), last = Angles.orientation(yawDegrees: 0.5, pitchDegrees: 0.2)
        func leftEdge(_ p: [UInt8], _ y: Int) -> Double {
            let row = (0..<960).map { Double(p[(y * 1920 + $0) * 4 + 1]) / 255 }
            return 960 - row.reduce(0, +)
        }
        for k in [1.0, -1, 0] {
            let picture = try draw(c, small, head: first, scan: ScanOut(headAtLastRow: last, strength: k))
            for y in [200, 600, 1000] {
                let head = simd_slerp(first, last, 0.5 + k * ((Double(y) + 0.5) / 1200 - 0.5))
                XCTAssertEqual(leftEdge(picture, y), leftEdge(try draw(c, small, head: head), y), accuracy: 0.1, "row \(y), strength \(k)")
            }
        }
    }

    func testOpacityLetsWhatIsBehindThrough() throws {
        let c = try Compositor()
        c.update(slot: 0, image: solid(1, 0, 0))
        c.update(slot: 1, image: solid(0, 0, 1))
        var two = SpatialScene(layout: MonitorLayout.presets[0], optics: .xreal1S).panels(at: 0)
        two.append(two[0])
        two[1].slot = 1
        two[1].opacity = 0.5
        let i = (600 * 1920 + 960) * 4
        var p = try draw(c, two, head: ahead)
        // Half the light of each: 188 in sRGB.
        XCTAssertEqual(Int(p[i]), 188, accuracy: 2)
        XCTAssertEqual(Int(p[i + 2]), 188, accuracy: 2)
        two[1].opacity = 0
        p = try draw(c, two, head: ahead)
        XCTAssertEqual([p[i], p[i + 2]], [0, 255])
    }

    func testSoftWhiteLeavesDarkWindowsAlone() throws {
        let c = try Compositor(), i = (600 * 1920 + 960) * 4
        let panels = SpatialScene(layout: MonitorLayout.presets[0], optics: .xreal1S).panels(at: 0)
        func shown(_ v: CGFloat, _ comfort: Comfort) throws -> [Int] {
            c.update(slot: 0, image: solid(v, v, v))
            return try draw(c, panels, head: ahead, comfort: comfort)[i..<i + 3].map(Int.init)
        }
        // Nothing asked for: every grey exactly as the Mac drew it, in spite of the grain against banding.
        for v in [0, 3, 30, 128, 255] { XCTAssertEqual(try shown(CGFloat(v) / 255, Comfort()), [v, v, v]) }
        let soft = Comfort(white: 0.6)
        XCTAssertEqual(try shown(1, soft)[1], 203, accuracy: 2)
        XCTAssertEqual(try shown(0.5, soft)[1], 128, accuracy: 1)
        let warm = try shown(1, Comfort(warmth: 1))
        XCTAssertEqual(warm[2], 255)
        XCTAssertLessThan(warm[0], warm[1])
    }

    /// A dimmed dark gradient has shades between two steps of the 8 bits; on average they must come out, or it bands.
    func testDimmedGreysKeepTheirShade() throws {
        let c = try Compositor()
        var panels = SpatialScene(layout: MonitorLayout.presets[0], optics: .xreal1S).panels(at: 0)
        panels[0].brightness = 0.7
        func light(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        func shade(_ l: Double) -> Double { l <= 0.0031308 ? l * 12.92 : 1.055 * pow(l, 1 / 2.4) - 0.055 }
        for v in stride(from: 12, to: 60, by: 3) {
            c.update(slot: 0, image: solid(Double(v) / 255, Double(v) / 255, Double(v) / 255))
            let p = try draw(c, panels, head: ahead)
            var sum = 0
            for y in 500..<600 { for x in 900..<1000 { sum += Int(p[(y * 1920 + x) * 4 + 1]) } }
            XCTAssertEqual(Double(sum) / 10_000, shade(light(Double(v) / 255) * 0.7) * 255, accuracy: 0.25, "grey \(v)")
        }
    }

    /// The picture against `PanelState.hit`: what is lit, and which part of the monitor is seen there, also row by row.
    func testABentOrLeaningMonitorIsDrawnWhereALookMeetsIt() throws {
        let c = try Compositor(), space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ramp = CGContext(data: nil, width: 1920, height: 1200, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
        for x in 0..<240 { ramp.setFillColor(CGColor(srgbRed: 0.2 + 0.75 * Double(x) / 240, green: 1, blue: 1, alpha: 1)); ramp.fill(CGRect(x: x * 8, y: 0, width: 8, height: 1200)) }
        c.update(slot: 0, image: ramp.makeImage()!)
        for layout in [MonitorLayout.one, .ultrawide] { for (curve, lean) in [(0.5, 0.0), (1, 0), (0, 20), (0, -20), (1, 20), (0.5, -20)] {
            let scene = SpatialScene(layout: layout.bent(curve).leaning(lean), optics: .xreal1S)
            let panels = scene.panels(at: 0), first = Angles.orientation(yawDegrees: 24, pitchDegrees: 4), last = Angles.orientation(yawDegrees: 24.6, pitchDegrees: 4.2)
            let picture = try draw(c, panels, head: first, scan: ScanOut(headAtLastRow: last, strength: 1))
            var lit = 0, wrong = 0
            for y in stride(from: 5, to: 1200, by: 23) { for x in stride(from: 5, to: 1920, by: 23) {
                let t = Optics.xreal1S.halfTangents, head = simd_slerp(first, last, (Double(y) + 0.5) / 1200)
                func look(_ dx: Double, _ dy: Double) -> SIMD2<Double>? {
                    panels[0].hit(head.act(SIMD3(((Double(x) + 0.5 + dx) / 960 - 1) * t.x, (1 - (Double(y) + 0.5 + dy) / 600) * t.y, -1)))
                }
                // Not at the edge itself, which is soft.
                let around = [look(-4, -4), look(4, -4), look(-4, 4), look(4, 4)].compactMap { $0 }.count, i = (y * 1920 + x) * 4
                if around == 0 { if picture[i + 1] > 60 { wrong += 1 } }
                if around == 4, let h = look(0, 0), abs(h.x) < 0.48, abs(h.y) < 0.48 {
                    lit += 1
                    if picture[i + 1] < 250 || abs(Double(picture[i + 2]) / 255 - 0.2 - 0.75 * (h.x + 0.5)) > 0.012 { wrong += 1 }
                }
            } }
            XCTAssertGreaterThan(lit, 500, layout.name)
            XCTAssertEqual(wrong, 0, "\(layout.name) at \(curve), leaning \(lean)")
        } }
    }

    func testTransparencyTakesTheSameLightFromEverythingAndHidesWhatIsBehind() throws {
        let c = try Compositor(), i = (600 * 1920 + 960) * 4
        func light(_ v: UInt8) -> Double { let s = Double(v) / 255; return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4) }
        var panels = SpatialScene(layout: MonitorLayout.presets[0], optics: .xreal1S).panels(at: 0)
        for white in [1.0, 0.6] { for grey in [0.4, 1.0] {
            c.update(slot: 0, image: solid(grey, grey, grey))
            let full = light(try draw(c, panels, head: ahead, comfort: Comfort(white: white))[i])
            for t in [0.3, 0.7, 1] {
                let kept = pow(1 - min(t, Comfort.clearest), 2)
                XCTAssertEqual(light(try draw(c, panels, head: ahead, comfort: Comfort(white: white, transparency: t))[i]), full * kept, accuracy: 0.006, "\(grey) \(white) \(t)")
            }
        } }
        panels.append(panels[0])
        panels[1].slot = 1
        c.update(slot: 0, image: solid(1, 0, 0))
        c.update(slot: 1, image: solid(0, 0, 1))
        XCTAssertEqual(try draw(c, panels, head: ahead, comfort: Comfort(transparency: 0.7))[i + 2], 0)
    }

    /// The smaller levels are made only when a monitor is drawn from them; it must never show without them, nor with old ones.
    func testSmallerLevelsAreThereWhenNeeded() throws {
        let c = try Compositor(), optics = Optics.xreal1S
        func middle(width: Double, enhance: Double) throws -> [UInt8] {
            let p = SpatialScene(layout: MonitorLayout(name: "", placements: [Placement(slot: 0, yaw: 0, pitch: 0, width: width)]), optics: optics).panels(at: 0)
            let t = try XCTUnwrap(c.makeOffscreenTarget(optics: optics)), b = try XCTUnwrap(c.queue.makeCommandBuffer())
            c.encode(into: t, buffer: b, panels: p, head: Angles.orientation(yawDegrees: 0, pitchDegrees: 0), optics: optics, enhance: enhance)
            b.commit()
            b.waitUntilCompleted()
            var out = [UInt8](repeating: 0, count: 4)
            t.getBytes(&out, bytesPerRow: optics.pixelsWide * 4, from: MTLRegionMake2D(960, 600, 1, 1), mipmapLevel: 0)
            return out
        }
        // Large and enhanced reads the picture itself; tiny, or not enhanced, the levels. Each picture is another colour.
        for (n, (width, enhance)) in [(1.2, 1.0), (0.2, 1), (0.2, 1), (1.2, 1), (0.2, 0), (0.2, 0), (1.2, 1), (1.2, 1), (0.2, 1)].enumerated() {
            let green = n % 2 == 0
            c.update(slot: 0, image: solid(green ? 0 : 1, green ? 1 : 0, 0))
            let p = try middle(width: width, enhance: enhance)
            XCTAssertGreaterThan(p[green ? 1 : 2], 240, "picture \(n)")
            XCTAssertLessThan(p[green ? 2 : 1], 15, "picture \(n)")
        }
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
