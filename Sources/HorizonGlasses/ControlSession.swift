import Darwin
import Foundation
import HorizonCore

/// The control thread. Everything but the mailbox belongs to that thread alone.
final class ControlSession: @unchecked Sendable {
    enum Command {
        case buttons(Bool)
        case doubles(Set<GlassesButton>)
        case write(ControlWire.Write)
        case stop
    }

    private enum Request {
        case query(ControlWire.Query)
        case write(ControlWire.Write)

        var type: UInt16 {
            switch self {
            case .query(let q): q.rawValue
            case .write(let w): w.type
            }
        }
    }

    // The mailbox.
    private let lock = NSLock()
    private var mailbox: [Command] = []
    private let wake = Pipe()
    private let ended = DispatchSemaphore(value: 0)
    private var thread: Thread?

    private weak var owner: GlassesControl?
    private let endpoint: ControlEndpoint
    private let guardianURL: URL?
    private let timing: GlassesControl.Timing
    private var state = GlassesControl.State()
    private var gestures = ButtonGestures()
    private var stopping = false

    // The buttons. These outlive a connection.
    private var wantButtons = false
    /// The glasses said yes on this connection.
    private var haveButtons = false
    /// The glasses may be in host mode, so they must be told to take the buttons back.
    private var owed = false
    /// The glasses do not know scene mode at all, so there is nothing to take back.
    private var takeoverRefused = false
    private var guardian: Guardian?
    private var guardianDue = 0.0
    private var nextGiveBack = 0.0

    // One connection. One request at a time: the Aura refuses settings sent close together.
    private var asked: (request: Request, id: UInt32, due: TimeInterval)?
    private var queries: [ControlWire.Query] = []
    private var writes: [ControlWire.Write] = []
    private var nextRefresh = 0.0
    private var hasAnswered = false
    /// Settings the glasses have answered about on this connection, and how many of those went unanswered since.
    private var known: Set<ControlWire.Query> = []
    private var unanswered = 0
    private var counter: UInt32 = 0

    init(owner: GlassesControl, endpoint: ControlEndpoint, guardian: URL?, timing: GlassesControl.Timing) {
        self.owner = owner
        self.endpoint = endpoint
        guardianURL = guardian
        self.timing = timing
        for h in [wake.fileHandleForReading, wake.fileHandleForWriting] {
            _ = fcntl(h.fileDescriptor, F_SETFD, FD_CLOEXEC)
            _ = fcntl(h.fileDescriptor, F_SETFL, O_NONBLOCK)
        }
    }

    func start() {
        let t = Thread { [self] in run() }
        t.name = "Horizon glasses control"
        t.qualityOfService = .userInitiated
        thread = t
        t.start()
    }

    func post(_ c: Command) {
        lock.withLock { mailbox.append(c) }
        var byte: UInt8 = 1
        _ = write(wake.fileHandleForWriting.fileDescriptor, &byte, 1) // A full pipe wakes it just as well.
    }

    func stop(wait: TimeInterval) {
        post(.stop)
        // From a callback the thread would be waiting for itself.
        if Thread.current !== thread { _ = ended.wait(timeout: .now() + wait) }
    }

    // MARK: the thread

    private func run() {
        var pause = 0.25
        while !stopping {
            set(.connecting)
            do {
                let socket = try ControlSocket(endpoint)
                begin()
                set(.connected)
                try serve(socket)
            } catch {
                let e = error as? ControlError
                lostConnection()
                set(e?.noNetwork == true ? .noNetwork : .failed(error.localizedDescription))
            }
            // Only an answer counts as success, or a link that opens and closes would be hammered.
            if hasAnswered { pause = 0.25 }
            hasAnswered = false
            let until = uptime() + pause
            while !stopping, case let left = until - uptime(), left > 0 {
                _ = waitReadable([wake.fileHandleForReading.fileDescriptor], timeout: left)
                readMailbox()
                publish()
            }
            pause = min(pause * 2, 4)
        }
        guardian?.finish(restored: !owed)
        ended.signal()
    }

