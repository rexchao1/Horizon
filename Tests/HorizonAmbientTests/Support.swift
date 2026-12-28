import Foundation
@testable import HorizonAmbient

/// Answers requests from a script and keeps them for inspection.
actor FakeTransport: HTTPTransport {
    struct Reply: Sendable {
        var status = 200
        var body = Data()
        var headers: [String: String] = ["Content-Type": "application/json"]
        static func json(_ text: String, status: Int = 200, headers: [String: String] = [:]) -> Reply {
            Reply(status: status, body: Data(text.utf8), headers: ["Content-Type": "application/json"].merging(headers) { $1 })
        }
    }
    private(set) var requests: [URLRequest] = []
    private let answer: @Sendable (URLRequest, Int) throws -> Reply

    init(_ answer: @escaping @Sendable (URLRequest, Int) throws -> Reply) { self.answer = answer }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let reply = try answer(request, requests.count)
        return (reply.body, HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!)
    }
}

extension URLRequest {
    var bodyText: String { String(decoding: httpBody ?? Data(), as: UTF8.self) }
    var rpc: [String: Any] { (try? JSONSerialization.jsonObject(with: httpBody ?? Data())) as? [String: Any] ?? [:] }
    var tool: String? { (rpc["params"] as? [String: Any])?["name"] as? String }
    var toolArguments: [String: Any] { (rpc["params"] as? [String: Any])?["arguments"] as? [String: Any] ?? [:] }
}

func payload(_ name: String) -> Data {
    try! Data(contentsOf: Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Payloads")!)
}

func structured(_ json: String) -> FakeTransport.Reply {
    .json(#"{"jsonrpc":"2.0","id":1,"result":{"content":[],"structuredContent":\#(json),"isError":false}}"#)
}
