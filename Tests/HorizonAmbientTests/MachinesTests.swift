import Foundation
import Testing
@testable import HorizonAmbient

private final class MemoryStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var saved: [T3Credential] = []
    private let failsToSave: Bool
    init(failsToSave: Bool = false) { self.failsToSave = failsToSave }
    func load() throws -> [T3Credential] { lock.withLock { saved } }
    func save(_ credentials: [T3Credential]) throws {
        if failsToSave { throw KeychainCredentialStore.Failure(status: -1) }
        lock.withLock { saved = credentials }
    }
}

/// Approves at once, as if the user had.
private struct Approves: T3Authorizer {
    func authorize(_ begin: @Sendable (URL) async throws -> T3SignIn) async throws -> (T3SignIn, callback: URL) {
        let redirect = URL(string: "http://127.0.0.1:47001/callback")!
        let signIn = try await begin(redirect)
        return (signIn, redirect.appending([("code", "abc"), ("state", signIn.pkce.state), ("iss", "https://box.example")]))
    }
}

private func transport() -> FakeTransport {
    FakeTransport { request, count in
        switch request.url!.path {
        case "/.well-known/oauth-authorization-server":
            .json(#"{"issuer":"https://box.example","authorization_endpoint":"https://box.example/a","token_endpoint":"https://box.example/t","registration_endpoint":"https://box.example/r","code_challenge_methods_supported":["S256"]}"#)
        case "/r": .json(#"{"client_id":"client"}"#)
        case "/t": .json(#"{"access_token":"tkn\#(count)","expires_in":3600,"scope":"orchestration:read"}"#)
        case "/oauth/mcp/revoke": .json("")
        default: .json("", status: 500)
        }
    }
}

private func machines(_ store: MemoryStore, _ fake: FakeTransport) -> T3Machines {
    T3Machines(store: store, transport: fake, monitor: AgentMonitor(transport: fake, sleep: { _ in try await Task.sleep(for: .seconds(60)) }, onChange: { _ in }))
}

private func revoked(_ fake: FakeTransport) async -> [String] {
    await fake.requests.filter { $0.url?.path == "/oauth/mcp/revoke" }.map(\.bodyText)
}

@Test func nothingConnectsWithoutAMachine() async throws {
    let fake = transport()
    try await machines(MemoryStore(), fake).start()
    #expect(await fake.requests.isEmpty)
}

@Test func addingAgainReplacesAndRemovingRevokes() async throws {
    let store = MemoryStore(), fake = transport()
    let subject = machines(store, fake)
    let first = try await subject.add("box.example", using: Approves())
    let second = try await subject.add("box.example", using: Approves())
    #expect(try store.load() == [second])
    #expect(await revoked(fake) == ["token=\(first.token)"])
    #expect(try await subject.remove(second))
    #expect(try store.load().isEmpty)
    #expect(await revoked(fake).last == "token=\(second.token)")
}

@Test func unsavedGrantIsRevoked() async {
    let fake = transport()
    let subject = machines(MemoryStore(failsToSave: true), fake)
    await #expect(throws: KeychainCredentialStore.Failure.self) { try await subject.add("box.example", using: Approves()) }
    #expect(await revoked(fake).count == 1)
}

@Test(.timeLimit(.minutes(1))) func listenerHandsBackTheReply() async throws {
    let listener = try await LoopbackListener.start()
    defer { listener.stop() }
    let url = listener.redirect.appending([("code", "abc")])
    let (_, response) = try await URLSession(configuration: .ephemeral).data(from: url)
    #expect((response as? HTTPURLResponse)?.statusCode == 200)
    #expect(await listener.callback() == url)
}

@Test(.timeLimit(.minutes(1))) func stoppedListenerGivesNothing() async throws {
    let listener = try await LoopbackListener.start()
    listener.stop()
    #expect(await listener.callback() == nil)
}
