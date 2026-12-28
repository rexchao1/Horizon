import CoreGraphics
import simd
import XCTest
@testable import HorizonCore

final class OpticsAndSceneTests: XCTestCase {
    let optics = Optics.xreal1S

    func testMeasured1SFieldOfView() {
        XCTAssertEqual(optics.horizontalFOVDegrees, 42.2, accuracy: 0.1)
        XCTAssertEqual(optics.verticalFOVDegrees, 27.3, accuracy: 0.1)
    }

    func testPixelExactWidthFillsTheViewAtAnyDistance() {
        for d in [0.5, 1.6, 6] {
            let w = optics.pixelExactWidth(distance: d, pointsWide: 1920)
            XCTAssertEqual(Placement(slot: 0, yaw: 0, pitch: 0, distance: d, width: w).apparentWidthDegrees, optics.horizontalFOVDegrees, accuracy: 1e-9)
        }
    }

    func testPlacementDirectionsMatchWords() {
        let right = Angles.orientation(yawDegrees: 90, pitchDegrees: 0).act(SIMD3(0, 0, -1))
        XCTAssertEqual(right.x, 1, accuracy: 1e-9)
        let up = Angles.orientation(yawDegrees: 0, pitchDegrees: 90).act(SIMD3(0, 0, -1))
        XCTAssertEqual(up.y, 1, accuracy: 1e-9)
        let r = Angles.yawPitch(of: Angles.orientation(yawDegrees: -47, pitchDegrees: 31))
        XCTAssertEqual(r.yaw, -47, accuracy: 1e-9)
        XCTAssertEqual(r.pitch, 31, accuracy: 1e-9)
    }

    func testNoPresetIsFullyVisibleWithFourMonitors() {
        // The field of view is finite: this pins the honest claim that at most two of four fit at once.
        for layout in MonitorLayout.presets where layout.placements.count == 4 {
            let scene = SpatialScene(layout: layout, optics: optics)
            for yaw in stride(from: -90.0, through: 90, by: 5) {
                let head = Angles.orientation(yawDegrees: yaw, pitchDegrees: 0)
                let whole = scene.panels(at: 0).filter { p in
                    p.corners.allSatisfy { c in
                        let h = head.inverse.act(c)
                        return h.z < 0 && abs(h.x / -h.z) <= optics.halfTangents.x && abs(h.y / -h.z) <= optics.halfTangents.y
                    }
                }
                XCTAssertLessThanOrEqual(whole.count, 1, layout.name)
            }
        }
    }

    func testVisibilityNeverHidesSomethingInView() {
        // Brute force: sample rays through the view and check whatever they hit is called visible.
        let scene = SpatialScene(layout: MonitorLayout.presets[1], optics: optics)
        for yaw in stride(from: -180.0, to: 180, by: 7) {
            for pitch in [-50.0, -20, 0, 20, 50] {
                let head = Angles.orientation(yawDegrees: yaw, pitchDegrees: pitch)
                for panel in scene.panels(at: 0) {
                    var hit = false
                    for i in -6...6 { for j in -6...6 {
                        let ray = head.act(SIMD3(Double(i) / 6 * optics.halfTangents.x, Double(j) / 6 * optics.halfTangents.y, -1))
                        let l = panel.orientation.inverse.act(ray)
                        guard l.z < 0 else { continue }
                        let p = l * (panel.distance / -l.z)
                        if abs(p.x) < panel.width / 2, abs(p.y) < panel.height / 2 { hit = true }
                    } }
                    if hit { XCTAssertEqual(SpatialScene.visibility(of: panel, head: head, optics: optics), .visible, "yaw \(yaw) pitch \(pitch) slot \(panel.slot)") }
                }
            }
        }
    }

    func testBehindIsHidden() {
        let scene = SpatialScene(layout: MonitorLayout.presets[0], optics: optics)
        XCTAssertEqual(SpatialScene.visibility(of: scene.panels(at: 0)[0], head: Angles.orientation(yawDegrees: 180, pitchDegrees: 0), optics: optics), .hidden)
    }

