import XCTest
@testable import Horizon
import HorizonGlasses
import HorizonCore
import HorizonGlassesSimulator
@testable import HorizonSystem

/// The app's own wiring, against a simulated 1S and without a session or a window.
@MainActor
final class PanelTests: XCTestCase {
    private func wait(_ what: String, line: UInt = #line, until ok: () -> Bool) async {
        for _ in 0..<2000 { if ok() { return }; try? await Task.sleep(for: .milliseconds(5)) }
        XCTFail("Never happened: \(what)", line: line)
    }

    func testSettingsWorkWithoutASession() async throws {
        let glasses = FakeGlasses()
        glasses.use(FakeGlasses.settings1S)
        defer { glasses.shutDown() }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), suite = "app.horizon.test.\(getpid())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: folder) }
        let model = try AppModel(directory: folder, defaults: defaults), panel = model.panel
        model.controlEndpoint = .init(host: "127.0.0.1", port: glasses.port)
        XCTAssertFalse(panel.isConnected)
        model.connectGlasses()
        await wait("settings") { panel.values.count == ControlWire.Setting.allCases.count && panel.speakerVolume != nil }
        XCTAssertFalse(model.session.isActive)
        XCTAssertEqual(panel.values[.brightness], 5)
        XCTAssertEqual(panel.chipTemperature, 46)

        // Dragged: never moves back to an older report.
        for v in [6, 7, 8, 9, 8, 7, 6, 5, 4, 3, 2, 1] {
            panel.set(.brightness, to: v)
            for _ in 0..<5 { XCTAssertEqual(panel.values[.brightness], v); try await Task.sleep(for: .milliseconds(2)) }
        }
        await wait("sent") { glasses.value(10012) == 1 }
        // Refused: shown at once, then corrected.
        glasses.on(10023, .refuse)
        panel.set(.tint, to: 2)
        XCTAssertEqual(panel.values[.tint], 2)
        await wait("correction") { panel.values[.tint] == 0 }

