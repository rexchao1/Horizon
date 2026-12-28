import Foundation
import Testing
@testable import HorizonAmbient

/// A T3 machine whose behaviour the test can change while it is being watched.
private final class Machine: @unchecked Sendable {
    private let lock = NSLock()
    private var _status = 200
    var status: Int { get { lock.withLock { _status } } set { lock.withLock { _status = newValue } } }
    let id: String
    init(_ id: String) { self.id = id }
}

private func transport(_ machines: [String: Machine]) -> FakeTransport {
    FakeTransport { request, _ in
        let machine = machines[request.url!.host!]!
        guard machine.status == 200 else {
            if machine.status == 0 { throw URLError(.notConnectedToInternet) }
            return .json("", status: machine.status)
        }
        switch request.tool {
        case nil: return .json(#"{"jsonrpc":"2.0","id":1,"result":{}}"#, headers: ["Mcp-Session-Id": "s"])
        case "t3_environment_read": return structured(#"{"environmentId":"\#(machine.id)","label":"\#(machine.id)"}"#)
        case "t3_environment_links": return structured(#"{"links":[]}"#)
        case "t3_thread_list": return .init(body: payload("thread-list"))
        default: return .json("{}", status: 500)
        }
    }
}

private func credential(_ host: String, expires: TimeInterval = 3600) -> T3Credential {
    T3Credential(endpoint: URL(string: "https://\(host)/mcp")!, clientID: "c", token: "t-\(host)", expiresAt: Date().addingTimeInterval(expires))
}

private struct Harness {
    let monitor: AgentMonitor
    let updates: AsyncStream<AgentState>
    init(_ machines: [String: Machine]) {
        let (stream, continuation) = AsyncStream.makeStream(of: AgentState.self)
        updates = stream
        monitor = AgentMonitor(transport: transport(machines), sleep: { _ in try await Task.sleep(for: .milliseconds(5)) }, onChange: { continuation.yield($0) })
    }
    func first(where matches: (AgentState) -> Bool) async -> AgentState? {
        for await update in updates where matches(update) { return update }
        return nil
    }
}

@Test(.timeLimit(.minutes(1))) func monitorSurvivesAnOutageAndKeepsDatedStatus() async {
    let box = Machine("box")
    let harness = Harness(["box.example": box])
    await harness.monitor.setCredentials([credential("box.example")])
    await harness.monitor.resume()
    let up = await harness.first { $0.machines.first?.link == .connected }
    #expect(up?.threads.count == 7)

    box.status = 0
    let down = await harness.first { $0.machines.first?.link == .reconnecting("Trying again.") }
    #expect(down?.threads.count == 7)
    #expect(down?.staleSince != nil)

    box.status = 200
    #expect(await harness.first { $0.machines.first?.link == .connected } != nil)
    await harness.monitor.pause()
}

@Test(.timeLimit(.minutes(1))) func revokedSessionAsksForSignInAndStops() async throws {
    let box = Machine("box")
    box.status = 401
    let fake = transport(["box.example": box])
    let (stream, continuation) = AsyncStream.makeStream(of: AgentState.self)
    let monitor = AgentMonitor(transport: fake, sleep: { _ in }, onChange: { continuation.yield($0) })
    await monitor.setCredentials([credential("box.example")])
    await monitor.resume()
    for await update in stream where update.machines.first?.link == .signInNeeded { break }
    let count = await fake.requests.count
    try await Task.sleep(for: .milliseconds(100))
    #expect(await fake.requests.count == count)
}

@Test(.timeLimit(.minutes(1))) func expiredSignInNeverSendsItsToken() async {
    let fake = transport(["box.example": Machine("box")])
    let (stream, continuation) = AsyncStream.makeStream(of: AgentState.self)
    let monitor = AgentMonitor(transport: fake, onChange: { continuation.yield($0) })
    await monitor.setCredentials([credential("box.example", expires: -1)])
    await monitor.resume()
    for await update in stream where update.machines.first?.link == .signInNeeded { break }
    #expect(await fake.requests.isEmpty)
}

@Test(.timeLimit(.minutes(1))) func oneMachineDownLeavesTheOtherLive() async {
    let down = Machine("down")
    down.status = 0
    let harness = Harness(["up.example": Machine("up"), "down.example": down])
    await harness.monitor.setCredentials([credential("down.example"), credential("up.example")])
    await harness.monitor.resume()
    let update = await harness.first { $0.machines.contains { $0.link == .connected } }
    #expect(update?.machines.count == 2)
    #expect(update?.threads.count == 7)

    await harness.monitor.setCredentials([credential("down.example")])
    await harness.monitor.pause()
}

@Test(.timeLimit(.minutes(1))) func sameMachineByTwoRoutesIsShownOnce() async {
    let one = Machine("same"), two = Machine("same")
    let harness = Harness(["a.example": one, "b.example": two])
    await harness.monitor.setCredentials([credential("a.example"), credential("b.example")])
    await harness.monitor.resume()
    let update = await harness.first { $0.machines.allSatisfy { $0.link == .connected } }
    #expect(update?.machines.count == 1)
    #expect(update?.threads.count == 7)
    await harness.monitor.pause()
}
