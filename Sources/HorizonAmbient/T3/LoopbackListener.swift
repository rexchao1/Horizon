import Foundation
import Network

/// T3 Code accepts only https or loopback redirects, not app links. So while a sign-in page is
/// open the app listens on this Mac's own address, for that one reply.
final class LoopbackListener: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "app.horizon.t3.sign-in")
    private let stream: AsyncStream<URL>
    private let continuation: AsyncStream<URL>.Continuation
    /// Set once, before `start` returns.
    private(set) var port = 0

    var redirect: URL { URL(string: "http://127.0.0.1:\(port)/callback")! }

    private init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        (stream, continuation) = AsyncStream.makeStream()
    }

    static func start() async throws -> LoopbackListener {
        let result = try LoopbackListener()
        let (states, state) = AsyncStream.makeStream(of: NWListener.State.self)
        result.listener.stateUpdateHandler = { state.yield($0) }
        result.listener.newConnectionHandler = { [weak result] in result?.accept($0) }
        result.listener.start(queue: result.queue)
        for await next in states {
            switch next {
            case .ready:
                result.port = Int(result.listener.port?.rawValue ?? 0)
                return result
            case .failed(let error): throw error
            case .cancelled: throw CancellationError()
            default: continue
            }
        }
        throw CancellationError()
    }

    /// `nil` when stopped before a reply arrived.
    func callback() async -> URL? {
        for await url in stream { return url }
        return nil
    }

    func stop() {
        listener.cancel()
        continuation.finish()
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self, let data, let url = OAuthCallback.url(fromHTTPRequest: String(decoding: data, as: UTF8.self), port: port) else {
                connection.cancel()
                return
            }
            let page = "<!doctype html><meta charset=utf-8><body style='font:17px -apple-system;padding:32px'>You can return to Horizon."
            let reply = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nContent-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n\(page)"
            connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
            continuation.yield(url)
        }
    }
}