    private func begin() {
        asked = nil
        queries = ControlWire.Query.allCases
        writes = []
        nextRefresh = uptime() + timing.refresh
        nextGiveBack = 0
        hasAnswered = false
        known = []
        unanswered = 0
    }

    private func lostConnection() {
        asked = nil
        writes = []
        gestures.reset()
        let old = state
        state = .init()
        state.buttonsProblem = old.buttonsProblem
        // Whether the glasses leave host mode by themselves when the link drops is unknown.
        if owed, wantButtons { dropButtons("The connection to the glasses was lost.") }
    }

    private func serve(_ socket: ControlSocket) throws {
        var framer = ControlWire.Framer()
        framer.trace = owner?.trace
        var nextBeat = 0.0
        while true {
            readMailbox()
            var now = uptime()
            if now >= nextBeat {
                try socket.send(ControlWire.heartbeat(nanoseconds: UInt64(now * 1e9)))
                nextBeat = now + timing.heartbeat
            }
            if let a = asked, now >= a.due {
                asked = nil
                finish(a.request, nil)
                // After unplugging, a dead connection can look open for minutes.
                if unanswered >= 2 { throw ControlError(message: "The glasses stopped answering.") }
            }
            if let g = guardian, !g.isReady, now >= guardianDue {
                g.finish(restored: true)
                guardian = nil
                dropButtons("Horizon's button guardian did not start.")
            }
            if asked == nil, let next = nextRequest(now) {
                counter = (counter + 1) & 0x7FFF_FFFF
                asked = (next, counter, now + (stopping ? min(timing.answer, 0.6) : timing.answer))
                switch next {
                case .query(let q): try socket.send(ControlWire.frame(q, id: counter))
                case .write(let w): try socket.send(ControlWire.frame(w, id: counter))
                }
            }
            if stopping, asked == nil { return }
            report(gestures.tick(now))
            publish()

            let due = min(nextBeat, asked?.due ?? .infinity, gestures.deadline ?? .infinity)
            let ready = waitReadable([wake.fileHandleForReading.fileDescriptor, socket.fd, guardian?.output ?? -1], timeout: due - uptime())
            now = uptime()
            if ready[2], guardian?.readOutput() == false {
                guardian?.finish(restored: true)
                guardian = nil
                dropButtons("Horizon's button guardian stopped.")
            }
            for m in framer.append(ready[1] ? try socket.receive() : [], at: now) {
                switch m {
                case .answer(let a):
                    // A late answer to a request already given up on is ignored.
                    guard let waiting = asked, waiting.id == a.id, waiting.request.type == a.type else { continue }
                    asked = nil
                    finish(waiting.request, a)
                case .button(let b, let down):
                    // While the glasses handle a press themselves, acting on it too would do two things.
                    if haveButtons { report(gestures.handle(b, down: down, at: now)) }
                }
            }
        }
    }

    private func readMailbox() {
        var bytes = [UInt8](repeating: 0, count: 64)
        while read(wake.fileHandleForReading.fileDescriptor, &bytes, bytes.count) > 0 {}
        let commands = lock.withLock { () -> [Command] in
            defer { mailbox = [] }
            return mailbox
        }
        for c in commands where !stopping {
            switch c {
            case .buttons(true):
                wantButtons = true
                state.buttonsProblem = nil
            case .buttons(false): dropButtons(nil)
            case .doubles(let b): gestures.doubleButtons = b
            case .write(let w): if state.link == .connected { writes.append(w) }
            case .stop:
                stopping = true
                dropButtons(nil)
                nextGiveBack = 0
                asked = nil // The give-back does not wait its turn.
            }
        }
    }

