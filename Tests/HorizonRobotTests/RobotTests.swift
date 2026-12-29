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
        print("RUNS \(range[1] - range[0] + 1) in \(Int(Date().timeIntervalSince(began))) s, failures: \(kinds.sorted { $0.value > $1.value }.map { "\($0.value) x \($0.key)" })")
    }
}
