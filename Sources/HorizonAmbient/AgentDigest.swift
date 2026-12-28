import Foundation

/// The few numbers worth keeping in view.
public struct AgentSummary: Sendable, Equatable {
    public var working = 0
    public var waiting = 0
    public var finishedSinceLook = 0
    /// Some machine is not answering, so the counts may be old.
    public var isStale = false

    public init(working: Int = 0, waiting: Int = 0, finishedSinceLook: Int = 0, isStale: Bool = false) {
        self.working = working; self.waiting = waiting
        self.finishedSinceLook = finishedSinceLook; self.isStale = isStale
    }
}

/// Something worth interrupting for. One notice carries everything that happened close together.
public struct Notice: Sendable, Equatable {
    public enum Kind: Int, Sendable, Comparable {
        case waitingForYou, failed, finished
        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }
    public struct Item: Sendable, Equatable {
        public var kind: Kind
        public var agent: AgentThread
    }
    /// Most urgent first; one entry per agent.
    public var items: [Item]
    /// These were held back while quiet mode was on.
    public var afterQuiet: Bool

    public func count(_ kind: Kind) -> Int { items.count { $0.kind == kind } }
}

/// Turns agent snapshots into a small summary and rare notices. Pure: the caller supplies the time,
/// and calls `tick` at `nextNotice`.
public struct AgentDigest: Sendable {
    public static let window: TimeInterval = 10

    private struct Key: Hashable { let machine, id: String }
    private struct Machine {
        /// Newest update seen, on the machine's own clock. An unfamiliar thread older than this is
        /// an old one coming back into the list, not news.
        var newest = Date.distantPast
        var phases: [String: AgentPhase] = [:]
    }

    private var machines: [String: Machine] = [:]
    private var pending: [Key: Notice.Item] = [:]
    private var finished: Set<Key> = []
    private var latest = AgentState()
    private var due: Date?
    public private(set) var isQuiet = false

    public init() {}

    public var summary: AgentSummary {
        AgentSummary(
            working: latest.count(.working), waiting: latest.count(.needsYou), finishedSinceLook: finished.count,
            isStale: latest.machines.contains { $0.link != .connected }
        )
    }

    public var nextNotice: Date? { isQuiet ? nil : due }

    public mutating func ingest(_ state: AgentState, at now: Date) -> Notice? {
        latest = state
        forgetMachines(notIn: Set(state.machines.map(\.id)))
        // A machine is only news once it has answered; its first answer is where counting starts.
        for status in state.machines where status.link == .connected {
            let threads = state.threads.filter { $0.environmentID == status.id }
            let isFirst = machines[status.id] == nil
            var machine = machines[status.id] ?? Machine()
            for thread in threads {
                let before = machine.phases.updateValue(thread.phase, forKey: thread.id)
                if isFirst || before == thread.phase { continue }
                if before == nil, thread.updatedAt <= machine.newest { continue }
                changed(thread)
            }
            // Settled or deleted meanwhile, so there is nothing left to say about it.
            let present = Set(threads.map(\.id))
            pending = pending.filter { $0.key.machine != status.id || present.contains($0.key.id) }
            finished = finished.filter { $0.machine != status.id || present.contains($0.id) }
            machine.newest = threads.map(\.updatedAt).reduce(machine.newest, max)
            machines[status.id] = machine
        }
        if pending.isEmpty { due = nil } else if due == nil { due = now.addingTimeInterval(Self.window) }
        return tick(at: now)
    }

    /// The notice whose window has closed, if any.
    public mutating func tick(at now: Date) -> Notice? {
        guard !isQuiet, let due, now >= due else { return nil }
        return flush(afterQuiet: false)
    }

    /// Turning quiet off gives one summary of what is still true, at once.
    public mutating func setQuiet(_ quiet: Bool) -> Notice? {
        guard quiet != isQuiet else { return nil }
        isQuiet = quiet
        return quiet ? nil : flush(afterQuiet: true)
    }

    /// The user has looked, so the finished count starts again.
    public mutating func markSeen() { finished = [] }

    private mutating func changed(_ thread: AgentThread) {
        let key = Key(machine: thread.environmentID, id: thread.id)
        // Whatever was waiting to be said about this agent is out of date now.
        pending[key] = nil
        let kind: Notice.Kind
        switch thread.phase {
        case .needsYou: kind = .waitingForYou; finished.remove(key)
        case .failed: kind = .failed; finished.remove(key)
        case .done: kind = .finished; finished.insert(key)
        case .working: finished.remove(key); return
        case .idle: return
        }
        pending[key] = Notice.Item(kind: kind, agent: thread)
    }

    private mutating func forgetMachines(notIn present: Set<String>) {
        machines = machines.filter { present.contains($0.key) }
        pending = pending.filter { present.contains($0.key.machine) }
        finished = finished.filter { present.contains($0.machine) }
    }

    private mutating func flush(afterQuiet: Bool) -> Notice? {
        due = nil
        guard !pending.isEmpty else { return nil }
        let items = pending.values.sorted {
            ($0.kind.rawValue, $1.agent.updatedAt, $0.agent.id) < ($1.kind.rawValue, $0.agent.updatedAt, $1.agent.id)
        }
        pending = [:]
        return Notice(items: items, afterQuiet: afterQuiet)
    }
}
