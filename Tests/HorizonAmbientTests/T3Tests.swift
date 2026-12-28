import Foundation
import Testing
@testable import HorizonAmbient

private let endpoint = URL(string: "https://box.example/mcp")!
private let redirect = URL(string: "http://127.0.0.1:47001/callback")!

private func metadata(token: String = "https://box.example/oauth/mcp/token") -> String {
    #"{"issuer":"https://box.example","authorization_endpoint":"https://box.example/oauth/mcp/authorize","token_endpoint":"\#(token)","registration_endpoint":"https://box.example/oauth/mcp/register","code_challenge_methods_supported":["S256"]}"#
}

private func signInTransport(scope: String = "orchestration:read") -> FakeTransport {
    FakeTransport { request, _ in
        switch request.url!.path {
        case "/.well-known/oauth-authorization-server": .json(metadata())
        case "/oauth/mcp/register": .json(#"{"client_id":"client"}"#, status: 201)
        case "/oauth/mcp/token": .json(#"{"access_token":"tkn","token_type":"Bearer","expires_in":2592000,"scope":"\#(scope)"}"#)
        case "/oauth/mcp/revoke": .json("")
        default: .json("{}", status: 404)
        }
    }
}

@Test func pkceMatchesTheRFC() {
    #expect(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    #expect(PKCE().verifier != PKCE().verifier)
    #expect(PKCE().verifier.count == 43)
}

@Test func addressesAreHTTPSOrLoopback() throws {
    #expect(try T3SignIn.endpoint(from: " box.example ").absoluteString == "https://box.example/mcp")
    #expect(try T3SignIn.endpoint(from: "https://box.example/mcp?x=1").absoluteString == "https://box.example/mcp")
    #expect(try T3SignIn.endpoint(from: "http://127.0.0.1:3773").absoluteString == "http://127.0.0.1:3773/mcp")
    for bad in ["http://192.168.1.4:3773", "http://box.example", "https://user:pw@box.example", "ftp://box.example", "https://box.example/pair", "", "https://"] {
        #expect(throws: OAuthError.self) { try T3SignIn.endpoint(from: bad) }
    }
}

@Test func signInAsksForReadOnlyAndKeepsTheTokenHidden() async throws {
    let transport = signInTransport()
    let signIn = try await T3SignIn.begin(endpoint: endpoint, redirect: redirect, transport: transport)
    let query = URLComponents(url: signIn.authorizationURL, resolvingAgainstBaseURL: false)!.queryItems!
    #expect(query.first { $0.name == "scope" }?.value == "orchestration:read")
    #expect(query.first { $0.name == "code_challenge_method" }?.value == "S256")
    let state = signIn.pkce.state
    let good = redirect.appending([("code", "abc"), ("state", state), ("iss", "https://box.example")])
    let credential = try await signIn.finish(callback: good, transport: transport)
    #expect(credential.token == "tkn")
    #expect(!"\(credential) \(String(reflecting: credential))".contains("tkn"))

    for bad in [
        redirect.appending([("code", "abc"), ("state", "other"), ("iss", "https://box.example")]),
        redirect.appending([("code", "abc"), ("state", state), ("iss", "https://evil.example")]),
        redirect.appending([("code", "abc"), ("state", state)]),
        redirect.appending([("code", "a"), ("code", "b"), ("state", state), ("iss", "https://box.example")]),
        redirect.appending([("error", "access_denied"), ("state", state), ("iss", "https://box.example")]),
    ] {
        await #expect(throws: OAuthError.self) { try await signIn.finish(callback: bad, transport: transport) }
    }
}

@Test func signInRefusesAnotherOrigin() async {
    let transport = FakeTransport { _, _ in .json(metadata(token: "https://evil.example/token")) }
    await #expect(throws: OAuthError.self) { try await T3SignIn.begin(endpoint: endpoint, redirect: redirect, transport: transport) }
}

@Test func broaderGrantIsRevokedNotKept() async throws {
    let transport = signInTransport(scope: "orchestration:read orchestration:operate")
    let signIn = try await T3SignIn.begin(endpoint: endpoint, redirect: redirect, transport: transport)
    let callback = redirect.appending([("code", "abc"), ("state", signIn.pkce.state), ("iss", "https://box.example")])
    await #expect(throws: OAuthError.self) { try await signIn.finish(callback: callback, transport: transport) }
    #expect(await transport.requests.last?.url?.path == "/oauth/mcp/revoke")
}

@Test func loopbackListenerReadsOnlyTheCallback() {
    #expect(OAuthCallback.url(fromHTTPRequest: "GET /callback?code=1 HTTP/1.1\r\nHost: x\r\n\r\n", port: 5)?.absoluteString == "http://127.0.0.1:5/callback?code=1")
    for bad in ["GET /favicon.ico HTTP/1.1\r\n", "POST /callback HTTP/1.1\r\n", "GET @evil.example/callback HTTP/1.1\r\n", "GET /callback", ""] {
        #expect(OAuthCallback.url(fromHTTPRequest: bad, port: 5) == nil)
    }
}

// MARK: Reading

private func machine(links: String = "[]", linkedFails: Bool = false) -> FakeTransport {
    FakeTransport { request, _ in
        switch request.rpc["method"] as? String {
        case "initialize": return .json(#"{"jsonrpc":"2.0","id":1,"result":{}}"#, headers: ["Mcp-Session-Id": "s1"])
        case "notifications/initialized": return .json("", status: 202)
        default: break
        }
        switch request.tool {
        case "t3_environment_read": return structured(#"{"environmentId":"own","label":"Studio"}"#)
        case "t3_environment_links": return structured(#"{"links":\#(links)}"#)
        case "t3_thread_list":
            if linkedFails, request.toolArguments["environmentId"] != nil {
                return .json(#"{"jsonrpc":"2.0","id":1,"result":{"content":[{"type":"text","text":"offline"}],"isError":true}}"#)
            }
            return .init(body: payload("thread-list"))
        default: return .json("{}", status: 500)
        }
    }
}

private func reader(_ transport: FakeTransport) -> T3Reader {
    T3Reader(client: MCPClient(endpoint: endpoint, token: "tkn", transport: transport))
}

@Test func recordedThreadsMapToPhases() async throws {
    let transport = machine()
    let agents = try await reader(transport).snapshot()
    let phases = Dictionary(uniqueKeysWithValues: agents.threads.map { ($0.title, $0.phase) })
    #expect(phases == ["Finished": .done, "Asks a question": .needsYou, "Busy": .working, "Broken": .failed, "Stopped": .idle, "Background": .working, "From the future": .idle])
    #expect(agents.ranked.first?.title == "Asks a question")
    #expect(agents.machines.map(\.name) == ["Studio"])
    let calls = await transport.requests.filter { $0.tool != nil }
    #expect(calls.allSatisfy { $0.value(forHTTPHeaderField: "Mcp-Session-Id") == "s1" && $0.value(forHTTPHeaderField: "Authorization") == "Bearer tkn" })
    #expect(Set(calls.compactMap(\.tool)) == ["t3_environment_read", "t3_environment_links", "t3_thread_list"])
}

@Test func linkedMachineFailureKeepsTheRest() async throws {
    let links = #"[{"environmentId":"b","label":"Workshop","status":"reachable"},{"environmentId":"c","label":"Attic","status":"unreachable"}]"#
    let agents = try await reader(machine(links: links, linkedFails: true)).snapshot()
    #expect(agents.machines.map(\.link) == [.connected, .unreachable("It did not answer."), .unreachable("It is offline.")])
    #expect(agents.threads.count == 7)
    let both = try await reader(machine(links: links)).snapshot()
    #expect(both.threads.count == 14)
}

@Test func forgottenSessionIsReopened() async throws {
    let transport = FakeTransport { request, count in
        if request.rpc["method"] as? String != "tools/call" { return .json(#"{"jsonrpc":"2.0","id":1,"result":{}}"#, headers: ["Mcp-Session-Id": "s\(count)"]) }
        return request.value(forHTTPHeaderField: "Mcp-Session-Id") == "s2" ? .json("", status: 404) : structured(#"{"environmentId":"e","label":"L"}"#)
    }
    let client = MCPClient(endpoint: endpoint, token: "t", transport: transport)
    let environment = try await client.call("t3_environment_read", as: T3Reader.Environment.self)
    #expect(environment.label == "L")
}

@Test func errorsKeepTheirMeaning() async {
    func result(_ reply: FakeTransport.Reply) async -> MCPError? {
        let client = MCPClient(endpoint: endpoint, token: "t", transport: FakeTransport { _, _ in reply })
        do { _ = try await client.call("x", as: T3Reader.Environment.self); return nil } catch { return error as? MCPError }
    }
    #expect(await result(.json("", status: 401)) == .signInNeeded)
    #expect(await result(.json("", status: 429, headers: ["Retry-After": "9"])) == .busy(retryAfter: 9))
    #expect(await result(.json("not json")) == .malformed)
    #expect(await result(.json(#"{"error":{"code":-1,"message":"no"}}"#)) == .tool("no"))
}

@Test func eventStreamRepliesAreRead() {
    let body = "event: message\r\ndata: {\"method\":\"note\"}\r\n\r\nevent: message\r\ndata: {\"id\":1,\"result\":{}}\r\n\r\n"
    #expect(String(decoding: MCPClient.lastResponse(inEventStream: Data(body.utf8)), as: UTF8.self) == "{\"id\":1,\"result\":{}}")
}

@Test func reconnectBacksOffAndRecovers() {
    var policy = ReconnectPolicy()
    let delays = (0..<12).map { _ in policy.failed(URLError(.timedOut), jitter: 1)! }
    #expect(delays.prefix(4) == [2, 4, 8, 16])
    #expect(delays.max() == 300)
    do { let next = policy.failed(MCPError.busy(retryAfter: 900), jitter: 0); #expect(next == 900) }
    do { let next = policy.failed(MCPError.signInNeeded); #expect(next == nil) }
    do { let next = policy.succeeded(); #expect(next == 15) }
    do { let next = policy.failed(URLError(.timedOut), jitter: 0); #expect(next == 1) }
}
