import XCTest
@testable import Horizon
import HorizonGlasses
import HorizonGlassesSimulator

@MainActor
final class WatchTests: XCTestCase {
    /// As after WindowServer crashed: the monitors are gone and the main thread waits without end.
    func testEndsWhenTheMainThreadIsStuckAndTheMonitorsAreGone() async throws {
        let ended = Flag(), watch = MainThreadWatch(interval: 0.03) { ended.set() }
        watch.monitors = [0xFFFF_FFF0]
        watch.start()
        defer { watch.stop() }
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertFalse(ended.isSet, "it answers")
        Thread.sleep(forTimeInterval: 0.55)
        XCTAssertTrue(ended.isSet)
    }

    /// The glasses take back what was borrowed when the connection drops, and nobody may be looking at that moment.
    func testLowHeatSurvivesAShortDropAndEndsWithTheSession() async throws {
        let glasses = FakeGlasses()
        glasses.use(FakeGlasses.settings1S)
        defer { glasses.shutDown() }
        let panel = GlassesPanel()
        let control = GlassesControl(endpoint: .init(host: "127.0.0.1", port: glasses.port), guardian: URL(fileURLWithPath: ".build/debug/horizon-guardian"),
                                     onState: { s in DispatchQueue.main.async { MainActor.assumeIsolated { panel.update(s) } } })
        panel.connect(control)
        control.start()
        let borrowed = Borrowed(panel)
        borrowed.runsCool = true
        var now = 100.0
        func wait(_ what: String, ticking: Bool = false, line: UInt = #line, _ ok: () -> Bool) async {
            for _ in 0..<1000 {
                if ok() { return }
                if ticking { now += 0.05; borrowed.tick(away: false, at: now) }
                try? await Task.sleep(for: .milliseconds(5))
            }
            XCTFail("Never happened: \(what), brightness \(glasses.value(10012) ?? -1)", line: line)
        }
        await wait("connected") { panel.values[.brightness] == 5 }
        await wait("dimmed", ticking: true) { glasses.value(10012) == 3 }
        glasses.drop()
        await wait("gone") { !panel.isConnected }
        await wait("back") { panel.isConnected && glasses.value(10012) == 5 }
        await wait("dimmed again", ticking: true) { glasses.value(10012) == 3 }
        for _ in 0..<60 { now += 0.05; borrowed.tick(away: false, at: now); try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(glasses.value(10012), 3, "only once")
        borrowed.giveAllBack()
        await wait("given back") { glasses.value(10012) == 5 }
        await Task.detached { control.stop() }.value
    }
}
