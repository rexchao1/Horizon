import Foundation
import Testing
@testable import HorizonAmbient

private let start = Date(timeIntervalSince1970: 1_000_000)

private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

private func agent(_ id: String, _ phase: AgentPhase, updated: TimeInterval = 0, machine: String = "m") -> AgentThread {
    AgentThread(id: id, environmentID: machine, machine: machine, title: id, phase: phase, updatedAt: at(updated))
}

private func state(_ threads: [AgentThread], link: MachineStatus.Link = .connected) -> AgentState {
    AgentState(machines: [MachineStatus(id: "m", name: "m", link: link, lastSeen: nil)], threads: threads)
}

@Test func firstSnapshotOnlyCounts() {
    var digest = AgentDigest()
    #expect(digest.ingest(state([], link: .reconnecting("Connecting.")), at: at(0)) == nil)
    _ = digest.ingest(state([agent("a", .needsYou), agent("b", .working), agent("c", .done), agent("d", .failed)]), at: at(1))
    #expect(digest.nextNotice == nil)
    #expect(digest.summary == AgentSummary(working: 1, waiting: 1))
}

@Test func changesCloseTogetherArriveAsOneNotice() {
    var digest = AgentDigest()
    _ = digest.ingest(state([agent("a", .working), agent("b", .working), agent("c", .working)]), at: at(0))
    #expect(digest.ingest(state([agent("a", .done, updated: 1), agent("b", .working), agent("c", .working)]), at: at(1)) == nil)
    #expect(digest.nextNotice == at(11))
    #expect(digest.ingest(state([agent("a", .done, updated: 1), agent("b", .needsYou, updated: 5), agent("c", .failed, updated: 6)]), at: at(6)) == nil)
    #expect(digest.tick(at: at(10)) == nil)
    let notice = digest.tick(at: at(11))
    #expect(notice?.items.map(\.agent.id) == ["b", "c", "a"])
    #expect(notice?.items.map(\.kind) == [.waitingForYou, .failed, .finished])
    #expect(notice?.afterQuiet == false)
    #expect(digest.tick(at: at(60)) == nil)
    #expect(digest.summary.finishedSinceLook == 1)
    digest.markSeen()
    #expect(digest.summary.finishedSinceLook == 0)
}

@Test func nothingIsSaidTwiceOrAfterItStopsBeingTrue() {
    var digest = AgentDigest()
    let waiting = state([agent("a", .needsYou, updated: 1)])
    _ = digest.ingest(state([agent("a", .working)]), at: at(0))
    _ = digest.ingest(waiting, at: at(1))
    #expect(digest.tick(at: at(11))?.count(.waitingForYou) == 1)
    _ = digest.ingest(waiting, at: at(20))
    // The machine drops out and returns with the same news.
    _ = digest.ingest(state(waiting.threads, link: .reconnecting("")), at: at(30))
    #expect(digest.summary.isStale)
    _ = digest.ingest(waiting, at: at(40))
    #expect(digest.nextNotice == nil)
    // Answered before the window closed.
    _ = digest.ingest(state([agent("a", .working, updated: 50)]), at: at(50))
    _ = digest.ingest(state([agent("a", .needsYou, updated: 51)]), at: at(51))
    _ = digest.ingest(state([agent("a", .working, updated: 52)]), at: at(52))
    #expect(digest.nextNotice == nil)
    #expect(digest.tick(at: at(70)) == nil)
}

@Test func oldThreadsComingBackAreNotNews() {
    var digest = AgentDigest()
    _ = digest.ingest(state([agent("a", .working, updated: 100)]), at: at(100))
    _ = digest.ingest(state([agent("a", .working, updated: 100), agent("old", .done, updated: 5)]), at: at(101))
    #expect(digest.nextNotice == nil)
    // One that started and finished between two looks is.
    _ = digest.ingest(state([agent("new", .done, updated: 110)]), at: at(111))
    #expect(digest.tick(at: at(121))?.items.map(\.agent.id) == ["new"])
}

@Test func quietModeHoldsOneSummary() {
    var digest = AgentDigest()
    _ = digest.ingest(state([agent("a", .working), agent("b", .working)]), at: at(0))
    #expect(digest.setQuiet(true) == nil)
    #expect(digest.ingest(state([agent("a", .needsYou, updated: 1), agent("b", .done, updated: 1)]), at: at(1)) == nil)
    #expect(digest.tick(at: at(100)) == nil)
    #expect(digest.nextNotice == nil)
    _ = digest.ingest(state([agent("a", .working, updated: 101), agent("b", .done, updated: 1)]), at: at(101))
    let notice = digest.setQuiet(false)
    #expect(notice?.items.map(\.agent.id) == ["b"])
    #expect(notice?.afterQuiet == true)
    #expect(digest.setQuiet(false) == nil)
}

@Test func settledAgentIsNotMentionedAfterQuiet() {
    var digest = AgentDigest()
    _ = digest.ingest(state([agent("a", .working), agent("b", .working)]), at: at(0))
    _ = digest.setQuiet(true)
    _ = digest.ingest(state([agent("a", .needsYou, updated: 1), agent("b", .working)]), at: at(1))
    _ = digest.ingest(state([agent("b", .working)]), at: at(2))
    #expect(digest.setQuiet(false) == nil)
}

@Test func removedMachineIsForgotten() {
    var digest = AgentDigest()
    _ = digest.ingest(state([agent("a", .working)]), at: at(0))
    _ = digest.ingest(state([agent("a", .done, updated: 1)]), at: at(1))
    _ = digest.ingest(AgentState(), at: at(2))
    #expect(digest.tick(at: at(20)) == nil)
    #expect(digest.summary == AgentSummary())
}
