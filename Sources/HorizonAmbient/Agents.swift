import Foundation

public enum AgentPhase: String, Sendable, Codable {
    case needsYou, working, done, failed, idle
}

public struct AgentThread: Sendable, Equatable, Identifiable {
    public var id: String
    public var environmentID: String
    public var machine: String
    public var title: String
    public var phase: AgentPhase
    public var updatedAt: Date

    public init(id: String, environmentID: String, machine: String, title: String, phase: AgentPhase, updatedAt: Date) {
        self.id = id; self.environmentID = environmentID; self.machine = machine
        self.title = title; self.phase = phase; self.updatedAt = updatedAt
    }
}

public struct MachineStatus: Sendable, Equatable, Identifiable {
    public enum Link: Sendable, Equatable {
        case connected
        case reconnecting(String)
        case signInNeeded
        case unreachable(String)
    }
    public var id: String
    public var name: String
    public var link: Link
    public var lastSeen: Date?

    public init(id: String, name: String, link: Link, lastSeen: Date?) {
        self.id = id; self.name = name; self.link = link; self.lastSeen = lastSeen
    }
}

public struct AgentState: Sendable, Equatable {
    public var machines: [MachineStatus]
    public var threads: [AgentThread]

    public init(machines: [MachineStatus] = [], threads: [AgentThread] = []) {
        self.machines = machines; self.threads = threads
    }

    /// Needs-you first, then failures, running work and finished work; newest first within each.
    public var ranked: [AgentThread] {
        let order: [AgentPhase: Int] = [.needsYou: 0, .failed: 1, .working: 2, .done: 3, .idle: 4]
        return threads.sorted {
            (order[$0.phase]!, $1.updatedAt, $0.id) < (order[$1.phase]!, $0.updatedAt, $1.id)
        }
    }

    public func count(_ phase: AgentPhase) -> Int { threads.count { $0.phase == phase } }

    /// Oldest confirmation among machines that are not answering now.
    public var staleSince: Date? {
        machines.filter { $0.link != .connected }.compactMap(\.lastSeen).min()
    }
}
