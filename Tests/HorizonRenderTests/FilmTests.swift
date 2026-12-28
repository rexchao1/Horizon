import CoreGraphics
import HorizonCore
import Metal
import simd
import XCTest
@testable import HorizonRender

/// What scripts/eval.sh does with simulated glasses, without a display: the real scene, drawn by the real compositor at the
/// times a film would have caught it, judged by the same `BlinkFinder`.
class Film: XCTestCase {
    static let optics = Optics(pixelsWide: 240, pixelsHigh: 150, focal: SIMD2(2487, 2467) / 8)

    /// Bright sky, dark ground and patches: a photo as a desktop has every kind of edge.
    static func desktop(_ n: Int) -> CGImage {
        let c = CGContext(data: nil, width: 1920, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
        for y in 0..<24 { for x in 0..<40 {
            let sky = y > 9 + n * 3 - (x * 7 % 11) / 3, noise = Double((x * 31 + y * 17 + n * 5) % 13) / 13
            // The second one is dark, as an editor is beside a web page: only then is it seen which of two is in front.
            c.setFillColor(CGColor(gray: (sky ? 0.7 + noise * 0.1 : 0.2 + noise * 0.4) * (n == 1 ? 0.25 : 1), alpha: 1))
            c.fill(CGRect(x: x * 48, y: y * 50, width: 48, height: 50))
        } }
        return c.makeImage()!
    }

    /// When pictures of the film arrive. Even: one for each refresh. Otherwise as in the film of 28 December: some are missing, and
    /// some show what was there up to 25 ms before.
    enum Camera: CaseIterable { case even, uneven, slow
        func times(_ seconds: Double) -> [(at: Double, shows: Double)] {
            var result: [(Double, Double)] = [], t = 0.0, i = 0
            while t < seconds {
                switch self {
                case .even: result.append((t, t)); t += 1 / 120.0
                case .slow: result.append((t, t)); t += 1 / 60.0
                case .uneven:
                    let late = [0, 0.004, 0.011, 0.024, 0.019, 0.006, 0, 0.015][i % 8]
                    result.append((t, max(t - late, result.last?.1 ?? 0)))
                    t += [1, 1, 2, 1, 1, 1, 3, 1, 2, 1][i % 10] / 120.0
                }
                i += 1
            }
            return result
        }
    }

    private static let compositor: Compositor = {
        let c = try! Compositor()
        for key in 0..<4 { c.update(slot: key, image: desktop(key)) }
        return c
    }()
    private static let target = compositor.makeOffscreenTarget(optics: optics)!

    static func cells(_ panels: [PanelState], _ head: simd_quatd, light: Double = 1) -> [Float] {
        let b = compositor.queue.makeCommandBuffer()!
        compositor.encode(into: target, buffer: b, panels: panels.map { var p = $0; p.slot = p.picture ?? p.slot; p.opacity *= light; return p }, head: head, optics: optics)
        b.commit()
        b.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: 240 * 150 * 4), sums = [Int](repeating: 0, count: 160)
        target.getBytes(&bytes, bytesPerRow: 960, from: MTLRegionMake2D(0, 0, 240, 150), mipmapLevel: 0)
        for y in 0..<150 { for x in 0..<240 { sums[y / 15 * 16 + x / 15] += Int(bytes[(y * 240 + x) * 4 + 1]) } }
        return sums.map { Float($0) / 225 / 255 }
    }

    /// What happens at 1 s and for 0.5 s after it. `frame` tells what is seen at a time.
    func film(_ camera: Camera, _ frame: (Double) -> [Float]) -> [BlinkFinder.Event] {
        var judge = BlinkFinder(moving: true)
        for (at, shows) in camera.times(0.6) { judge.add(frame(0.9 + shows), at: at) }
        return judge.events
    }
    let straight = Angles.orientation(yawDegrees: 0, pitchDegrees: 0)
    let scene = SpatialScene(layout: MonitorLayout.presets[1], optics: Film.optics)