    func testFocusBringsMonitorToGazePixelExactAndRestores() {
        var scene = SpatialScene(layout: MonitorLayout.presets[1], optics: optics)
        let before = scene.panels(at: 0)
        let head = Angles.orientation(yawDegrees: 20, pitchDegrees: -8)
        scene.setFocus(1, head: head, at: 10)
        let p = scene.panels(at: 11).last!
        XCTAssertEqual(p.slot, 1)
        XCTAssertEqual(p.width, optics.pixelExactWidth(distance: p.distance, pointsWide: 1920), accuracy: 1e-9)
        XCTAssertLessThan(Angles.between(p.orientation, head), 1e-4)
        XCTAssertEqual(scene.gazedSlot(head: head, at: 11), 1)
        scene.clearFocus(at: 12)
        XCTAssertNil(scene.focusedSlot)
        XCTAssertEqual(Set(scene.panels(at: 13).map(\.slot)), Set(before.map(\.slot)))
        for p in scene.panels(at: 13) { XCTAssertEqual(p, before.first { $0.slot == p.slot }) }
    }

    func testInterruptedFocusDoesNotJump() {
        var scene = SpatialScene(layout: MonitorLayout.presets[1], optics: optics)
        scene.setFocus(1, head: Angles.orientation(yawDegrees: 0, pitchDegrees: 0), at: 0)
        let a = scene.panels(at: 0.05).first { $0.slot == 1 }!
        scene.clearFocus(at: 0.05)
        let b = scene.panels(at: 0.05).first { $0.slot == 1 }!
        XCTAssertEqual(a.width, b.width, accuracy: 1e-9)
        XCTAssertLessThan(Angles.between(a.orientation, b.orientation), 1e-4)
    }

    /// Everything a frame shows, sampled 120 times a second: nothing may appear, vanish or move from one frame to the next.
    /// A monitor dissolving to the front is there twice, and counts as one with what both let through.
    func seen(_ scene: SpatialScene, at time: Double) -> [PanelState] {
        scene.panels(at: time).reduce(into: []) { all, p in
            guard let i = all.firstIndex(where: { $0.slot == p.slot && $0.picture == p.picture && $0.orientation == p.orientation }) else { return all.append(p) }
            all[i].opacity = 1 - (1 - all[i].opacity) * (1 - p.opacity)
        }
    }
    func assertCalm(_ scene: SpatialScene, from: Double, _ what: String) {
        var last = seen(scene, at: from)
        for i in 1...100 {
            let now = seen(scene, at: from + Double(i) / 120)
            for (some, others) in [(last, now), (now, last)] {
                for a in some {
                    let b = others.first { $0.picture == a.picture && Angles.between($0.orientation, a.orientation) < 4 }
                    // Nobody sees what an opaque picture of the same monitor covers.
                    if b == nil, (last + now).contains(where: { $0.slot == a.slot && $0.picture != a.picture && $0.opacity > 0.99 }) { continue }
                    XCTAssertLessThan(abs(a.opacity - (b?.opacity ?? 0)), 0.08, "\(what): \(a.picture!)")
                    guard let b else { continue }
                    XCTAssertLessThan(abs(a.width - b.width), 0.12, "\(what): \(a.picture!)")
                    XCTAssertLessThan(abs(a.brightness - b.brightness), 0.08, "\(what): \(a.picture!)")
                }
            }
            last = now
        }
    }

    func testNothingInTheSceneBlinksOrJumps() {
        var scene = SpatialScene(layout: MonitorLayout.presets[0], optics: optics)
        scene.show(MonitorLayout.presets[1], .calm, havePictures: false, at: 1)
        XCTAssertEqual(scene.panels(at: 2).map(\.slot), [0], "not before there is a picture")
        XCTAssertEqual(scene.waiting, [1, 2, 3])
        for s in 1...3 { scene.show(picture: scene.freePictureKey(s), of: s, at: 2) }
        assertCalm(scene, from: 2, "appear")
        XCTAssertEqual(scene.panels(at: 3).count, 4)
        // A different picture for the same monitor.
        let key = scene.freePictureKey(1)
        XCTAssertNotEqual(key, 1)
        scene.show(picture: key, of: 1, at: 3)
        assertCalm(scene, from: 3, "dissolve")
        XCTAssertEqual(scene.panels(at: 3.1).filter { $0.slot == 1 }.count, 2)
        XCTAssertEqual(scene.finished(at: 3.1), [])
        XCTAssertEqual(scene.finished(at: 4), [1])
        // Focus goes from one to another, and to the same one elsewhere.
        for (i, slot) in [1, 2, 2].enumerated() {
            scene.setFocus(slot, head: Angles.orientation(yawDegrees: Double(i) * 20, pitchDegrees: 0), at: 4 + Double(i) * 0.1)
            assertCalm(scene, from: 4 + Double(i) * 0.1, "focus \(i)")
        }
        // Another layout, changed again on the way.
        scene.show(MonitorLayout.presets[3], .calm, havePictures: false, at: 5)
        scene.show(MonitorLayout.presets[0], .calm, havePictures: false, at: 5.1)
        assertCalm(scene, from: 5.1, "layout")
        XCTAssertEqual(scene.panels(at: 6).map(\.slot), [0])
        XCTAssertEqual(Set(scene.finished(at: 6)), [key, 2, 3])
        // Wanted again after its real monitor went away: waits for the next one's picture.
        scene.show(MonitorLayout.presets[1], .calm, havePictures: false, at: 7)
        XCTAssertEqual(scene.panels(at: 8).map(\.slot), [0])
    }

