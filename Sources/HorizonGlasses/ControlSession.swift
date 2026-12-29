import Darwin
import Foundation
import HorizonCore

/// The control thread. Everything but the mailbox belongs to that thread alone.
final class ControlSession: @unchecked Sendable {
    enum Command {
        case buttons(Bool)
        case doubles(Set<GlassesButton>)
        case write(ControlWire.Write)
        case set(ControlWire.Setting, Int, ticket: Int)
        case borrow(ControlWire.Setting, Int)
        case giveBack(ControlWire.Setting?)
        case lookAgain
        case stop
    }

    private enum Request {
        case query(ControlWire.Query)
        case write(Job)

        var type: UInt16 {
            switch self {
            case .query(let q): q.rawValue
            case .write(let j): j.write.type
            }
        }
    }

    /// A change on its way to the glasses.
    private struct Job {
        var write: ControlWire.Write
        /// The newest `set` it answers for.
        var ticket = 0
        /// Wanted by Horizon itself, not by the user.
        var isBorrow = false
        var notBefore = 0.0
        /// When to stop trying while the glasses say they are busy.
        var giveUp: Double?

        var setting: ControlWire.Setting? { if case .setting(let s, _) = write { s } else { nil } }
    }

    /// A setting Horizon changed by itself.
    private struct Loan {
        var owed: Owed.Loan
        var wanted: Int
        /// The glasses have been seen to hold the borrowed value.
        var isConfirmed = false
        var wasRefused = false
        var isReturning = false
        var next = 0.0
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
    /// To be asked at a later time, once the glasses have finished changing.
    private var later: [(query: ControlWire.Query, at: Double)] = []
    private var jobs: [Job] = []
    private var nextRefresh = 0.0
    private var hasAnswered = false
    /// Settings the glasses have answered about on this connection, and how many of those went unanswered since.
    private var known: Set<ControlWire.Query> = []
    private var unanswered = 0
    /// How often a setting never answered about was asked. Waiting for it holds up everything else.
    private var silence: [ControlWire.Query: Int] = [:]
    /// Written to, and not read since.
    private var stale: Set<ControlWire.Setting> = []
    /// Newest `set` that waits for its setting to be read.
    private var unread: [ControlWire.Setting: Int] = [:]

    // What Horizon changes by itself. Outlives a connection.
    private var wishes: [ControlWire.Setting: Int] = [:]
    private var loans: [ControlWire.Setting: Loan] = [:]
    /// To be read once more before Horizon changes them: what is known may be older than the wearer's last press, and it is what gets put back.
    private var unsure: Set<ControlWire.Setting> = []
    /// These glasses do name their mode. Should they refuse to once, that says nothing about their firmware.
    private var namesMode = false
    /// The same for the kinds of picture they have.
    private var namesKind: Set<ControlWire.Query> = []
    /// A size nobody expected was read, and now the kind of picture and the size once more.
    private var asksKind = false
    /// Still to be asked before the size is borrowed.
    private var beforeSize: [ControlWire.Query] = []
    /// Outlives a connection too: a `set` that was lost with it is over.
    private var settled: [ControlWire.Setting: Int] = [:]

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
        if let c = Clock.standIn { return c.thread { [self] in thread = Thread.current; run() } }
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
        if Thread.current !== thread {
            if let c = Clock.standIn { return c.hold(wait) { ended.wait(timeout: .now()) == .success } }
            _ = ended.wait(timeout: .now() + wait)
        }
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
        tellGuardian()
        guardian?.finish()
        ended.signal()
    }

    private func begin() {
        asked = nil
        queries = ControlWire.Query.allCases
        later = []
        jobs = []
        stale = []
        unsure = []
        namesMode = false
        namesKind = []
        asksKind = false
        beforeSize = []
        silence = [:]
        nextRefresh = uptime() + timing.refresh
        nextGiveBack = 0
        for s in loans.keys { loans[s]?.next = 0 }
        hasAnswered = false
        known = []
        unanswered = 0
    }