    func assertCalm(_ what: String, line: UInt = #line, _ frame: (Double) -> [Float]) {
        for camera in Camera.allCases {
            let found = film(camera, frame).map { "\(Int($0.time * 1000 - 100)) ms \($0.cells) cells" }
            XCTAssertEqual(found, [], "\(what), \(camera)", line: line)
        }
    }
}

/// Classes, because scripts/test.sh runs those side by side.
final class FilmFocusTests: Film {
    func testFocus() {
        var s = scene
        s.setFocus(1, head: straight, at: 0)
        s.setFocus(0, head: straight, at: 1)
        assertCalm("focus from one to another") { Self.cells(s.panels(at: $0), straight) }
        for slot in [0, 1] {
            var s = scene
            s.setFocus(slot, head: straight, at: 0)
            let before = s
            s.clearFocus(at: 1)
            assertCalm("focus on \(slot) ends") { Self.cells(($0 < 1 ? before : s).panels(at: $0), straight) }
        }
    }
}

final class FilmMoveTests: Film {
    func testLayoutAndRecentre() {
        var s = SpatialScene(layout: MonitorLayout.presets[0], optics: Self.optics)
        let before = s
        s.show(MonitorLayout.presets[1], .calm, havePictures: false, at: 1)
        assertCalm("another layout") { Self.cells(($0 < 1 ? before : s).panels(at: $0), straight) }
        let up = Angles.orientation(yawDegrees: 0, pitchDegrees: 8)
        var r = scene
        r.place(yaw: 0, pitch: 8)
        let lifted = r
        r.place(yaw: 0, pitch: 0, at: 1, over: 0.35)
        assertCalm("recentre level") { Self.cells(($0 < 1 ? lifted : r).panels(at: $0), up) }
    }
}

final class FilmFadeTests: Film {
    func testFades() {
        for over in [0.2, 0.3] {
            var up = Glide(0), down = Glide(1)
            up.go(to: 1, at: 1, over: over)
            down.go(to: 0, at: 1, over: over)
            assertCalm("fade in \(over)") { Self.cells(scene.panels(at: $0), straight, light: up.value(at: $0)) }
            assertCalm("fade out \(over)") { Self.cells(scene.panels(at: $0), straight, light: down.value(at: $0)) }
        }
    }
}

final class FilmCutTests: Film {
    /// The judge must still see the real faults of 28 December: a fade whose beginning was lost, and none at all.
    func testCutsAreFound() {
        for (late, over) in [(0.085, 0.3), (0, 0)] {
            var up = Glide(0)
            up.go(to: 1, at: 1 - late, over: over)
            for camera in Camera.allCases {
                XCTAssertFalse(film(camera) { Self.cells(scene.panels(at: $0), straight, light: $0 < 1 ? 0 : up.value(at: $0)) }.isEmpty, "\(late) \(camera)")
            }
        }
    }
}

final class FilmLookUpTests: Film {
    /// The head comes up as in the simulated glasses, and the look-away lets the monitors back with the session's own fade.
    func testLookingUpAgain() {
        func pitch(_ t: Double) -> Double { let x = max(0, t - 0.95) * 15; return -32 * (1 + x) * exp(-x) }
        var away = LookAway(), veil = Glide(0), t = 0.0, since: Double?
        while t < 2 {
            let isAway = away.update(yaw: 0, pitch: pitch(t), pitchSpeed: (pitch(t + 0.004) - pitch(t - 0.004)) / 0.008, monitors: scene.directions, usesMac: false, at: t)
            if since == nil, t > 0.95, !isAway { since = t; veil.go(to: 1, at: t, over: 0.2) }
            t += 1 / 120.0
        }
        XCTAssertLessThan(since ?? 9, 1.15)
        assertCalm("look up again") { Self.cells(scene.panels(at: $0), Angles.orientation(yawDegrees: 0, pitchDegrees: pitch($0)), light: veil.value(at: $0)) }
    }
}