    func testRecentringGlidesAndDraggingFollowsAtOnce() {
        var scene = SpatialScene(layout: MonitorLayout.presets[1], optics: optics)
        scene.place(yaw: 170, pitch: -10)
        scene.place(yaw: -170, pitch: 0, at: 1, over: 0.35)
        assertCalm(scene, from: 1, "recentre")
        XCTAssertEqual(Angles.yawPitch(of: scene.panels(at: 1.175).first { $0.slot == 0 }!.orientation).yaw, 180, accuracy: 0.5, "the short way round")
        var l = scene.layout
        l.placements[0].yaw += 1
        scene.show(l, .live, havePictures: false, at: 2)
        XCTAssertEqual(Angles.yawPitch(of: scene.panels(at: 2).first { $0.slot == 0 }!.orientation).yaw, -169, accuracy: 1e-6)
        l.placements[0].width *= 1.3
        scene.show(l, .live, havePictures: false, at: 3)
        assertCalm(scene, from: 3, "a jump of the slider")
    }

    func testCapturePolicyRaisesAtOnceAndLowersLater() {
        var p = CapturePolicy()
        XCTAssertEqual(p.update([0: .visible, 1: .hidden], at: 0), [0: 60, 1: 1])
        XCTAssertEqual(p.update([0: .hidden, 1: .visible], at: 1), [1: 60])
        XCTAssertEqual(p.update([0: .visible, 1: .visible], at: 1.5), [:])
        XCTAssertEqual(p.update([0: .hidden, 1: .visible], at: 2), [:])
        XCTAssertEqual(p.update([0: .hidden, 1: .visible], at: 4.9), [:])
        XCTAssertEqual(p.update([0: .hidden, 1: .visible], at: 5.1), [0: 1])
    }
}

final class ArrangementTests: XCTestCase {
    let mac = CGRect(x: 0, y: 0, width: 1728, height: 1117)

    func testEveryPresetIsConnectedAndDoesNotOverlap() {
        let external = CGRect(x: 1728, y: -200, width: 2560, height: 1440)
        for others in [[], [external]] {
            var mixed = MonitorLayout.presets
            for i in mixed.indices { for j in mixed[i].placements.indices { mixed[i].placements[j].resolution = Resolution.allCases[(i + j) % 4]; if (i + j) % 3 == 0 { mixed[i].placements[j].reshape(.ultrawide) } } }
            for layout in MonitorLayout.presets + mixed {
                let plan = Arrangement.plan(placements: layout.placements, main: mac, others: others, glasses: CGSize(width: 1920, height: 1200))
                XCTAssertEqual(plan.origins.count, layout.placements.count)
                let rects = [mac] + others + layout.placements.map { CGRect(origin: plan.origins[$0.slot]!, size: CGSize(width: $0.pointsWide, height: $0.pointsHigh)) }
                for (i, a) in rects.enumerated() { for b in rects[(i + 1)...] { XCTAssertTrue(a.intersection(b).isEmpty, layout.name) } }
                // Reachable: grow each rectangle by one point and flood fill.
                var reached: Set<Int> = [0], frontier = [0]
                while let i = frontier.popLast() {
                    for j in rects.indices where !reached.contains(j) {
                        let hit = rects[i].insetBy(dx: -1, dy: -1).intersection(rects[j])
                        if hit.width > 1 || hit.height > 1 { reached.insert(j); frontier.append(j) }
                    }
                }
                XCTAssertEqual(reached.count, rects.count, layout.name)
                // The parked glasses meet the desktop at a corner only.
                let g = CGRect(origin: plan.glasses!, size: CGSize(width: 1920, height: 1200))
                for r in rects { XCTAssertTrue(r.intersection(g).isEmpty) }
            }
        }
    }

