import Foundation

private final class Once<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    init(_ c: CheckedContinuation<T, Error>) { continuation = c }
    func resume(_ r: Result<T, Error>) {
        let c = lock.withLock { defer { continuation = nil }; return continuation }
        c?.resume(with: r)
    }
}

/// Waits at most `seconds`, whether or not the work notices. macOS services do sometimes never answer, and
/// putting the displays back must not wait for them. Work that finishes later must clean up after itself.
public func limited<T: Sendable>(_ seconds: Double, _ what: String, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { c in
        let once = Once(c)
        Task.detached { do { once.resume(.success(try await work())) } catch { once.resume(.failure(error)) } }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { once.resume(.failure(SystemError("\(what) did not answer."))) }
    }
}