    private func nextRequest(_ now: TimeInterval) -> Request? {
        if owed, !wantButtons, now >= nextGiveBack {
            // Once only when stopping: if that fails, the guardian does it.
            nextGiveBack = stopping ? .infinity : now + timing.giveBackAgain
            return .write(.sceneMode(.glasses))
        }
        if stopping { return nil }
        if hasAnswered {
            if wantButtons, !haveButtons, guardianIsReady(now) {
                owed = true // Before sending: from here on, any failure must be undone.
                takeoverRefused = false
                return .write(.sceneMode(.host))
            }
            if !writes.isEmpty { return .write(writes.removeFirst()) }
        }
        if queries.isEmpty, now >= nextRefresh {
            nextRefresh = now + timing.refresh
            queries = [.stereo, .ultrawide, .anchor, .spaceMode, .chipTemperature] + ControlWire.Setting.allCases.filter { $0 != .ultrawide }.map(\.query)
            if !hasAnswered { queries.append(.firmwareVersion) }
        }
        return queries.isEmpty ? nil : .query(queries.removeFirst())
    }

    /// nil means no answer came.
    private func finish(_ request: Request, _ answer: ControlWire.Answer?) {
        let ok = answer?.accepted == true
        switch request {
        case .query(let q):
            if ok { hasAnswered = true }
            if answer != nil { known.insert(q); unanswered = 0 } else if known.contains(q) { unanswered += 1 }
            switch q {
            case .firmwareVersion: state.firmware = ok ? answer?.text : nil
            case .factoryCalibration: state.calibration = ok ? answer?.text.flatMap(GlassesCalibration.init(json:)) : nil
            case .stereo: state.is3D = answer?.flag
            case .ultrawide: state.isUltrawide = answer?.flag
            case .anchor: state.anchorOn = answer?.flag
            case .spaceMode: state.follow = answer?.flag
            case .chipTemperature: state.chipTemperature = answer?.value
            default: break
            }
            if let s = ControlWire.Setting.allCases.first(where: { $0.query == q }) { state.settings[s] = answer?.value.flatMap { s.range.contains($0) ? $0 : nil } }
            if queries.isEmpty, !hasAnswered, wantButtons { dropButtons("The glasses do not answer, so their buttons were left alone.") }
        case .write(.sceneMode(.host)):
            if ok {
                haveButtons = wantButtons
            } else {
                takeoverRefused = answer != nil
                dropButtons(answer == nil ? "The glasses did not confirm the button takeover." : "The glasses refused the button takeover.")
            }
        case .write(.sceneMode(.glasses)):
            // Refusing both ways means the first one changed nothing either.
            if ok || (answer != nil && takeoverRefused) {
                owed = false
                releaseGuardian()
            }
        case .write(.setting(let s, _)): queries.append(s.query)
        case .write(.follow), .write(.recentreCanvas):
            queries = [.stereo, .ultrawide, .anchor, .spaceMode]
        }
    }

    // MARK: the buttons

    private func guardianIsReady(_ now: TimeInterval) -> Bool {
        if let guardian { return guardian.isReady }
        do {
            guard let guardianURL else { throw ControlError(message: "") }
            guardian = try Guardian(executable: guardianURL, endpoint: endpoint)
            guardianDue = now + timing.guardianStart
        } catch { dropButtons("Horizon's button guardian is missing, so the buttons were left alone.") }
        return false
    }

    /// Horizon no longer wants the buttons. If the glasses may have been told otherwise, `nextRequest` puts it right.
    private func dropButtons(_ problem: String?) {
        wantButtons = false
        haveButtons = false
        gestures.reset()
        state.buttonsProblem = problem
        if !owed { releaseGuardian() }
    }

    private func releaseGuardian() {
        guardian?.finish(restored: true)
        guardian = nil
    }

    private func report(_ found: [ButtonGesture]) { for g in found { owner?.report(g, from: self) } }

    private func set(_ link: GlassesControl.Link) {
        state.link = link
        publish()
    }

    private func publish() {
        state.buttons = haveButtons ? .horizon : wantButtons ? .takingOver : owed ? .givingBack : .glasses
        owner?.publish(state, from: self)
    }
}
