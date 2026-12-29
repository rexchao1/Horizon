import CoreGraphics
@testable import HorizonCore
import Metal
import QuartzCore
import XCTest
import simd
@testable import HorizonRender

/// The output that macOS places (`PlacedOutput`), drawn by macOS's own renderer offscreen and compared with today's drawing.
final class PlacedTests: XCTestCase {
    private let optics = Optics.xreal1S

    /// Lines and blocks, nothing symmetrical, so that a mirrored or turned picture cannot pass.
    private func page() -> CGImage {
        let c = CGContext(data: nil, width: 1920, height: 1200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
        c.setFillColor(CGColor(gray: 0.15, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 1920, height: 1200))
        for i in 0..<60 {
            c.setFillColor(CGColor(srgbRed: Double(i % 7) / 7, green: Double(i % 5) / 5, blue: Double(i % 3) / 3, alpha: 1))
            c.fill(CGRect(x: (i * 397) % 1800, y: (i * 211) % 1100, width: 20 + i * 3, height: 8 + i))
        }
        return c.makeImage()!
    }
    private func made() throws -> (Compositor, PlacedPicture, [PanelState]) {
        let c = try Compositor()
        for slot in 0..<4 { c.update(slot: slot, image: page()) }
        let s = SpatialScene(layout: MonitorLayout.threeAndTop.bent(0.5), optics: optics)
        return (c, try XCTUnwrap(PlacedPicture(c, optics: optics)), s.panels(at: 0))
    }
    private func today(_ c: Compositor, _ p: [PanelState], _ head: simd_quatd, _ rows: (first: simd_quatd, scan: ScanOut)? = nil, note: Double = 0) -> [UInt8] {
        let t = c.makeOffscreenTarget(optics: optics)!, b = c.queue.makeCommandBuffer()!
        c.encode(into: t, buffer: b, panels: p, head: rows?.first ?? head, optics: optics, noteOpacity: note, scanOut: rows?.scan)
        b.commit()
        b.waitUntilCompleted()
        var out = [UInt8](repeating: 0, count: 1920 * 1200 * 4)
        t.getBytes(&out, bytesPerRow: 1920 * 4, from: MTLRegionMake2D(0, 0, 1920, 1200), mipmapLevel: 0)
        return out
    }
    private func difference(_ a: [UInt8], _ b: [UInt8]) -> (worst: Int, mean: Double) {
        var worst = 0, sum = 0
        for i in stride(from: 0, to: a.count, by: 4) { for k in 0..<3 { let d = abs(Int(a[i + k]) - Int(b[i + k])); worst = max(worst, d); sum += d } }
        return (worst, Double(sum) / Double(a.count / 4 * 3))
    }
    private func turn(_ refreshes: Double) -> simd_quatd {
        simd_quatd(angle: 0.02 * refreshes, axis: simd_normalize(SIMD3(0.4, 1, 0.3))) * Angles.orientation(yawDegrees: 14, pitchDegrees: 5)
    }

    /// On time nothing is moved or filtered: what the glasses get is today's picture, wherever near its refresh macOS asks.
    func testOnTimeItIsTodaysPicture() throws {
        let (c, placed, panels) = try made(), head = turn(0), rows = (first: turn(-0.5), scan: ScanOut(headAtLastRow: turn(0.5), strength: 1))
        c.setNote(NoteCard.make(title: "Look left", detail: "Your monitors are there.", isUrgent: false))
        let path = PicturePath(drawnFor: head, optics: optics, head: turn)
        let want = today(c, panels, head, rows, note: 1)
        XCTAssertGreaterThan(want.reduce(0) { $0 + Int($1) }, 100_000_000, "there is something to compare")
        for at in [-0.45, 0, 0.45] {
            let got = placed.bytes(panels: panels, drawnFor: head, path: path, at: at, scanOut: rows, noteOpacity: 1), d = difference(got, want)
            let ca = difference(got, placed.drawn).worst, off = stride(from: 0, to: got.count, by: 4).filter { abs(Int(got[$0 + 1]) - Int(want[$0 + 1])) > 3 }.count
            XCTAssertEqual(ca, 0, "Core Animation must pass on every byte as Metal drew it, at \(at)")
            // The margin moves the corners of the drawing's bands by a hair, and the grain with them.
            XCTAssertLessThanOrEqual(d.worst, 12, "at \(at)")
            XCTAssertLessThan(off, 500, "at \(at)")
        }
    }

    /// Late, it is moved to where a picture drawn for that later head would have been.
    func testLateItIsWhereItBelongs() throws {
        let (c, placed, panels) = try made(), slow = { (k: Double) in self.turn(k * 0.5) }, path = PicturePath(drawnFor: slow(0), optics: optics, head: slow)
        for late in [-1.0, 1, 2] {
            let got = placed.bytes(panels: panels, drawnFor: slow(0), path: path, at: late)
            let right = difference(got, today(c, panels, slow(late))).mean, stayed = difference(got, today(c, panels, slow(0))).mean
            XCTAssertLessThan(right, stayed / 5, "\(late) refreshes late")
        }
    }

    /// A hand-over that never comes: slower, then at rest, and it never shows the picture's edge.
    func testItComesToRestInsideItsMargin() {
        for speed in [0.2, 1, 4.0] {
            let head = { (k: Double) in self.turn(k * speed) }, p = PicturePath(drawnFor: head(0), optics: optics, head: head)
            let steps = (0..<12).map { Angles.between(p.head(late: $0), p.head(late: $0 + 1)) }
            XCTAssertEqual(steps[6], 0, accuracy: 0.02)
            for (a, b) in zip(steps.dropFirst(), steps.dropFirst(2)) { XCTAssertLessThanOrEqual(b, a + 0.02) }
            for k in -1..<12 { XCTAssertLessThanOrEqual(PicturePath.shift(from: head(0), to: p.head(late: k), optics), Double(PicturePath.margin) + 1.5) }
        }
        XCTAssertTrue(PicturePath(drawnFor: turn(0), optics: optics, head: nil).isStill)
    }

    /// Only the part of the margin that the path can show is drawn, so a page that fills the view must fill it at every step too.
    func testWhatIsLeftOutNeverComesIntoView() throws {
        let c = try Compositor(), placed = try XCTUnwrap(PlacedPicture(c, optics: optics)), white = CGContext(data: nil, width: 64, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
        white.setFillColor(CGColor(gray: 1, alpha: 1)); white.fill(CGRect(x: 0, y: 0, width: 64, height: 40))
        c.update(slot: 0, image: white.makeImage()!)
        let panels = SpatialScene(layout: MonitorLayout(name: "", placements: [Placement(slot: 0, yaw: 0, pitch: 0, width: 4)]), optics: optics).panels(at: 0)
        let still = PicturePath(drawnFor: turn(0), optics: optics, head: nil).seen(), whole = (optics.pixelsWide + 192) * (optics.pixelsHigh + 192)
        XCTAssertLessThan(still.width * still.height, whole * 82 / 100, "with a still head hardly any margin")
        for (speed, axis) in [(0.05, SIMD3(0.4, 1, 0.3)), (1, SIMD3(0, 1, 0)), (1, SIMD3(1, 0, 0)), (1, SIMD3(0, 0, 1)), (-3, SIMD3(0.4, 1, 0.3))] as [(Double, SIMD3<Double>)] {
            let head = { (k: Double) in simd_quatd(angle: 0.01 * speed * k, axis: simd_normalize(axis)) }, path = PicturePath(drawnFor: head(0), optics: optics, head: head)
            for at in [-1.0, 0, 1, 2, 3, 4, 9] {
                let got = placed.bytes(panels: panels, drawnFor: head(0), path: path, at: at)
                let dark = stride(from: 0, to: got.count, by: 4).filter { got[$0 + 1] < 250 }.count
                XCTAssertEqual(dark, 0, "speed \(speed) about \(axis), \(at) refreshes late")
            }
        }
    }

    func testDrawablesAreCoreAnimationsOwn() throws {
        let l = CAMetalLayer()
        PlacedOutput.prepare(l, device: try XCTUnwrap(MTLCreateSystemDefaultDevice()))
        PlacedOutput.lay(l, over: CGRect(x: 0, y: 0, width: 960, height: 600), pixels: CGSize(width: 1920, height: 1200))
        XCTAssertTrue(l.presentsWithTransaction && l.displaySyncEnabled && l.framebufferOnly)
        XCTAssertEqual(l.drawableSize, CGSize(width: 1920 + 192, height: 1200 + 192))
        XCTAssertEqual(l.frame, CGRect(x: -48, y: -48, width: 1056, height: 696))
    }

    func testSeams() {
        func finder(_ off: Double) -> SeamFinder {
            var s = SeamFinder()
            for i in 0..<20 { s.appeared(Angles.orientation(yawDegrees: Double(i) * 0.25, pitchDegrees: 0), at: Double(i) / 120 + off, refresh: 0, period: 1.0 / 120) }
            return s
        }
        XCTAssertEqual(finder(0).share, 0)
        XCTAssertEqual(finder(-0.0004).share, 0)
        XCTAssertEqual(finder(0.002).share, 1)
        XCTAssertEqual(finder(-0.001).share, 1)
        XCTAssertEqual(finder(0.002).middleStep, 10.85, accuracy: 0.1)
    }
}
