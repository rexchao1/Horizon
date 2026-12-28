import Foundation

/// Watches every signed-in T3 Code machine and publishes one merged picture.
/// Each sign-in has its own loop, so one that is down never delays the others.
public actor AgentMonitor {
    private struct Connection {
        var credential: T3Credential
        var reader: T3Reader
        var agents: AgentState
        var task: Task<Void, Never>?
    }

    private let transport: any HTTPTransport
    private let policy: ReconnectPolicy
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let onChange: @Sendable (AgentState) -> Void
    private var connections: [Connection] = []
    private var isRunning = false
    private var last: AgentState?

    public init(
        transport: any HTTPTransport, policy: ReconnectPolicy = .init(),
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        onChange: @escaping @Sendable (AgentState) -> Void
    ) {
        self.transport = transport; self.policy = policy; self.sleep = sleep; self.onChange = onChange
    }

    /// Replaces the set of sign-ins. Unchanged ones keep running.
    public func setCredentials(_ credentials: [T3Credential]) {
        for connection in connections where !credentials.contains(connection.credential) { connection.task?.cancel() }
        connections = credentials.map { credential in
            if let existing = connections.first(where: { $0.credential == credential }) { return existing }
            let client = MCPClient(endpoint: credential.endpoint, token: credential.token, transport: transport)
            let host = credential.endpoint.host ?? "T3 Code"
            let waiting = MachineStatus(id: credential.endpoint.absoluteString, name: host, link: .reconnecting("Connecting."), lastSeen: nil)
            return Connection(credential: credential, reader: T3Reader(client: client), agents: AgentState(machines: [waiting]))
        }
        if isRunning { startLoops() }
        publish()
    }

    /// Starts, or asks again at once after the network or the Mac comes back.
    public func resume() {
        isRunning = true
        for index in connections.indices {
            connections[index].task?.cancel()
            connections[index].task = nil
        }
        startLoops()
    }

    public func pause() {
        isRunning = false
        for index in connections.indices {
            connections[index].task?.cancel()
            connections[index].task = nil
        }
    }

    private func startLoops() {
        for index in connections.indices where connections[index].task == nil {
            let credential = connections[index].credential
            connections[index].task = Task { await self.watch(credential) }
        }
    }

    private func watch(_ credential: T3Credential) async {
        guard let reader = connections.first(where: { $0.credential == credential })?.reader else { return }
        var policy = policy
        while !Task.isCancelled {
            var wait: TimeInterval?
            do {
                if credential.expiresAt <= Date() { throw MCPError.signInNeeded }
                let agents = try await reader.snapshot()
                try Task.checkCancellation()
                change(credential) { $0.agents = agents }
                wait = policy.succeeded()
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                wait = policy.failed(error)
                let link: MachineStatus.Link = wait == nil ? .signInNeeded : .reconnecting("Trying again.")
                change(credential) { connection in
                    // Never answered yet: say so rather than show nothing.
                    if connection.agents.machines.isEmpty {
                        connection.agents.machines = [MachineStatus(id: credential.endpoint.absoluteString, name: credential.endpoint.host ?? "Machine", link: link, lastSeen: nil)]
                    }
                    for index in connection.agents.machines.indices { connection.agents.machines[index].link = link }
                }
            }
            guard let wait else { return }
            do { try await sleep(wait) } catch { return }
        }
    }

    private func change(_ credential: T3Credential, _ edit: (inout Connection) -> Void) {
        guard let index = connections.firstIndex(where: { $0.credential == credential }) else { return }
        edit(&connections[index])
        publish()
    }

    /// A machine can be reached twice: signed in directly and linked from another. The answering route wins.
    private func publish() {
        var machines: [MachineStatus] = [], threads: [String: [AgentThread]] = [:]
        for connection in connections {
            for machine in connection.agents.machines {
                let own = connection.agents.threads.filter { $0.environmentID == machine.id }
                if let index = machines.firstIndex(where: { $0.id == machine.id }) {
                    guard machines[index].link != .connected, machine.link == .connected else { continue }
                    machines[index] = machine
                } else {
                    machines.append(machine)
                }
                threads[machine.id] = own
            }
        }
        let update = AgentState(machines: machines, threads: machines.flatMap { threads[$0.id] ?? [] })
        guard update != last else { return }
        last = update
        onChange(update)
    }
}
