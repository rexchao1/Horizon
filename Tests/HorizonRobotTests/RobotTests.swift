import HorizonRender
import HorizonCore
import HorizonSystem
import XCTest
@testable import Horizon

/// See docs/robot.md.
@MainActor
final class RobotTests: XCTestCase {
    override class func setUp() { setvbuf(stdout, nil, _IOLBF, 0) }

    /// ROBOT_STEPS="start; settle" ROBOT_SEED=1 prints what happens on the way.
    func testGivenSteps() throws {
        let e = ProcessInfo.processInfo.environment
        guard let text = e["ROBOT_STEPS"] else { throw XCTSkip("only on request") }
        let steps = try XCTUnwrap(RobotStep.read(text))
        let f = SimWorld.run(steps, seed: e["ROBOT_SEED"].flatMap(UInt64.init) ?? 1, calm: e["ROBOT_CALM"] != nil) { print($0) }
        print(f.map { "FAIL \($0)" } ?? "PASS")
    }

    /// What the robot found and was then put right, shortened. The seed decides how macOS and the glasses behave meanwhile, so each is tried with a few.
    private static let found: [(what: String, steps: String)] = [
        ("macOS put the monitors elsewhere after one was taken away", "start; settle; wait 850; remove; settle"),
        ("the same after the glasses came back", "layout 4; start; settle; unplug; wait 450; plug; settle"),
        ("the same after another layout", "start; settle; wait 3000; layout 7; settle"),
        ("the same after sleep", "start; settle; wait 3000; wait 3000; sleep; settle"),
        ("another size of the Mac's other screen moved the monitors", "beside 1; start; settle; wait 3000; wait 3000; besideMode 1; settle"),
        ("glasses plugged into a preview gave the monitors their first size", "unplug; start; settle; wait 3000; plug; settle; wait 3000; unplug; settle"),
        ("a refused change was never asked for again", "start; settle; refuseChange 1; resolution 12; settle"),
        ("nor one that macOS overrode and then refused", "layout; start; settle; rearrange; refuseChange 2; settle"),
        ("a refused monitor was forgotten when the glasses came back", "start; settle; refuseMonitor 1; add; settle; unplug; plug; settle"),
        ("the wearer's last choice of a mode was put back wrong", "mode 1; start; settle"),
        ("the same for Side View", "mode 2; start; settle"),
        ("Follow stayed after glasses that said nothing at first", "silent; settle; wait 700; wait 65000; settle"),
        ("Follow stayed after glasses that refused for a moment", "refuse; settle"),
        ("the size for Ultrawide was changed as if it were 2D", "settle; ultrawide 1; start; silent; settle"),
        ("2D stayed at 100% after quitting in Ultrawide", "screen 120; start; settle; ultrawide 1; settle; quit; ultrawide; settle; wait 3000; wait 3000; settle"),
        ("the same after a kill", "screen 80; start; settle; ultrawide 1; settle; kill; ultrawide; settle; wait 3000; wait 3000; settle"),
        ("the pointer stayed behind the picture", "start; settle; pointer 5; settle"),
        ("and with the lid closed", "lid 1; start; settle; shape 1; settle"),
        ("a change of size ended the check of what macOS records", "stereo 1; start; settle"),
        ("a still monitor showed the picture of the rehearsal", "unplug; start; wait 700; plug; settle"),
        ("a size of Ultrawide was put back in 2D", "settle; wait 450; start; ultrawide 1; wait 700; settle"),
        ("Horizon's own Follow was taken for the wearer's", "layout; mode 1; start; mode; wait 1000; shape; settle"),
        ("glasses that do not name their mode refused Follow for a moment", "unnamed 1; settle; refuse; start; wait; answers; settle"),
        ("3D was not named", "stereo 1; settle; start; settle"),
        ("a monitor taken away while starting was waited for", "start; remove 1; settle"),
        ("late monitors", "lateMonitor 9; start; settle; wait 9000; settle"),
        ("late ones, and stopping", "start; settle; lateMonitor 600; add; settle; layout 1; settle; stop; settle"),
        ("late ones, and unplugging", "start; settle; lateMonitor 40; add; wait 450; unplug; plug; settle; answerMac; settle"),
        ("late ones at the start: given up after a minute", "lateMonitor 600; start; settle; wait 65000; settle"),
        ("a monitor made anew beside a late one stayed where macOS put it", "layout 1; start; settle; wait 3000; wait 3000; lateMonitor 600; shape 1; wait 300; shape; settle; answerMac; settle"),
        ("mirrored monitors", "start; settle; mirrorMonitor; add; settle; mirrorMonitor; shape; settle"),
    ]
    func testFound() throws {
        for (what, steps) in Self.found {
            for seed in [UInt64(1), 2, 4] { if let f = SimWorld.run(try XCTUnwrap(RobotStep.read(steps)), seed: seed) { XCTFail("\(what): scripts/robot.sh \"\(steps)\" \(seed)\n\(f)") } }
        }
    }
    /// macOS changed a monitor's size while Horizon asked whose picture it is, and a wrong one stayed. The robot needs luck for it: once in a few hundred runs.
    func testAskedStaysAsked() throws {
        let desk = PictureDesk(compositor: try Compositor(), scene: SceneState(layout: .one, pose: PoseStore()))
        desk.hold(0, isNew: true)
        desk.ask(0, for: .init(fields: [1, 2, 3]), (640, 400))
        desk.hold(0)
        XCTAssertFalse(desk.answer(0).seen)
        desk.stopAsking(0)
        XCTAssertTrue(desk.answer(0).seen)
    }

    /// A few of the many, for scripts/test.sh.
    func testSome() {
        for seed in UInt64(1)...40 { if let f = SimWorld.run(RobotStep.sequence(seed: seed), seed: seed) { XCTFail("scripts/robot.sh \(seed)-\(seed)\n\(f)") } }
    }

    /// ROBOT_SEEDS=1-1000
    func testSeeds() throws {
        let e = ProcessInfo.processInfo.environment
        guard let range = e["ROBOT_SEEDS"]?.split(separator: "-").compactMap({ UInt64($0) }), range.count == 2 else { throw XCTSkip("only on request") }
        var kinds: [String: Int] = [:]
        let began = Date()
        for seed in range[0]...range[1] {
            let steps = RobotStep.sequence(seed: seed)
            print("AT \(seed) \(e["ROBOT_PRINT"] == nil ? "" : RobotStep.write(steps))")
            if e["ROBOT_PRINT"] == "only" { continue }
            guard let f = SimWorld.run(steps, seed: seed) else { continue }
            kinds[f.kind, default: 0] += 1
            guard kinds[f.kind]! <= 2 else { continue }
            let short = RobotShortener.shorten(steps, tries: 150) { SimWorld.run($0, seed: seed)?.kind == f.kind }
            print("SEED \(seed) \(f)\n     \(RobotStep.write(short))\n     \(SimWorld.run(short, seed: seed)?.description ?? "?")")
        }
        print("RUNS \(range[1] - range[0] + 1), \(Int(SimWorld.lived / 60)) minutes of use, in \(Int(Date().timeIntervalSince(began))) s, failures: \(kinds.sorted { $0.value > $1.value }.map { "\($0.value) x \($0.key)" })")
    }
}
