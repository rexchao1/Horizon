import Foundation

public enum MCPError: Error, Equatable {
    /// The session ended or was revoked. Only signing in again helps.
    case signInNeeded
    case busy(retryAfter: TimeInterval?)
    case http(Int)
    case tool(String)
    case malformed
}

/// A small MCP client: Streamable HTTP, tool calls only.
public actor MCPClient {
    private static let protocolVersion = "2025-06-18"
    private let endpoint: URL
    private let token: String
    private let transport: any HTTPTransport
    private var sessionID: String?
    private var nextID = 1

    public init(endpoint: URL, token: String, transport: any HTTPTransport) {
        self.endpoint = endpoint; self.token = token; self.transport = transport
    }

    /// Calls a tool and decodes its structured result.
    public func call<Result: Decodable & Sendable>(_ tool: String, _ arguments: [String: any Sendable] = [:], as type: Result.Type) async throws -> Result {
        let body: Data
        do {
            body = try await openedCall(tool, arguments)
        } catch MCPError.http(404) {
            // The server restarted and forgot the session. Open another and try once more.
            sessionID = nil
            body = try await openedCall(tool, arguments)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom(Self.date)
        // A failed tool call carries a different shape, so look for failure before decoding the result.
        guard let status = try? decoder.decode(CallStatus.self, from: body) else { throw MCPError.malformed }
        if let error = status.error { throw MCPError.tool(error.message) }
        if status.result?.isError == true { throw MCPError.tool(status.result?.content?.first?.text ?? "The tool failed.") }
        guard let envelope = try? decoder.decode(CallEnvelope<Result>.self, from: body), let result = envelope.result?.structuredContent else {
            throw MCPError.malformed
        }
        return result
    }

    private func openedCall(_ tool: String, _ arguments: [String: any Sendable]) async throws -> Data {
        if sessionID == nil { try await open() }
        return try await post(["jsonrpc": "2.0", "id": takeID(), "method": "tools/call", "params": ["name": tool, "arguments": arguments]])
    }

    private func open() async throws {
        _ = try await post([
            "jsonrpc": "2.0", "id": takeID(), "method": "initialize",
            "params": ["protocolVersion": Self.protocolVersion, "capabilities": [String: String](), "clientInfo": ["name": "Horizon", "version": "1"]] as [String: Any],
        ])
        _ = try await post(["jsonrpc": "2.0", "method": "notifications/initialized"])
    }

    private func takeID() -> Int { defer { nextID += 1 }; return nextID }

    private func post(_ message: [String: Any]) async throws -> Data {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let sessionID {
            request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
            request.setValue(Self.protocolVersion, forHTTPHeaderField: "Mcp-Protocol-Version")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: message)
        let (data, response) = try await transport.send(request)
        switch response.statusCode {
        case 200..<300: break
        case 401, 403: throw MCPError.signInNeeded
        case 429, 503: throw MCPError.busy(retryAfter: retryAfter(response))
        default: throw MCPError.http(response.statusCode)
        }
        if let id = response.value(forHTTPHeaderField: "Mcp-Session-Id") { sessionID = id }
        let isStream = response.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("text/event-stream") == true
        return isStream ? Self.lastResponse(inEventStream: data) : data
    }

    /// The JSON-RPC response in an SSE body; earlier events may be notifications.
    static func lastResponse(inEventStream data: Data) -> Data {
        let normalized = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        let messages = normalized.components(separatedBy: "\n\n").map { event in
            event.split(separator: "\n").filter { $0.hasPrefix("data:") }
                .map { $0.dropFirst(5).drop { $0 == " " } }.joined(separator: "\n")
        }
        return Data((messages.last { $0.contains("\"result\"") || $0.contains("\"error\"") } ?? "").utf8)
    }

    @Sendable private static func date(_ decoder: any Decoder) throws -> Date {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        if let date = try? Date(text, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)) { return date }
        if let date = try? Date(text, strategy: .iso8601) { return date }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an ISO 8601 date")
    }
}

private struct CallStatus: Decodable {
    struct ToolResult: Decodable {
        struct Content: Decodable { let text: String? }
        let isError: Bool?
        let content: [Content]?
    }
    struct Failure: Decodable { let message: String }
    let result: ToolResult?
    let error: Failure?
}

private struct CallEnvelope<Value: Decodable>: Decodable {
    struct ToolResult: Decodable { let structuredContent: Value? }
    let result: ToolResult?
}
