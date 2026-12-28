import Foundation

/// Gets the user's approval for a sign-in and brings back the reply.
public protocol T3Authorizer: Sendable {
    /// Starts listening for the reply, has `begin` prepare a sign-in that returns there, shows its
    /// page, and returns both. Throws `CancellationError` when the user closes the page.
    func authorize(_ begin: @Sendable (_ redirect: URL) async throws -> T3SignIn) async throws -> (T3SignIn, callback: URL)
}

/// The machines the user added. Nothing connects until there is one.
public actor T3Machines {
    private let store: any CredentialStore
    private let transport: any HTTPTransport
    private let monitor: AgentMonitor

    public init(store: any CredentialStore, transport: any HTTPTransport, monitor: AgentMonitor) {
        self.store = store; self.transport = transport; self.monitor = monitor
    }

    public func machines() throws -> [T3Credential] { try store.load() }

    /// Watches the saved machines, if there are any.
    public func start() async throws {
        let saved = try store.load()
        guard !saved.isEmpty else { return }
        await monitor.setCredentials(saved)
        await monitor.resume()
    }

    /// Signs in to the machine at `address` with a read-only grant and starts watching it.
    @discardableResult
    public func add(_ address: String, using authorizer: any T3Authorizer) async throws -> T3Credential {
        let endpoint = try T3SignIn.endpoint(from: address)
        let transport = transport
        let (signIn, callback) = try await authorizer.authorize { redirect in
            try await T3SignIn.begin(endpoint: endpoint, redirect: redirect, transport: transport)
        }
        let credential = try await signIn.finish(callback: callback, transport: transport)
        // Signing in again replaces the old session, on the machine too.
        let replaced: [T3Credential], updated: [T3Credential]
        do {
            let saved = try store.load()
            replaced = saved.filter { $0.endpoint == endpoint }
            updated = saved.filter { $0.endpoint != endpoint } + [credential]
            try store.save(updated)
        } catch {
            // A grant that cannot be kept is not left behind on the machine.
            try? await T3SignIn.revoke(credential.token, at: endpoint, transport: transport)
            throw error
        }
        await monitor.setCredentials(updated)
        await monitor.resume()
        for old in replaced { try? await T3SignIn.revoke(old.token, at: old.endpoint, transport: transport) }
        return credential
    }

    /// Forgets the machine here, then ends its session there. `false` means the machine did not
    /// answer, and the user should revoke Horizon in its settings.
    public func remove(_ credential: T3Credential) async throws -> Bool {
        let remaining = try store.load().filter { $0 != credential }
        try store.save(remaining)
        await monitor.setCredentials(remaining)
        do {
            try await T3SignIn.revoke(credential.token, at: credential.endpoint, transport: transport)
            return true
        } catch {
            return false
        }
    }
}
