import Foundation

/// Reads one T3 Code sign-in: that machine, and the machines linked to it.
/// Uses only read tools listed in T3 Code's outside-agents documentation.
public actor T3Reader {
    private let client: MCPClient
    private var ownID: String?
    private var ownName = "T3 Code"
    /// Last good answer per environment, so a machine that drops out keeps its dated status.
    private var known: [String: (threads: [AgentThread], at: Date, name: String)] = [:]

    public init(client: MCPClient) { self.client = client }

    struct ThreadRow: Decodable, Sendable {
        let threadId, title, status: String
        let waitingForInput: Bool?
        let pendingBackgroundTasks: [Ignored]?
        let updatedAt: Date
    }
    struct Ignored: Decodable, Sendable { init(from decoder: any Decoder) throws {} }
    struct ThreadList: Decodable, Sendable { let threads: [ThreadRow] }
    struct Environment: Decodable, Sendable { let environmentId, label: String }
    struct Links: Decodable, Sendable {
        struct Link: Decodable, Sendable { let environmentId, label, status: String }
        let links: [Link]
    }

    public func snapshot(now: Date = Date()) async throws -> AgentState {
        if ownID == nil {
            let environment = try await client.call("t3_environment_read", as: Environment.self)
            ownID = environment.environmentId
            ownName = environment.label
        }
        let own = ownID!
        // This machine must answer; otherwise the whole connection is down and the caller backs off.
        known[own] = (try await threads(in: nil, environmentID: own, machine: ownName), now, ownName)
        var machines = [MachineStatus(id: own, name: ownName, link: .connected, lastSeen: now)]

        let links = try await client.call("t3_environment_links", as: Links.self).links
        for link in links {
            var status = MachineStatus(id: link.environmentId, name: link.label, link: .connected, lastSeen: known[link.environmentId]?.at)
            switch link.status {
            case "reachable":
                do {
                    known[link.environmentId] = (try await threads(in: link.environmentId, environmentID: link.environmentId, machine: link.label), now, link.label)
                    status.lastSeen = now
                } catch MCPError.signInNeeded {
                    throw MCPError.signInNeeded
                } catch {
                    status.link = .unreachable("It did not answer.")
                }
            case "expired": status.link = .unreachable("Its link expired. Link it again in T3 Code.")
            default: status.link = .unreachable("It is offline.")
            }
            machines.append(status)
        }
        let present = Set(machines.map(\.id))
        known = known.filter { present.contains($0.key) }
        return AgentState(machines: machines, threads: machines.flatMap { known[$0.id]?.threads ?? [] })
    }

    private func threads(in environment: String?, environmentID: String, machine: String) async throws -> [AgentThread] {
        var arguments: [String: any Sendable] = ["allProjects": true, "settled": false, "snoozed": false, "limit": 50]
        if let environment { arguments["environmentId"] = environment }
        return try await client.call("t3_thread_list", arguments, as: ThreadList.self).threads.map {
            AgentThread(id: $0.threadId, environmentID: environmentID, machine: machine, title: $0.title, phase: Self.phase($0), updatedAt: $0.updatedAt)
        }
    }

    static func phase(_ row: ThreadRow) -> AgentPhase {
        if row.waitingForInput == true { return .needsYou }
        switch row.status {
        case "waiting", "preparing", "queued", "starting", "running": return .working
        case "completed": return row.pendingBackgroundTasks?.isEmpty == false ? .working : .done
        case "failed": return .failed
        // Interrupted, cancelled and rolled back were someone's choice; unknown future states claim nothing.
        default: return .idle
        }
    }
}