    func testPointerFollowsWhatIsSeen() {
        let o = Arrangement.plan(placements: MonitorLayout.presets[1].placements, main: mac).origins
        // Straight up from the Mac is the monitor ahead, then the one above it; left and right are beside it.
        XCTAssertEqual(o[0]!, CGPoint(x: mac.midX - 960, y: -1200))
        XCTAssertEqual(o[3]!, CGPoint(x: o[0]!.x, y: -2400))
        XCTAssertEqual(o[1]!, CGPoint(x: o[0]!.x - 1920, y: -1200))
        XCTAssertEqual(o[2]!, CGPoint(x: o[0]!.x + 1920, y: -1200))
        // One above two sits over the seam between them.
        let p = Arrangement.plan(placements: [Placement(slot: 0, yaw: -22, pitch: 0), Placement(slot: 1, yaw: 22, pitch: 0), Placement(slot: 2, yaw: 0, pitch: 29)], main: mac).origins
        XCTAssertEqual(p[2]!.x, p[1]!.x - 960, accuracy: 60)
    }

    func testWithTheLidClosedTheMonitorAheadIsTheMainDisplay() {
        for l in MonitorLayout.presets {
            let o = Arrangement.plan(placements: l.placements, main: nil, glasses: CGSize(width: 1920, height: 1200)).origins
            XCTAssertEqual(o.values.filter { $0 == .zero }.count, 1, l.name)
        }
        XCTAssertEqual(Arrangement.plan(placements: MonitorLayout.presets[1].placements, main: nil).origins[0], .zero)
    }
}

final class PictureJudgeTests: XCTestCase {
    /// A head turning at 30°/s with a 10 Hz tremor, pictures `late` seconds behind it.
    func score(late: Double) -> PictureJudge.Score {
        func head(_ t: Double) -> simd_quatd { Angles.orientation(yawDegrees: 30 * t + 0.05 * sin(2 * .pi * 10 * t), pitchDegrees: 0) }
        var j = PictureJudge()
        for i in 0..<3000 {
            let t = Double(i) / 1000
            if i % 8 == 0 { j.drew(head(t - late), lit: t + 0.01) }
            j.really(head(t), at: t, speed: 30)
        }
        return j.score
    }
    func testOnlyWhatIsOutOfPlaceCounts() {
        let right = score(late: -0.01), late = score(late: 0)
        XCTAssertEqual(right.turningOff, 0, accuracy: 0.05)
        XCTAssertEqual(right.turningShake, 0, accuracy: 0.05)
        XCTAssertEqual(late.turningOff, 0.3 * .pi / 180 * Optics.xreal1S.focal.x, accuracy: 1)
        XCTAssertGreaterThan(late.turningShake, 0.3)
    }
}

