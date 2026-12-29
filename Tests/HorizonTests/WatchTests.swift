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

    /// Only one may turn the picture against the head. A start in Anchor is what made monitors tilt the wrong way and end at a border.
    func testGlassesFollowWhileHorizonTracksUnlessTheWearerSwitchesBack() async throws {
        let glasses = FakeGlasses(), mode = 10284, size = 0x289E
        glasses.use(FakeGlasses.settings1S)
        glasses.turn(mode, to: 0)
        glasses.turn(size, to: 0.96)
        defer { glasses.shutDown() }
        let panel = GlassesPanel(), borrowed = Borrowed(panel)
        var state = GlassesControl.State()
        let control = GlassesControl(endpoint: .init(host: "127.0.0.1", port: glasses.port), guardian: URL(fileURLWithPath: ".build/debug/horizon-guardian"),
                                     onState: { s in DispatchQueue.main.async { MainActor.assumeIsolated { state = s; panel.update(s) } } })
        panel.connect(control)
        control.start()
        func wait(_ what: String, tracking: Bool? = true, line: UInt = #line, _ ok: () -> Bool) async {
            for _ in 0..<2400 {
                if ok() { return }
                if let tracking { borrowed.track(tracking, state) }
                try? await Task.sleep(for: .milliseconds(5))
            }
            XCTFail("Never happened: \(what), mode \(glasses.value(mode) ?? -1), size \(glasses.value(size) ?? -1)", line: line)
        }
        func isFollowing() -> Bool { state.settings[.spaceMode] == 1 && state.settings[.screenSize] == 100 }
        await wait("read", tracking: nil) { state.settings[.screenSize] == 96 && state.holdsPicture == true }
        await wait("Follow, full size", isFollowing)
        XCTAssertEqual([panel.values[.spaceMode], panel.values[.screenSize]], [0, 96], "the wearer's own are remembered")
        // The wearer presses X: theirs stands, at their own size.
        glasses.turn(mode, to: 0)
        glasses.press(1, down: true); glasses.press(1, down: false)
        await wait("Anchor again") { state.holdsPicture == true && state.settings[.screenSize] == 96 }
        for _ in 0..<60 { borrowed.track(true, state); try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(glasses.value(mode), 0)
        // And once more: Horizon tracks again.
        glasses.turn(mode, to: 1)
        glasses.press(1, down: true); glasses.press(1, down: false)
        await wait("full size again", isFollowing)
        borrowed.giveAllBack()
        await wait("size given back", tracking: nil) { abs((glasses.value(size) ?? 0) - 0.96) < 0.001 }
        XCTAssertEqual(glasses.value(mode), 1, "their last choice")
        await Task.detached { control.stop() }.value
    }

    private func track(_ change: (FakeGlasses) -> Void, _ body: (FakeGlasses, Borrowed, @escaping () -> GlassesControl.State, (String, Double, () -> Bool) async -> Void) async -> Void) async {
        let glasses = FakeGlasses()
        glasses.use(FakeGlasses.settings1S)
        change(glasses)
        defer { glasses.shutDown() }
        let panel = GlassesPanel(), borrowed = Borrowed(panel)
        var state = GlassesControl.State()
        let control = GlassesControl(endpoint: .init(host: "127.0.0.1", port: glasses.port), guardian: URL(fileURLWithPath: ".build/debug/horizon-guardian"),
                                     onState: { s in DispatchQueue.main.async { MainActor.assumeIsolated { state = s; panel.update(s) } } })
        panel.connect(control)
        control.start()
        var now = 100.0
        await body(glasses, borrowed, { state }) { what, speed, ok in
            for _ in 0..<2400 {
                if ok() { return }
                now += 0.005 * speed
                borrowed.track(true, state, at: now)
                try? await Task.sleep(for: .milliseconds(5))
            }
            XCTFail("Never happened: \(what), \(state.settings)")
        }
        await Task.detached { control.stop() }.value
    }

    /// Follow must be asked for again, or one flat monitor is all there is until Horizon is started again.
    func testFollowIsAskedForAgainWhenItWasRefused() async {
        await track({ $0.turn(10284, to: 0); $0.on(10284, .refuse) }) { glasses, _, state, wait in
            await wait("asked", 1) { glasses.calls.contains { $0.type == 10284 } }
            glasses.on(10284, .value([]))
            await wait("Follow after all", 10) { state().settings[.spaceMode] == 1 }
        }
    }

    /// The first press goes to Anchor, since Horizon has them in Follow; the next is the wearer's own Follow.
    func testTheWearersOwnFollowIsNoticed() async {
        await track({ $0.turn(10284, to: 0) }) { glasses, borrowed, state, wait in
            var said: [Bool] = []
            borrowed.onFollow = { said.append($0) }
            func press(_ mode: Float) { glasses.turn(10284, to: mode); glasses.press(1, down: true); glasses.press(1, down: false) }
            await wait("Follow", 1) { state().settings[.spaceMode] == 1 }
            XCTAssertEqual(said, [], "Horizon's own is not theirs")
            press(0)
            await wait("Anchor", 1) { said == [false] }
            press(1)
            await wait("their Follow", 1) { said == [false, true] }
        }
    }

    /// Ultrawide works in their own mode: Follow, which was Horizon's, must not stay on.
    func testUltrawideGetsTheWearersModeBack() async {
        await track({ $0.turn(10284, to: 0) }) { glasses, _, state, wait in
            await wait("Follow", 1) { state().settings[.spaceMode] == 1 && state().borrowed[.spaceMode] == 0 }
            glasses.turn(10278, to: 1)
            await wait("Anchor in Ultrawide", 1) { state().isUltrawide == true && glasses.value(10284) == 0 }
            glasses.turn(10278, to: 0)
            await wait("Follow again", 1) { state().isUltrawide == false && glasses.value(10284) == 1 }
        }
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
