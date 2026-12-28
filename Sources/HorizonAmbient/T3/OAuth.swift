import Foundation
import CryptoKit

/// PKCE values for one sign-in (RFC 7636).
public struct PKCE: Sendable {
    public let verifier: String
    public let state: String
    public var challenge: String { Self.challenge(for: verifier) }

    public init() {
        verifier = Self.random()
        state = Self.random()
    }

    static func challenge(for verifier: String) -> String { base64URL(Array(SHA256.hash(data: Data(verifier.utf8)))) }

    private static func random() -> String {
        // SystemRandomNumberGenerator is cryptographically secure on macOS.
        var generator = SystemRandomNumberGenerator()
        return base64URL((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    private static func base64URL(_ bytes: [UInt8]) -> String {
        Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

public enum OAuthError: Error, Equatable {
    case badAddress(String)
    case notSupported(String)
    /// The callback did not belong to the sign-in this app started.
    case mismatchedCallback
    case denied(String)
    case failed(Int)
}

extension OAuthError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .badAddress(let reason), .notSupported(let reason): reason
        case .mismatchedCallback: "That sign-in reply did not match this request. Try again."
        case .denied(let reason): "Sign-in was not approved (\(reason))."
        case .failed(let status): "Sign-in failed (HTTP \(status))."
        }
    }
}

/// Reads the query of an OAuth redirect and accepts it only for the matching sign-in.
public enum OAuthCallback {
    public static func code(from url: URL, state: String, issuer: String? = nil) throws -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            let matches = items.filter { $0.name == name }
            return matches.count == 1 ? matches[0].value : nil
        }
        guard value("state") == state else { throw OAuthError.mismatchedCallback }
        if let issuer, value("iss") != issuer { throw OAuthError.mismatchedCallback }
        // Only the short error code: a server-written description is not shown as the app's words.
        if let error = value("error") { throw OAuthError.denied(String(error.prefix(40))) }
        guard let code = value("code"), !code.isEmpty else { throw OAuthError.mismatchedCallback }
        return code
    }

    /// The URL asked for in the first line of a loopback HTTP request, if it is for `path`.
    public static func url(fromHTTPRequest request: String, port: Int, path: String = "/callback") -> URL? {
        let parts = request.prefix { $0 != "\r\n" && $0 != "\n" && $0 != "\r" }.split(separator: " ")
        guard parts.count == 3, parts[0] == "GET", parts[2].hasPrefix("HTTP/1.") else { return nil }
        guard let url = URL(string: "http://127.0.0.1:\(port)\(parts[1])"), url.host == "127.0.0.1", url.path == path else { return nil }
        return url
    }
}