final class BlinkFinderTests: XCTestCase {
    func events(_ value: (Double) -> Float) -> [BlinkFinder.Event] {
        var f = BlinkFinder()
        for i in 0..<120 { let t = Double(i) / 60; f.add([value(t), 0.2], at: t) }
        return f.events
    }
    func testFadesPassAndBlinksAndJumpsDoNot() {
        XCTAssertEqual(events { Float(min(1, max(0, ($0 - 0.5) / 0.4))) }, [])
        XCTAssertTrue(events { $0 > 1 && $0 < 1.04 ? 0 : 0.5 }.contains { $0.blink })
        XCTAssertEqual(events { $0 > 1 ? 0.5 : 0 }.map(\.blink), [false])
    }
    /// Stripes that slide past, starting and stopping slowly, as when the head turns.
    func testMotionPassesButACutInItDoesNot() {
        func cuts(_ change: (Int, inout [Float]) -> Void = { _, _ in }, leap: Double = 0) -> Int {
            var f = BlinkFinder(moving: true)
            for i in 0..<120 {
                let k = min(1, max(0, (Double(i) / 60 - 0.5) / 0.6)), way = k * k * (3 - 2 * k) * 8 + (i > 48 ? leap : 0)
                var cells = (0..<160).map { Float(0.5 + 0.5 * tanh(3 * sin((Double($0 % 16) + way) * 0.8))) }
                change(i, &cells)
                f.add(cells, at: Double(i) / 60)
            }
            return f.events.count
        }
        XCTAssertEqual(cuts(), 0)
        XCTAssertGreaterThan(cuts(leap: 3), 0)
        for frame in [20, 48, 110] { XCTAssertGreaterThan(cuts { i, c in if i == frame { c = c.map { _ in 0 } } }, 0, "black at \(frame)") }
        // A quarter of the picture is enough.
        XCTAssertGreaterThan(cuts { i, c in if i == 48 { for k in 0..<80 where k % 16 < 8 { c[k] = 0 } } }, 0)
        // As recorded on 28 December, brightness as a whole: the film was late now and then, and only two of these were faults.
        func recorded(_ text: String) -> Int {
            var f = BlinkFinder(moving: true)
            let shown = text.split(separator: " ").map { $0.split(separator: ":").map { Double($0)! } }
            for i in 0..<12 { f.add([Float](repeating: Float(shown[0][1]), count: 160), at: (shown[0][0] - Double(12 - i) * 8) / 1000) }
            for p in shown { f.add([Float](repeating: Float(p[1]), count: 160), at: p[0] / 1000) }
            return f.events.count
        }
        XCTAssertEqual(recorded("38:0.000 55:0.004 88:0.021 97:0.073 105:0.097 113:0.123 122:0.151 130:0.218 147:0.250 155:0.281 163:0.338 172:0.362 188:0.382 197:0.400 205:0.417 222:0.446 230:0.471 238:0.482 247:0.491"), 0, "look up again")
        XCTAssertEqual(recorded("79:0.503 96:0.503 112:0.464 129:0.418 137:0.365 154:0.304 171:0.271 187:0.197 204:0.112 212:0.065 221:0.016 229:0.000"), 0, "not cool")
        XCTAssertGreaterThan(recorded("1062:0.000 1078:0.000 1095:0.114 1112:0.175 1128:0.226 1145:0.272 1162:0.317 1178:0.357 1195:0.392 1212:0.423"), 0, "cool: the fade began before the window was there")
        XCTAssertGreaterThan(recorded("213:0.598 221:0.598 229:0.598 238:0.000 246:0.000 254:0.000"), 0, "start: black at once")
        // A fade to black passes too.
        XCTAssertEqual(cuts { i, c in let k = Float(min(1, max(0, Double(i - 40) / 15))); c = c.map { $0 * (1 - k * k * (3 - 2 * k)) } }, 0)
    }
}