    private func lostConnection() {
        if case .write(let j)? = asked?.request { over(j) }
        asked = nil
        jobs.forEach(over)
        jobs = []
        for (s, t) in unread { settled[s] = max(settled[s] ?? 0, t) }
        unread = [:]
        // Put back on the next connection, or by the guardian if there is none.
        for s in loans.keys { loans[s]?.isReturning = true }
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
            if let g = guardian, !g.isReady, now >= guardianDue { lostGuardian("Horizon's button guardian did not start.") }
            if asked == nil, let next = nextRequest(now) {
                counter = (counter + 1) & 0x7FFF_FFFF
                asked = (next, counter, now + (stopping ? min(timing.answer, 0.6) : timing.answer))
                switch next {
                case .query(let q): try socket.send(ControlWire.frame(q, id: counter))
                case .write(let j):
                    if let s = j.setting { stale.insert(s) }
                    try socket.send(ControlWire.frame(j.write, id: counter))
                }
            }
            if stopping, asked == nil { return }
            report(gestures.tick(now))
            publish()

            let due = min(nextBeat, asked?.due ?? .infinity, gestures.deadline ?? .infinity)
            let ready = waitReadable([wake.fileHandleForReading.fileDescriptor, socket.fd, guardian?.output ?? -1], timeout: due - uptime())
            now = uptime()
            if ready[2], guardian?.readOutput() == false { lostGuardian("Horizon's button guardian stopped.") }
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
                    // One press of theirs switches between Follow and Anchor.
                    else if !down {
                        if !later.contains(where: { $0.query == .spaceMode }) { later.append((.spaceMode, now + timing.moving)) }
                        // Glasses that do not name their mode may be in Anchor now, and both would turn the picture.
                        if state.followSent, !jobs.contains(where: { $0.write.type == ControlWire.Write.follow.type }) { jobs.append(Job(write: .follow, notBefore: now + timing.moving)) }
                    }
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
            case .write(let w): if state.link == .connected { add(Job(write: w)) }
            case .set(let s, let v, let ticket):
                wishes[s] = nil
                // What the user wants is now what is put back, so it holds even if this change gets lost.
                if loans[s] != nil {
                    loans[s]!.owed.former = ControlWire.clamp(v, s.range)
                    loans[s]!.isReturning = true
                }
                let j = Job(write: .setting(s, v), ticket: ticket)
                if state.link == .connected { add(j) } else { over(j) }
            case .borrow(let s, let v):
                // It changes the size too, so what to put back would be unclear.
                guard s != .screenDistance else { continue }
                wishes[s] = ControlWire.clamp(v, s.range)
                if loans[s] == nil, state.settings[s] != nil { unsure.insert(s) }
            case .giveBack(let one):
                for s in one.map({ [$0] }) ?? Array(Set(wishes.keys).union(loans.keys)) { giveBack(s) }
            case .lookAgain: for q: ControlWire.Query in [.screenSize, .spaceMode, .stereo, .ultrawide] { queries.removeAll { $0 == q }; queries.insert(q, at: 0) }
            case .stop:
                stopping = true
                // Theirs in 2D, which cannot be reached from here.
                if hasOtherSize { loans[.screenSize] = nil }
                for s in Set(wishes.keys).union(loans.keys) { giveBack(s) }
                dropButtons(nil)
                nextGiveBack = 0
                asked = nil // The give-back does not wait its turn.
            }
        }
        tellGuardian()
    }

    private func giveBack(_ s: ControlWire.Setting) {
        wishes[s] = nil
        if s == .spaceMode {
            state.followSent = false
            jobs.removeAll { $0.write.type == ControlWire.Write.follow.type && $0.setting == nil }
        }
        jobs.removeAll { $0.isBorrow && $0.setting == s }
        guard loans[s] != nil else { return }
        loans[s]!.isReturning = true
        loans[s]!.next = 0
        // Read once more: the user may have changed it in the glasses' own menu a moment ago.
        stale.insert(s)
    }

    /// Only the latest value of a setting is worth sending.
    private func add(_ job: Job) {
        guard let i = jobs.firstIndex(where: { $0.write.type == job.write.type }) else { return jobs.append(job) }
        let old = jobs[i]
        jobs[i] = job
        jobs[i].ticket = max(job.ticket, old.ticket)
        jobs[i].notBefore = old.notBefore
    }

    /// The change is no longer on its way, whatever became of it.
    private func over(_ j: Job) {
        if let s = j.setting, j.ticket > 0 { settled[s] = max(settled[s] ?? 0, j.ticket) }
    }

    private func readSoon(_ q: ControlWire.Query) { if !queries.contains(q) { queries.insert(q, at: 0) } }
    private func readAgain(_ s: ControlWire.Setting, _ j: Job) {
        if j.ticket > 0 { unread[s] = max(unread[s] ?? 0, j.ticket) }
        // The glasses take half a second to move their screen; in between they would report something halfway.
        if s.scale == nil { readSoon(s.query) } else { later.append((s.query, uptime() + timing.moving)) }
    }

    private func nextRequest(_ now: TimeInterval) -> Request? {
        if owed, !wantButtons, now >= nextGiveBack {
            // Once only when stopping: if that fails, the guardian does it.
            nextGiveBack = stopping ? .infinity : now + timing.giveBackAgain
            return .write(Job(write: .sceneMode(.glasses)))
        }
        if hasAnswered {
            if !stopping, wantButtons, !haveButtons, guardianIsReady(now) {
                owed = true // Before sending: from here on, any failure must be undone.
                takeoverRefused = false
                tellGuardian()
                return .write(Job(write: .sceneMode(.host)))
            }
            if let r = nextJob(now) ?? nextReturn(now) { return r }
            if !stopping, let r = nextWish(now) { return r }
        }
        if stopping { return nil }
        for l in later where l.at <= now { readSoon(l.query) }
        later.removeAll { $0.at <= now }
        if queries.isEmpty, now >= nextRefresh {
            nextRefresh = now + timing.refresh
            queries = ControlWire.Query.allCases.filter { q in
                // These do not change.
                if q == .factoryCalibration || q == .firmwareVersion && hasAnswered { return false }
                return !hasAnswered || silence[q, default: 0] < 2
            }
        }
        return queries.isEmpty ? nil : .query(queries.removeFirst())
    }

    private func take(_ q: ControlWire.Query) -> Request {
        queries.removeAll { $0 == q }
        return .query(q)
    }

    private func nextJob(_ now: Double) -> Request? {
        while let i = jobs.firstIndex(where: { $0.notBefore <= now }) {
            var job = jobs[i]
            guard case .setting(let s, let v) = job.write else { jobs.remove(at: i); return .write(job) }
            // Ask before changing: only what the glasses say they have, and never beyond the limits they gave.
            if !stopping, state.settings[s] == nil, queries.contains(s.query) { return take(s.query) }
            if !stopping, let q = s.rangeQuery, queries.contains(q) { return take(q) }
            jobs.remove(at: i)
            guard let current = state.settings[s] else { over(job); continue }
            // Turning Ultrawide on when it is on changes its shape on a One Pro.
            if s.changesDisplay, current == v, !stale.contains(s), !stopping {
                if loans[s]?.isReturning == true { loans[s] = nil; tellGuardian() }
                unread[s] = max(unread[s] ?? 0, job.ticket)
                return take(s.query)
            }
            job.write = .setting(s, ControlWire.clamp(v, state.ranges[s] ?? fallbackRange(s)))
            return .write(job)
        }
        return nil
    }

    /// From XREAL's firmware, for when the glasses do not say.
    private func fallbackRange(_ s: ControlWire.Setting) -> ClosedRange<Int> { s == .screenSize && state.isUltrawide == true ? 85...120 : s.range }

    /// The glasses keep a size for each kind of picture. The one borrowed is that of 2D, and waits until they are back in it.
    private var hasOtherSize: Bool { state.isUltrawide == true || state.is3D == true }

    /// Not told yet, or not this time: the size may then be that of another kind of picture.
    private var unknownKind: ControlWire.Query? {
        for (q, value) in [(ControlWire.Query.ultrawide, state.isUltrawide), (.stereo, state.is3D)] where value == nil {
            if namesKind.contains(q) || !known.contains(q) && silence[q, default: 0] < 2 { return q }
        }
        return nil
    }

    private func nextReturn(_ now: Double) -> Request? {
        // Ultrawide last: the glasses are busy for seconds after it.
        for (s, loan) in loans.sorted(by: { !$0.key.changesDisplay && $1.key.changesDisplay })
        // Wanted again already, after a short drop: Anchor in between would swing the picture.
        where loan.isReturning && now >= loan.next && wishes[s] == nil && !(s == .screenSize && (hasOtherSize || !stopping && (asksKind || queries.contains(.ultrawide)))) && !jobs.contains(where: { $0.setting == s }) {
            guard !stale.contains(s), let current = state.settings[s] else { return take(s.query) }
            if current == loan.owed.former || !loan.owed.values.contains(current) {
                loans[s] = nil
                tellGuardian()
                continue
            }
            return .write(Job(write: .setting(s, loan.owed.former)))
        }
        return nil
    }

    private func nextWish(_ now: Double) -> Request? {
        for (s, v) in wishes where !jobs.contains(where: { $0.setting == s }) {
            // The glasses keep a size for each kind of picture, and one beyond the limits could not be put back.
            if s == .screenSize, hasOtherSize || state.settings[s].map({ !s.range.contains($0) }) == true { wishes[s] = nil; continue }
            if s == .screenSize, asksKind { continue }
            if s == .screenSize, let q = unknownKind {
                if queries.contains(q) { return take(q) }
                continue
            }
            // Once only, whatever comes of it.
            if unsure.remove(s) != nil {
                // The size last, or one of Ultrawide, turned on this moment, would be taken for that of 2D.
                if s == .screenSize { beforeSize = [.ultrawide, .screenSize]; return take(.stereo) }
                return take(s.query)
            }
            if s == .screenSize, !beforeSize.isEmpty { return take(beforeSize.removeFirst()) }
            // They do not say which mode they are in. Follow is right whatever it was.
            if s == .spaceMode, v == 1, !namesMode, state.settings[s] == nil, known.contains(s.query) || silence[s.query, default: 0] >= 2, !stale.contains(s) {
                wishes[s] = nil
                if state.isUltrawide != true { return .write(Job(write: .follow)) }
                continue
            }
            // The user's own change is read back first, for that is what will be put back.
            guard !stale.contains(s), let current = state.settings[s] else {
                if known.contains(s.query), !stale.contains(s) || silence[s.query, default: 0] >= 2 { wishes[s] = nil; continue }
                if queries.contains(s.query) || stale.contains(s), !later.contains(where: { $0.query == s.query }) { return take(s.query) }
                continue
            }
            // Changed by the wearer while the connection was gone.
            if let l = loans[s], l.isReturning, current != l.owed.former, !l.owed.values.contains(current) { loans[s] = nil }
            if loans[s] == nil {
                guard current != v else { wishes[s] = nil; continue }
                guard guardianIsReady(now) else { return nil }
                loans[s] = Loan(owed: .init(former: current, values: []), wanted: v)
            }
            wishes[s] = nil
            loans[s]!.wanted = v
            loans[s]!.owed.values.insert(v)
            // The glasses resize their screen slowly: what is read on the way is Horizon's doing too.
            if s == .screenSize { loans[s]!.owed.values.formUnion(min(current, v)...max(current, v)); loans[s]!.owed.values.remove(loans[s]!.owed.former) }
            loans[s]!.isConfirmed = false
            loans[s]!.wasRefused = false
            loans[s]!.isReturning = false
            tellGuardian() // Before sending: from here on, any failure must be undone.
            if current == v { continue }
            return .write(Job(write: .setting(s, v), isBorrow: true))
        }
        return nil
    }

    /// nil means no answer came.
    private func finish(_ request: Request, _ answer: ControlWire.Answer?) {
        let ok = answer?.accepted == true
        switch request {
        case .query(let q):
            // While they said nothing at all, no silence was about one setting.
            if ok, !hasAnswered { (hasAnswered, silence) = (true, [:]) }
            if answer != nil { known.insert(q); unanswered = 0; silence[q] = nil } else {
                silence[q, default: 0] += 1
                if known.contains(q) { unanswered += 1 }
            }
            // Busy is not an answer about the setting, so what was known stays.
            if answer?.isBusy == true {
                later.append((q, uptime() + timing.busy))
                for s in loans.keys where s.query == q { loans[s]?.next = uptime() + timing.busy }
                return
            }
            let hadOtherSize = hasOtherSize
            // The size known is then that of the other kind of picture.
            defer { if hasOtherSize != hadOtherSize { stale.insert(.screenSize) } }
            switch q {
            case .firmwareVersion: state.firmware = ok ? answer?.text : nil
            case .factoryCalibration: state.calibration = ok ? answer?.text.flatMap(GlassesCalibration.init(json:)) : nil
            case .stereo, .ultrawide:
                if q == .stereo { state.is3D = answer?.flag } else { state.isUltrawide = answer?.flag }
                if answer?.flag != nil { namesKind.insert(q) }
            case .anchor: state.anchorOn = answer?.flag
            case .spaceMode: state.follow = answer.flatMap(ControlWire.Setting.spaceMode.value).map { $0 == 1 }
            case .chipTemperature: state.chipTemperature = answer?.real.flatMap { (1...150).contains($0) ? Int($0.rounded()) : nil }
            case .speakerVolume: state.speakerVolume = answer?.value.flatMap { (0...100).contains($0) ? $0 : nil }
            default: break
            }
            if let s = ControlWire.Setting.allCases.first(where: { $0.query == q }) { heard(s, answer.flatMap(s.value)) }
            if let s = ControlWire.Setting.allCases.first(where: { $0.rangeQuery == q }) { state.ranges[s] = answer.flatMap(s.range) }
            if queries.isEmpty, !hasAnswered, wantButtons { dropButtons("The glasses do not answer, so their buttons were left alone.") }
        case .write(let job):
            finish(job, answer)
        }
    }

    private func heard(_ s: ControlWire.Setting, _ value: Int?) {
        state.settings[s] = value
        if value != nil { stale.remove(s) }
        if s == .spaceMode, value != nil { namesMode = true }
        // A newer change is still on its way, so this says nothing yet about how it ended.
        guard !jobs.contains(where: { $0.setting == s }) else { return }
        if let t = unread.removeValue(forKey: s) { settled[s] = max(settled[s] ?? 0, t) }
        guard let loan = loans[s], !(s == .screenSize && hasOtherSize) else {
            if s == .screenSize { asksKind = false }
            return
        }
        guard let value else { loans[s]!.next = uptime() + timing.giveBackAgain; return }
        // Not the wearer's own choice, maybe, but the size of another kind of picture that was only just turned on.
        if s == .screenSize, value != loan.owed.former, !loan.owed.values.contains(value), !asksKind {
            asksKind = true
            queries.removeAll { [.stereo, .ultrawide, .screenSize].contains($0) }
            queries.insert(contentsOf: [.stereo, .ultrawide, .screenSize], at: 0)
            return
        }
        if s == .screenSize { asksKind = false }
        if loan.isReturning { return } // `nextReturn` decides.
        if loan.owed.values.contains(value), value != loan.owed.former {
            if value == loan.wanted, !loan.isConfirmed { loans[s]!.isConfirmed = true; loans[s]!.owed.values = [value] }
        } else if loan.isConfirmed || value != loan.owed.former || loan.wasRefused {
            // Changed on the glasses themselves, or never taken by them. Either way there is nothing to put back.
            loans[s] = nil
        }
        tellGuardian()
    }

    private func finish(_ job: Job, _ answer: ControlWire.Answer?) {
        let ok = answer?.accepted == true
        switch job.write {
        case .sceneMode(.host):
            if ok {
                haveButtons = wantButtons
            } else {
                takeoverRefused = answer != nil
                dropButtons(answer == nil ? "The glasses did not confirm the button takeover." : "The glasses refused the button takeover.")
            }
        case .sceneMode(.glasses):
            // Refusing both ways means the first one changed nothing either.
            if ok || (answer != nil && takeoverRefused) {
                owed = false
                tellGuardian()
            }
        case .follow, .recentreCanvas:
            if answer?.isBusy == true, tryAgain(job) { return }
            if case .follow = job.write, ok { state.followSent = true }
            for q: ControlWire.Query in [.stereo, .ultrawide, .anchor, .spaceMode] { readSoon(q) }
        case .setting(let s, let v):
            let now = uptime()
            if let loan = loans[s], loan.isReturning, loan.owed.former == v {
                if ok { loans[s] = nil; tellGuardian() }
                // When stopping one try must do. The guardian has more time.
                else { loans[s]!.next = stopping ? .infinity : now + (answer?.isBusy == true ? timing.busy : timing.giveBackAgain) }
            }
            if answer?.isBusy == true, job.isBorrow || job.ticket > 0, tryAgain(job) { return }
            if !ok, job.isBorrow { loans[s]?.wasRefused = answer != nil }
            readAgain(s, job)
            guard ok else { return }
            // In 2D the screen looks smaller further away.
            if s == .screenDistance { later.append((.screenSize, now + timing.moving)) }
            if s.changesDisplay {
                for q: ControlWire.Query in [.stereo, .ultrawide, .anchor, .spaceMode, .screenSizeRange, .screenSize, .screenDistanceRange, .screenDistance] {
                    later.append((q, now + timing.moving))
                }
            }
        }
    }

    /// Later, while the glasses are busy with a change of their display. False once that has taken too long.
    private func tryAgain(_ job: Job) -> Bool {
        let now = uptime(), giveUp = job.giveUp ?? now + timing.busyLimit
        guard now < giveUp, !stopping else { return false }
        if let i = jobs.firstIndex(where: { $0.write.type == job.write.type }) {
            jobs[i].ticket = max(jobs[i].ticket, job.ticket)
            jobs[i].notBefore = now + timing.busy
            return true
        }
        // The user, or Horizon itself, has changed their mind meanwhile.
        if job.isBorrow, let s = job.setting, loans[s]?.isReturning != false { return false }
        var again = job
        again.giveUp = giveUp
        again.notBefore = now + timing.busy
        jobs.append(again)
        return true
    }

    // MARK: the buttons

    private func guardianIsReady(_ now: TimeInterval) -> Bool {
        if let guardian { return guardian.isReady }
        do {
            guard let guardianURL else { throw ControlError(message: "") }
            guardian = try Guardian(executable: guardianURL, endpoint: endpoint)
            guardianDue = now + timing.guardianStart
        } catch {
            if wantButtons { dropButtons("Horizon's button guardian is missing, so the buttons were left alone.") }
            wishes = [:] // Nothing is changed that a crash would leave behind.
        }
        return false
    }

    private func lostGuardian(_ problem: String) {
        guardian?.finish()
        guardian = nil
        wishes = [:]
        for s in loans.keys { giveBack(s) }
        if wantButtons || owed { dropButtons(problem) }
    }

    /// Before every change it must know how to undo, and after every one undone.
    private func tellGuardian() {
        var o = Owed()
        o.buttons = owed
        o.loans = loans.mapValues(\.owed)
        guardian?.tell(o)
    }

    /// Horizon no longer wants the buttons. If the glasses may have been told otherwise, `nextRequest` puts it right.
    private func dropButtons(_ problem: String?) {
        wantButtons = false
        haveButtons = false
        gestures.reset()
        state.buttonsProblem = problem
    }

    private func report(_ found: [ButtonGesture]) { for g in found { owner?.report(g, from: self) } }

    private func set(_ link: GlassesControl.Link) {
        state.link = link
        publish()
    }

    private func publish() {
        state.buttons = haveButtons ? .horizon : wantButtons ? .takingOver : owed ? .givingBack : .glasses
        state.borrowed = loans.filter { !($0.key == .screenSize && hasOtherSize) }.mapValues(\.owed.former)
        state.settled = settled
        state.owedSize = loans[.screenSize]?.owed.former
        state.isSizeFresh = !stale.contains(.screenSize)
        owner?.publish(state, from: self)
    }
}
