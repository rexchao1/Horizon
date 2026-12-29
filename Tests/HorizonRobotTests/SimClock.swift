import Foundation
import HorizonCore
import HorizonGlassesSimulator

/// Time that jumps to the next thing to happen. Everything runs one after another on the main thread, or on a thread of the app while
/// the main one waits, so the same seed always gives the same run.
final class SimClock: StandInClock, @unchecked Sendable {
    private(set) var now = 1000.0
    private struct Event { var time: Double, order: Int, act: () -> Void }
    private var heap: [Event] = [], order = 0, cancelled: Set<Int> = [], waiting: Set<Int> = []
    var glasses: [FakeGlasses] = []

    // MARK: Events

    var pending: Int { waiting.count }

    @discardableResult func after(_ seconds: Double, _ act: @escaping () -> Void) -> () -> Void {
        order += 1
        let id = order
        waiting.insert(id)
        heap.append(Event(time: now + max(0, seconds), order: id, act: act))
        var i = heap.count - 1
        while i > 0, Self.first(heap[i], heap[(i - 1) / 2]) { heap.swapAt(i, (i - 1) / 2); i = (i - 1) / 2 }
        return { [weak self] in if let self, waiting.remove(id) != nil { cancelled.insert(id) } }
    }
    private static func first(_ a: Event, _ b: Event) -> Bool { a.time != b.time ? a.time < b.time : a.order < b.order }
    private func removeFirst() -> Event {
        let top = heap[0], last = heap.removeLast()
        guard !heap.isEmpty else { return top }
        heap[0] = last
        var i = 0
        while true {
            var least = i
            for c in [2 * i + 1, 2 * i + 2] where c < heap.count && Self.first(heap[c], heap[least]) { least = c }
            if least == i { return top }
            heap.swapAt(i, least)
            i = least
        }
    }
    private var nextEvent: Double {
        while let top = heap.first, cancelled.remove(top.order) != nil { _ = removeFirst() }
        return heap.first?.time ?? .infinity
    }

    // MARK: Threads

    private final class Worker {
        let go = DispatchSemaphore(value: 0), back = DispatchSemaphore(value: 0)
        var fds: [Int32] = [], until = 0.0, isDone = false
    }
    private var workers: [Worker] = []
    var threads: Int { workers.count }

    func thread(_ body: @escaping () -> Void) {
        let w = Worker()
        workers.append(w)
        let t = Thread {
            w.go.wait()
            Thread.current.threadDictionary["worker"] = w
            body()
            w.isDone = true
            w.back.signal()
        }
        t.start()
    }

    private static func ready(_ fds: [Int32]) -> [Bool] {
        var polls = fds.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
        let n = poll(&polls, nfds_t(polls.count), 0)
        return polls.map { n > 0 && $0.revents != 0 }
    }

    func wait(_ fds: [Int32], timeout: Double) -> [Bool] {
        guard let w = Thread.current.threadDictionary["worker"] as? Worker else { fatalError("only on a thread of its own") }
        (w.fds, w.until) = (fds, now + max(0, timeout))
        // Two waits at the same moment must not go round for ever.
        if timeout > 0, w.until <= now { w.until = now.nextUp }
        w.back.signal()
        w.go.wait()
        return Self.ready(fds)
    }

    /// True if one of them did something.
    private func runThreads() -> Bool {
        var did = false
        for g in glasses { g.pump() }
        for w in workers where w.until <= now || Self.ready(w.fds).contains(true) {
            w.go.signal()
            w.back.wait()
            did = true
            for g in glasses { g.pump() }
        }
        workers.removeAll { $0.isDone }
        return did
    }
    private var nextForThreads: Double { min(workers.map(\.until).min() ?? .infinity, glasses.compactMap(\.nextAnswer).min() ?? .infinity) }

    func hold(_ seconds: Double, until done: () -> Bool) {
        let end = now + seconds
        while true {
            while runThreads() {}
            if done() || now >= end { return }
            now = max(now, min(end, nextForThreads))
        }
    }

    // MARK: Running

    /// Until `done`, or nothing is left to happen.
    func run(until done: () -> Bool, limit: Double = 100_000) {
        let end = now + limit
        while true {
            while CFRunLoopRunInMode(.defaultMode, 0, true) == .handledSource {}
            if done() { return }
            if runThreads() { continue }
            let next = min(nextEvent, nextForThreads)
            guard next < end else { return }
            now = max(now, next)
            while nextEvent <= now { let e = removeFirst(); waiting.remove(e.order); e.act() }
        }
    }

    /// Swift's own jobs, whichever thread they were meant for, go to the main one.
    static let install: Void = {
        typealias Original = @convention(thin) (UnownedJob) -> Void
        typealias Hook = @convention(thin) (UnownedJob, Original) -> Void
        let place = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "swift_task_enqueueGlobal_hook")!
        let hook: Hook = { job, _ in DispatchQueue.main.async { job.runSynchronously(on: MainActor.sharedUnownedExecutor) } }
        place.assumingMemoryBound(to: Hook?.self).pointee = hook
    }()
}