final class LayoutStoreTests: XCTestCase {
    var dir: URL!
    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testFileThatCannotBeReadIsNotOverwritten() throws {
        // A folder in its place cannot be read as a file.
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("layouts.json"), withIntermediateDirectories: true)
        let s = LayoutStore(directory: dir)
        XCTAssertTrue(s.isBlocked)
        XCTAssertThrowsError(try s.save())
    }

    func testRoundTrip() throws {
        let a = LayoutStore(directory: dir)
        var l = a.duplicateSelected(name: "Mine")
        l.placements[0].yaw = 12
        a.selected = l
        try a.save()
        let b = LayoutStore(directory: dir)
        XCTAssertEqual(b.selected.name, "Mine")
        XCTAssertEqual(b.selected.placements[0].yaw, 12)
        XCTAssertEqual(b.layouts.count, MonitorLayout.gallery.count + 1)
        XCTAssertEqual(b.layouts.first { $0.id == MonitorLayout.recommended.id }, .recommended)
    }

    func testDamagedFileIsKeptAside() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{oops".utf8).write(to: dir.appendingPathComponent("layouts.json"))
        let s = LayoutStore(directory: dir)
        XCTAssertEqual(s.layouts, MonitorLayout.gallery)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(s.recoveredFrom)), Data("{oops".utf8))
    }

    func testFilesFromBeforeTheGalleryKeepWhatTheUserMade() throws {
        // As the first version left it on the wearer's Mac: Single was given a second monitor, the others are untouched.
        var layouts = MonitorLayout.former
        layouts[0].placements.append(Placement(slot: 1, yaw: 36, pitch: 8, distance: 1.1, width: 0.66))
        layouts.append(MonitorLayout(name: "Reading", placements: [Placement(slot: 2, yaw: 5, pitch: 0)]))
        func load(selected: UUID) throws -> LayoutStore {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try JSONEncoder().encode(LayoutStore.File(selected: selected, layouts: layouts)).write(to: dir.appendingPathComponent("layouts.json"))
            return LayoutStore(directory: dir)
        }
        let s = try load(selected: layouts[0].id)
        XCTAssertEqual(Array(s.layouts.prefix(MonitorLayout.gallery.count)), MonitorLayout.gallery)
        XCTAssertEqual(s.layouts.dropFirst(MonitorLayout.gallery.count).map(\.name), ["My single", "Reading"])
        XCTAssertEqual(s.selected.placements, layouts[0].placements)
        try s.save()
        let again = LayoutStore(directory: dir)
        XCTAssertEqual(again.layouts, s.layouts)
        XCTAssertEqual(again.selectedID, s.selectedID)
        // The one no longer offered stays for someone who was using it.
        XCTAssertEqual(try load(selected: layouts[3].id).selected.placements, layouts[3].placements)
        XCTAssertEqual(try load(selected: layouts[2].id).selected, .four)
    }

    func testABuiltInLayoutCanBeChangedPutBackAndNotDeleted() throws {
        let s = LayoutStore(directory: dir)
        var l = MonitorLayout.two
        l.placements[0].yaw = -30
        s.selected = l
        try s.save()
        let b = LayoutStore(directory: dir)
        XCTAssertEqual(b.selected, l)
        XCTAssertTrue(LayoutStore.isChanged(b.selected))
        b.delete(l.id)
        XCTAssertEqual(b.selected, l)
        // Kept under a name of its own, the built-in one is free again.
        b.duplicateSelected(name: "Mine")
        XCTAssertEqual(b.layouts.first { $0.id == l.id }, .two)
        XCTAssertEqual(b.selected.placements, l.placements)
        b.delete(b.selectedID)
        XCTAssertEqual(b.layouts, MonitorLayout.gallery)
    }

    func testLayoutsWithoutAKnownResolutionStillLoad() throws {
        let old = #"{"slot":1,"yaw":5,"pitch":0,"distance":1.6,"width":1.3,"resolution":"holographic"}"#
        XCTAssertEqual(try JSONDecoder().decode(Placement.self, from: Data(old.utf8)).resolution, .standard)
    }

    func testAnUltrawideMonitorIsAsHighAndSharpAsAStandardOneAndSurvivesTheFile() throws {
        var p = Placement(slot: 0, yaw: 0, pitch: 0)
        let height = p.height, sharpness = p.pixelsPerPoint(.xreal1S)
        p.reshape(.ultrawide)
        XCTAssertEqual(p, Placement(slot: 0, yaw: 0, pitch: 0, shape: .ultrawide))
        XCTAssertEqual([p.pointsWide, p.pointsHigh], [3840, 1200])
        XCTAssertEqual(p.height, height, accuracy: 1e-9)
        XCTAssertEqual(p.pixelsPerPoint(.xreal1S), sharpness, accuracy: 1e-9)
        XCTAssertEqual(try JSONDecoder().decode(Placement.self, from: JSONEncoder().encode(p)), p)
        // One more goes beside it without touching it, in the ordinary shape.
        let next = try XCTUnwrap(MonitorLayout(name: "", placements: [p]).next)
        XCTAssertEqual(next.shape, .normal)
        XCTAssertGreaterThan(abs(next.yaw), (p.apparentWidthDegrees + next.apparentWidthDegrees) / 2)
    }

    func testImpossibleValuesAreRepaired() {
        let l = MonitorLayout(name: "x", placements: [
            Placement(slot: 9, yaw: 0, pitch: 0), Placement(slot: 1, yaw: 400, pitch: 500, distance: .nan, width: -1), Placement(slot: 1, yaw: 0, pitch: 0),
        ]).sanitized()
        XCTAssertEqual(l.placements, [Placement(slot: 1, yaw: 40, pitch: 60, distance: 1.6, width: 0.3)])
    }
}

final class SessionModelTests: XCTestCase {
    func running(needsGlasses: Bool = true) -> SessionModel {
        var m = SessionModel()
        var actions = m.handle(.start(needsGlasses: needsGlasses))
        while case .perform(let step)? = actions.first { actions = m.handle(.finished(step)) }
        XCTAssertEqual(m.phase, .running)
        return m
    }

    func testStopUndoesInReverse() {
        var m = running()
        XCTAssertEqual(m.handle(.stop), [.undo(SessionStep.allCases.reversed())])
        _ = m.handle(.stopped)
        XCTAssertEqual(m.phase, .idle)
    }

    func testFailureAtAnyStepUndoesThatStepAndEverythingBefore() {
        for failing in SessionStep.allCases {
            var m = SessionModel()
            var a = m.handle(.start(needsGlasses: true))
            while case .perform(let s)? = a.first, s != failing { a = m.handle(.finished(s)) }
            a = m.handle(.failed(failing, "no"))
            XCTAssertEqual(a, [.undo(SessionStep.allCases.filter { $0.rawValue <= failing.rawValue }.reversed())])
            _ = m.handle(.stopped)
            XCTAssertEqual(m.phase, .failed("no"))
            XCTAssertEqual(m.handle(.start(needsGlasses: true)), [.perform(.virtualDisplays)])
        }
    }

