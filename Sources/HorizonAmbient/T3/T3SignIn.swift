import Foundation

/// A T3 Code machine this app may read. `token` belongs in the Keychain and is redacted in logs.
public struct T3Credential: Sendable, Codable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public var endpoint: URL
    public var clientID: String
    public var token: String
    public var expiresAt: Date

    public init(endpoint: URL, clientID: String, token: String, expiresAt: Date) {
        self.endpoint = endpoint; self.clientID = clientID; self.token = token; self.expiresAt = expiresAt
    }
    public var description: String { "T3Credential(\(endpoint.host ?? "?"), token: hidden)" }
    public var debugDescription: String { description }
}

/// T3 Code's documented sign-in for outside clients: OAuth with dynamic registration and PKCE,
/// asking for read-only access.
public struct T3SignIn: Sendable {
    public let endpoint: URL
    public let redirect: URL
    public let authorizationURL: URL
    let clientID: String
    let issuer: String
    let tokenEndpoint: URL
    let pkce: PKCE

    /// Accepts what a person pastes: a host, an address, or the full MCP URL.
    public static func endpoint(from input: String) throws -> URL {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard var parts = URLComponents(string: text), let host = parts.host?.lowercased(), !host.isEmpty else {
            throw OAuthError.badAddress("That is not a web address.")
        }
        guard parts.user == nil, parts.password == nil else { throw OAuthError.badAddress("Leave the password out of the address.") }
        let loopback = ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)
        guard parts.scheme == "https" || (parts.scheme == "http" && loopback) else {
            throw OAuthError.badAddress("T3 Code sign-in needs an https address. Turn on T3 Connect or Tailscale HTTPS on that machine.")
        }
        guard ["", "/", "/mcp", "/mcp/"].contains(parts.path) else { throw OAuthError.badAddress("Use the machine's MCP URL. It ends in /mcp.") }
        parts.path = "/mcp"; parts.query = nil; parts.fragment = nil
        guard let url = parts.url else { throw OAuthError.badAddress("That is not a web address.") }
        return url
    }

    public static func begin(endpoint: URL, redirect: URL, transport: any HTTPTransport) async throws -> T3SignIn {
        struct Metadata: Decodable {
            let issuer: String
            let authorization_endpoint, token_endpoint, registration_endpoint: URL
            let code_challenge_methods_supported: [String]
        }
        struct Registration: Decodable { let client_id: String }

        let metadataURL = URL(string: "/.well-known/oauth-authorization-server", relativeTo: endpoint)!.absoluteURL
        let metadata = try await decode(Metadata.self, URLRequest(url: metadataURL), transport)
        // Every address must be on the machine the user typed, or a hostile page could redirect the sign-in.
        let origin = Origin(endpoint)
        guard let issuer = URL(string: metadata.issuer), Origin(issuer) == origin,
              [metadata.authorization_endpoint, metadata.token_endpoint, metadata.registration_endpoint].allSatisfy({ Origin($0) == origin })
        else { throw OAuthError.notSupported("That machine points sign-in at a different address.") }
        guard metadata.code_challenge_methods_supported.contains("S256") else {
            throw OAuthError.notSupported("That machine does not support secure sign-in.")
        }

        var register = URLRequest(url: metadata.registration_endpoint)
        register.httpMethod = "POST"
        register.setValue("application/json", forHTTPHeaderField: "Content-Type")
        register.httpBody = try JSONSerialization.data(withJSONObject: ["client_name": "Horizon", "redirect_uris": [redirect.absoluteString]])
        let client = try await decode(Registration.self, register, transport)

        let pkce = PKCE()
        let authorization = metadata.authorization_endpoint.appending([
            ("response_type", "code"), ("client_id", client.client_id), ("redirect_uri", redirect.absoluteString),
            ("code_challenge", pkce.challenge), ("code_challenge_method", "S256"), ("state", pkce.state),
            ("resource", endpoint.absoluteString), ("scope", "orchestration:read"),
        ])
        return T3SignIn(endpoint: endpoint, redirect: redirect, authorizationURL: authorization, clientID: client.client_id,
                        issuer: metadata.issuer, tokenEndpoint: metadata.token_endpoint, pkce: pkce)
    }

    public func finish(callback: URL, now: Date = Date(), transport: any HTTPTransport) async throws -> T3Credential {
        struct Token: Decodable { let access_token: String; let expires_in: Double; let scope: String }
        let code = try OAuthCallback.code(from: callback, state: pkce.state, issuer: issuer)
        let token = try await Self.decode(Token.self, .form(tokenEndpoint, [
            ("grant_type", "authorization_code"), ("code", code), ("redirect_uri", redirect.absoluteString),
            ("client_id", clientID), ("code_verifier", pkce.verifier), ("resource", endpoint.absoluteString),
        ]), transport)
        // The approval page lets the user grant more than was asked. This app keeps read-only grants only.
        guard token.scope == "orchestration:read" else {
            try? await Self.revoke(token.access_token, at: endpoint, transport: transport)
            throw OAuthError.notSupported("Choose Read only on the approval page. This app never needs more.")
        }
        return T3Credential(endpoint: endpoint, clientID: clientID, token: token.access_token, expiresAt: now.addingTimeInterval(token.expires_in))
    }

    /// Ends the session on the machine, so removing it here leaves nothing behind there.
    public static func revoke(_ token: String, at endpoint: URL, transport: any HTTPTransport) async throws {
        let url = URL(string: "/oauth/mcp/revoke", relativeTo: endpoint)!.absoluteURL
        let (_, response) = try await transport.send(.form(url, [("token", token)]))
        guard response.statusCode < 300 else { throw OAuthError.failed(response.statusCode) }
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ request: URLRequest, _ transport: any HTTPTransport) async throws -> T {
        let (data, response) = try await transport.send(request)
        guard (200..<300).contains(response.statusCode) else { throw OAuthError.failed(response.statusCode) }
        do { return try JSONDecoder().decode(type, from: data) } catch {
            throw OAuthError.notSupported("That address did not answer like a T3 Code machine.")
        }
    }
}