        model.usesButtons = true
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(glasses.sceneModes.contains(1), "buttons are taken only during a session")
        glasses.drop()
        await wait("gone") { !panel.isConnected }
        await wait("back") { panel.isConnected }
        await model.quit()
        XCTAssertEqual(glasses.value(10012), 1, "what the user set stays")
    }

    func testAutomaticChangesKeepTheUsersValue() {
        let panel = GlassesPanel()
        var s = GlassesControl.State()
        s.link = .connected
        s.settings = [.tint: 0]
        s.borrowed = [.tint: 2]
        panel.update(s)
        XCTAssertEqual(panel.values, [.tint: 2])
        XCTAssertEqual(panel.automatic, [.tint])
        s.settings = [:]
        panel.update(s)
        XCTAssertFalse(panel.isConnected)
    }

    func testSoundOutputs() {
        let panel = GlassesPanel()
        panel.update(.init(devices: [.init(id: "mac", name: "Mac", symbol: "laptopcomputer", isGlasses: false), .init(id: "x", name: "XREAL 1S", symbol: "eyeglasses", isGlasses: true)], currentID: "mac", volume: nil))
        XCTAssertEqual(panel.outputs.map(\.id), ["x", "mac"])
        panel.setVolume(0.5)
        XCTAssertNil(panel.volume)
        XCTAssertTrue(SoundOutput.isGlasses(name: "USB Audio", model: "USB Audio:3318:043E"))
        XCTAssertEqual(SoundOutput.symbol(name: "Someone's AirPods Pro", transport: 0x626C_7565, source: 0), "airpodspro")
    }

    private func fresh(_ name: String) -> (URL, UserDefaults, () -> Void) {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), suite = "app.horizon.test.\(name).\(getpid())"
        let defaults = UserDefaults(suiteName: suite)!
        return (folder, defaults, { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: folder) })
    }

    func testCurveIsKeptForEachMonitorAndUndone() throws {
        let (folder, defaults, clean) = fresh("curve")
        defer { clean() }
        let model = try AppModel(directory: folder, defaults: defaults), undo = UndoManager()
        undo.groupsByEvent = false
        model.undo = undo
        func step(_ act: () -> Void) { undo.beginUndoGrouping(); act(); undo.endUndoGrouping() }
        func curves() -> [Double] { model.layout.placements.map(\.curve) }
        model.selectLayout(MonitorLayout.three.id)
        let saved = model.layout
        model.choose(2)
        step { for v in [0.2, 0.6, 1] { model.set(.curve, to: v) }; model.settle(.curve) }
        XCTAssertEqual(curves(), [0, 0, 1])
        XCTAssertEqual(model.layout.placements.map(\.yaw), saved.placements.map(\.yaw), "only its curve is written down")
        XCTAssertEqual(model.session.scene.layout, model.shown)
        model.choose(nil)
        XCTAssertEqual(model.words(.curve), "Mixed")
        step { model.set(.transparency, to: 5); model.settle(.transparency) }
        XCTAssertEqual(model.transparency, 0.7)
        let again = try AppModel(directory: folder, defaults: defaults)
        XCTAssertEqual(again.layout.placements.map(\.curve), [0, 0, 1])
        XCTAssertEqual(again.transparency, 0.7)
        step { model.set(.curve, to: 0.5); model.settle(.curve) }
        XCTAssertEqual(curves(), [0.5, 0.5, 0.5])
        undo.undo(); XCTAssertEqual(curves(), [0, 0, 1])
        undo.undo(); XCTAssertEqual(model.transparency, 0)
        undo.undo(); XCTAssertEqual(model.layout, saved)
        XCTAssertEqual(model.session.scene.layout, saved)
        undo.redo(); XCTAssertEqual(curves(), [0, 0, 1])

        // Grown and back in one drag: those pushed aside come back.
        model.choose(0)
        let before = model.shown
        step { for v in [50.0, 80, before.placements[0].size] { model.set(.size, to: v) }; model.settle(.size) }
        for (a, b) in zip(model.shown.placements, before.placements) { XCTAssertEqual(a.yaw, b.yaw, accuracy: 1.6) }
        step { model.set(.height, to: 12); model.settle(.height) }
        XCTAssertEqual(model.words(.height), "12° up")
        XCTAssertEqual(model.session.scene.layout, model.shown)
        step { model.set(.size, to: model.mark(.size)!); model.settle(.size) }
        XCTAssertEqual(model.words(.size), "100%")
        // All together, and back.
        model.choose(nil)
        let sizes = model.shown.placements.map(\.size)
        step { for v in [60.0, 30, sizes.max()!] { model.set(.size, to: v) }; model.settle(.size) }
        for (a, b) in zip(model.shown.placements.map(\.size), sizes) { XCTAssertEqual(a, b, accuracy: 0.01) }
    }

    func testLeanIsKeptForEachMonitorAndUndone() throws {
        let (folder, defaults, clean) = fresh("lean")
        defer { clean() }
        let model = try AppModel(directory: folder, defaults: defaults), undo = UndoManager()
        undo.groupsByEvent = false
        model.undo = undo
        func step(_ act: () -> Void) { undo.beginUndoGrouping(); act(); undo.endUndoGrouping() }
        func leans() -> [Double] { model.layout.placements.map(\.lean) }
        model.selectLayout(MonitorLayout.three.id)
        let saved = model.layout
        model.choose(1)
        XCTAssertEqual(model.words(.lean), "Faces you")
        XCTAssertEqual(model.mark(.lean), 0)
        step { for v in [3.0, 12, 99] { model.set(.lean, to: v); XCTAssertEqual(model.session.scene.layout, model.shown) }; model.settle(.lean) }
        XCTAssertEqual(leans(), [0, 20, 0])
        XCTAssertEqual(model.words(.lean), "20° back")
        XCTAssertEqual(model.layout.placements.map(\.yaw), saved.placements.map(\.yaw), "only its lean is written down")
        XCTAssertEqual(try AppModel(directory: folder, defaults: defaults).layout.placements.map(\.lean), [0, 20, 0])
        model.choose(nil)
        XCTAssertEqual(model.words(.lean), "Mixed")
        step { model.set(.lean, to: -8); model.settle(.lean) }
        XCTAssertEqual(leans(), [-8, -8, -8])
        XCTAssertEqual(model.words(.lean), "8° forward")
        undo.undo(); XCTAssertEqual(leans(), [0, 20, 0])
        undo.undo(); XCTAssertEqual(model.layout, saved)
        undo.redo(); XCTAssertEqual(leans(), [0, 20, 0])
    }

    func testTheOldCurveForAllGoesOverToEveryMonitorOnce() throws {
        let (folder, defaults, clean) = fresh("oldcurve")
        defer { clean() }
        defaults.set(0.5, forKey: "curve")
        let model = try AppModel(directory: folder, defaults: defaults)
        XCTAssertTrue(model.layouts.allSatisfy { $0.placements.allSatisfy { $0.curve == 0.5 } })
        XCTAssertEqual(model.session.scene.layout, model.shown)
        XCTAssertNil(defaults.object(forKey: "curve"))
        model.choose(nil)
        model.set(.curve, to: 0); model.settle(.curve)
        XCTAssertEqual(try AppModel(directory: folder, defaults: defaults).layout.placements.map(\.curve).max(), 0)
        defaults.set(Double.nan, forKey: "curve")
        XCTAssertEqual(try AppModel(directory: folder, defaults: defaults).layout.placements.map(\.curve).max(), 0)
    }

    func testTidyUpIsOneUndoAndSaysWhenThereIsNothing() throws {
        let (folder, defaults, clean) = fresh("tidy")
        defer { clean() }
        let model = try AppModel(directory: folder, defaults: defaults), undo = UndoManager()
        undo.groupsByEvent = false
        model.undo = undo
        model.selectLayout(MonitorLayout.three.id)
        model.tidyUp()
        XCTAssertEqual(model.tidying, .nothing)
        XCTAssertFalse(undo.canUndo)
        undo.beginUndoGrouping()
        var p = model.layout.placements[1]
        (p.yaw, p.pitch) = (-46.5, 2)
        model.update(p); model.commit()
        undo.endUndoGrouping()
        let crooked = model.layout
        undo.beginUndoGrouping(); model.tidyUp(); undo.endUndoGrouping()
        XCTAssertEqual(model.tidying, .done)
        XCTAssertEqual(model.layout.placements[1].pitch, 0, accuracy: 1e-9)
        XCTAssertEqual(model.session.scene.layout, model.shown)
        XCTAssertTrue(model.canUndo)
        undo.undo()
        XCTAssertEqual(model.layout, crooked)
    }

    func testWhatIsChosen() throws {
        let (folder, defaults, clean) = fresh("chosen")
        defer { clean() }
        let model = try AppModel(directory: folder, defaults: defaults)
        model.selectLayout(MonitorLayout.three.id)
        model.choose(2)
        model.removeMonitor(2)
        XCTAssertEqual(model.selected, 0)
        model.choose(nil)
        model.removeMonitor(1)
        XCTAssertNil(model.selected, "all stay all")
        model.addMonitor()
        XCTAssertNotNil(model.selected, "a new one is chosen")
    }
}