    func testUnplugWaitsThenResumesOrCleansUp() {
        var m = running()
        XCTAssertEqual(m.handle(.glassesLost(at: 100)), [.suspendOutput])
        XCTAssertEqual(m.handle(.tick(129)), [])
        XCTAssertEqual(m.handle(.glassesReturned), [.resumeOutput])
        _ = m.handle(.glassesLost(at: 200))
        XCTAssertEqual(m.handle(.tick(230)), [.undo(SessionStep.allCases.reversed())])
    }

    func testRehearsalIgnoresMissingGlassesAndDoubleStopIsHarmless() {
        var m = running(needsGlasses: false)
        XCTAssertEqual(m.handle(.glassesLost(at: 0)), [])
        XCTAssertEqual(m.handle(.stop).count, 1)
        XCTAssertEqual(m.handle(.stop), [])
    }
}

final class GlassesMatcherTests: XCTestCase {
    func display(_ name: String, _ w: Int, _ h: Int, builtIn: Bool = false, horizon: Bool = false) -> DisplayFacts {
        DisplayFacts(id: 5, name: name, vendor: 1, pixelsWide: w, pixelsHigh: h, refreshRate: 60, isBuiltIn: builtIn, isHorizon: horizon)
    }

    func testOnlyNamedGlassesMatch() {
        XCTAssertNil(GlassesMatcher.find(in: [display("Color LCD", 3456, 2234, builtIn: true), display("Horizon 1", 1920, 1200, horizon: true), display("DELL U2415", 1920, 1200)]))
        XCTAssertNotNil(GlassesMatcher.find(in: [display("XREAL 1S", 1920, 1200)]))
        let both = [display("XREAL 1S", 1920, 1200), display("XREAL 1S (simulated)", 1920, 1200)]
        XCTAssertEqual(GlassesMatcher.find(in: both, simulated: true)?.name, "XREAL 1S (simulated)")
        XCTAssertNil(GlassesMatcher.find(in: [both[0]], simulated: true), "a test never falls back to real ones")
    }

    func testGlassesModeIsNativeAtTheHighestOfferedRate() {
        let o = [ModeOffer(width: 1920, height: 1080, pixelWidth: 1920, refreshRate: 120), ModeOffer(width: 1920, height: 1200, pixelWidth: 1920, refreshRate: 60),
                 ModeOffer(width: 1920, height: 1200, pixelWidth: 1920, refreshRate: 120), ModeOffer(width: 960, height: 600, pixelWidth: 1920, refreshRate: 120)]
        XCTAssertEqual(ModeChoice.glasses(o), 2)
        XCTAssertNil(ModeChoice.glasses([o[0]]))
    }

    func testSignals() {
        XCTAssertEqual(GlassesMatcher.signal(of: display("X", 1920, 1200)), .native1610)
        XCTAssertEqual(GlassesMatcher.signal(of: display("X", 3840, 1080)), .ultrawide)
        XCTAssertEqual(GlassesMatcher.signal(of: display("X", 1920, 1080)), .other("1920 × 1080"))
    }
}

final class UltrawideTests: XCTestCase {
    func testUltrawideWinsWhenOffered() {
        let o = [ModeOffer(width: 1920, height: 1200, pixelWidth: 1920, refreshRate: 120), ModeOffer(width: 3840, height: 1080, pixelWidth: 3840, refreshRate: 60)]
        XCTAssertEqual(ModeChoice.glasses(o), 1)
    }

    func testNeighboursPairAndStay() {
        for layout in MonitorLayout.presets where layout.placements.count == 4 {
            let s = SpatialScene(layout: layout, optics: .xreal1S)
            for p in layout.placements {
                let pair = s.pair(with: p.slot)
                XCTAssertEqual(Set(pair).count, 2)
                XCTAssertTrue(pair.contains(p.slot))
                for slot in pair { XCTAssertEqual(s.pair(with: slot, shown: pair), pair) }
            }
        }
        XCTAssertEqual(SpatialScene(layout: MonitorLayout.presets[0], optics: .xreal1S).pair(with: 0), [0])
    }

