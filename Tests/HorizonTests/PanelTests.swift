import XCTest
@testable import Horizon
import HorizonGlasses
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
}