    func testPairFillsTheUltrawidePicture() {
        let c = Optics.canvas(wide: 3840, high: 1080), k = c.focal.x
        let panels = SpatialScene.widePanels([1, 0], canvas: c)
        XCTAssertEqual(panels[0].height * k, 1080, accuracy: 0.01)
        XCTAssertEqual(panels[0].corners.map(\.x).min()! * k, -1740, accuracy: 0.01)
        XCTAssertEqual(panels[1].corners.map(\.x).max()! * k, 1740, accuracy: 0.01)
        XCTAssertEqual((panels[1].corners.map(\.x).min()! - panels[0].corners.map(\.x).max()!) * k, 24, accuracy: 0.01)
    }
}

final class LayoutGeometryTests: XCTestCase {
    /// As the eye sees it: a fine net of rays through one monitor, and none may meet another.
    func coverEachOther(_ l: MonitorLayout) -> Bool {
        let panels = SpatialScene(layout: l, optics: .xreal1S).panels(at: 0)
        for a in panels { for b in panels where b.slot != a.slot {
            for i in 0...40 { for j in 0...40 {
                let c = a.corners, x = Double(i) / 40, y = Double(j) / 40
                let ray = (c[0] * (1 - x) + c[1] * x) * (1 - y) + (c[2] * (1 - x) + c[3] * x) * y
                let p = b.orientation.inverse.act(ray)
                if p.z < 0, abs(p.x / -p.z * b.distance) < b.width / 2, abs(p.y / -p.z * b.distance) < b.height / 2 { return true }
            } }
        } }
        return false
    }

    func testBuiltInMonitorsNeverCoverEachOtherAndTextIsSharp() {
        for l in MonitorLayout.gallery {
            XCTAssertFalse(coverEachOther(l), l.name)
            for p in l.placements {
                XCTAssertEqual(p.pixelsPerPoint(.xreal1S), 1, accuracy: 0.04, l.name)
                if p.shape == .normal { XCTAssertLessThan(p.apparentWidthDegrees, Optics.xreal1S.horizontalFOVDegrees) }
            }
        }
        // The net does find it: the four of earlier versions.
        XCTAssertTrue(coverEachOther(MonitorLayout.former[2]))
    }

    func testAGrowingMonitorPushesTheOthersAside() {
        for l in MonitorLayout.gallery { for p in l.placements { for size in [20.0, 41, 55, 70] {
            var m = l
            m.placements[m.placements.firstIndex { $0.slot == p.slot }!] = p.sized(size)
            m = m.makingRoom(for: p.slot)
            XCTAssertFalse(coverEachOther(m), "\(l.name), monitor \(p.slot + 1) at \(size)")
            let q = m.placements.first { $0.slot == p.slot }!
            XCTAssertEqual(q.yaw, p.yaw)
            XCTAssertEqual(q.size, size, accuracy: 1e-9)
        } } }
        XCTAssertEqual(MonitorLayout.threeAndTop.makingRoom(for: 0), .threeAndTop)
    }

    func testDraggingSnapsGentlyAndDroppingOnAnotherSwaps() {
        let l = MonitorLayout.two
        func drag(_ yaw: Double, _ pitch: Double) -> Placement { l.snapped(Placement(slot: 2, yaw: yaw, pitch: pitch), reach: 1.5).placement }
        XCTAssertEqual(drag(65.2, 1.1).pitch, 0)
        XCTAssertEqual(drag(65.2, 1.1).yaw, 66, accuracy: 0.1)
        XCTAssertEqual(drag(80, 9), Placement(slot: 2, yaw: 80, pitch: 9))
        var m = l
        m.placements[0].yaw = 18
        let d = m.dropped(0, from: l.placements[0])
        XCTAssertEqual(d.placements.map(\.yaw), [22, -22])
        m.placements[0].yaw = -2
        XCTAssertFalse(coverEachOther(m.dropped(0, from: l.placements[0])))
    }
}

final class AddMonitorTests: XCTestCase {
    func testMonitorsAddedOneByOneNeverOverlap() {
        for preset in MonitorLayout.presets {
            var l = MonitorLayout(name: "", placements: [preset.placements[0]])
            while let p = l.next {
                for q in l.placements {
                    XCTAssertNotEqual(p.slot, q.slot)
                    XCTAssertFalse(p.footprint.overlaps(q.footprint), "\(p) on \(q)")
                }
                l.placements.append(p)
            }
            XCTAssertEqual(l.placements.count, 4)
        }
    }

    func testARemovedMonitorComesBackBesideTheOthers() {
        var l = MonitorLayout.presets[1]
        l.placements.removeAll { $0.slot == 2 }
        XCTAssertEqual(l.next!.slot, 2)
        XCTAssertEqual(l.next!.yaw, 43, accuracy: 4)
    }
}

