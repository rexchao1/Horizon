import AppKit
import HorizonAmbient
import HorizonInputs
import HorizonRender
import Observation

/// The quiet extras: agents, music, AirPods, voice. Each is off until turned on, and none is
/// needed for the monitors. They only ever show one short note at a time.
@MainActor @Observable
final class Companion {
    private(set) var agents = AgentState()
    private(set) var summary = AgentSummary()
    private(set) var machines: [T3Credential] = []
    private(set) var nowPlaying: NowPlaying?
    private(set) var problem: String?
    private(set) var isListening = false
    private(set) var isQuiet = false

    @ObservationIgnored private let session: Session
    @ObservationIgnored private var t3: T3Machines!
    @ObservationIgnored private var monitor: AgentMonitor!
    @ObservationIgnored private var digest = AgentDigest()
    @ObservationIgnored private var digestTimer: Timer?
    @ObservationIgnored private var music: NowPlayingObserver?
    @ObservationIgnored private let airPods = AirPodsMotion()
    @ObservationIgnored private let voice = VoiceCommands()
    @ObservationIgnored private var voiceReady = false
    @ObservationIgnored private var voiceLimit: Task<Void, Never>?
    @ObservationIgnored private var gestures = HeadGestures()
    @ObservationIgnored private var gesturesOn = false
    @ObservationIgnored private var answerDeadline: Task<Void, Never>?
    @ObservationIgnored private let media = MediaControl()

    init(session: Session) {
        self.session = session
        let transport = URLSessionTransport()
        monitor = AgentMonitor(transport: transport) { [weak self] state in Task { @MainActor in self?.received(state) } }
        t3 = T3Machines(store: KeychainCredentialStore(), transport: transport, monitor: monitor)
        voice.onResult = { [weak self] in self?.heard($0) }
        airPods.onSample = { [weak self] s in
            guard let self, !self.session.scene.usesGlassesMotion else { return }
            self.motion(s.time, s.angularVelocity)
        }
    }

    /// Only touches the Keychain if the user has added a machine before.
    func start(hasMachines: Bool, music: Bool) {
        if hasMachines { Task { await refreshMachines(); try? await t3.start() } }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.machines.isEmpty else { return }
                Task { await self.monitor.resume() }
            }
        }
        setMusic(music)
    }

    // MARK: Agents

    /// False when the Keychain did not answer; the list then stays as it was.
    @discardableResult private func refreshMachines() async -> Bool {
        guard let found = try? await t3.machines() else { return false }
        machines = found
        return true
    }

    /// Nil when all is well.
    func trouble(with m: T3Credential) -> String? {
        if m.expiresAt <= Date() { return "Sign in again: remove it and add it once more." }
        let its = agents.machines.filter { $0.id == m.endpoint.absoluteString }
        return its.contains { $0.link == .signInNeeded } ? "Sign in again: remove it and add it once more." : its.isEmpty ? nil : "Not answering"
    }

    var signInNeeded: Bool { agents.machines.contains { $0.link == .signInNeeded } }

    func addMachine(_ address: String, window: NSWindow) async -> Bool {
        problem = nil
        do {
            try await t3.add(address, using: WebAuthorizer(anchor: window))
            await refreshMachines()
            return true
        } catch is CancellationError {} catch { problem = error.localizedDescription }
        return false
    }

    /// True when the list is known to be up to date.
    func remove(_ machine: T3Credential) async -> Bool {
        do {
            if try await !t3.remove(machine) { problem = "That machine did not answer. Revoke Horizon in its T3 Code settings too." }
        } catch { problem = error.localizedDescription }
        return await refreshMachines()
    }

    private func received(_ state: AgentState) {
        agents = state
        show(digest.ingest(state, at: Date()))
        summary = digest.summary
        schedule()
    }

    private func schedule() {
        digestTimer?.invalidate()
        guard let due = digest.nextNotice else { return }
        digestTimer = Timer.scheduledTimer(withTimeInterval: max(0.05, due.timeIntervalSinceNow), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.show(self.digest.tick(at: Date()))
                self.schedule()
            }
        }
    }

    private func show(_ notice: Notice?) {
        guard let notice, let first = notice.items.first else { return }
        let verb = switch first.kind {
        case .waitingForYou: "is waiting for you"
        case .failed: "ran into a problem"
        case .finished: "is done"
        }
        let more = notice.items.count > 1 ? "and \(notice.items.count - 1) more, on \(first.agent.machine)" : first.agent.machine
        present(title: "\(first.agent.title) \(verb)", detail: more, urgent: first.kind == .waitingForYou, seconds: 7)
        if gesturesOn, first.kind == .waitingForYou { askForGesture(seconds: 8) }
    }

    func setQuiet(_ on: Bool) {
        isQuiet = on
        if on { session.scene.hideNote() }
        show(digest.setQuiet(on))
        schedule()
    }

    func say(_ title: String, _ detail: String) { present(title: title, detail: detail, seconds: 2) }

    private func present(title: String, detail: String, urgent: Bool = false, seconds: Double) {
        guard session.phase == .running else { return }
        session.compositor.setNote(NoteCard.make(title: title, detail: detail, isUrgent: urgent))
        session.scene.showNote(for: seconds)
    }

    /// Everything at a glance, on request, for four seconds.
    func glance() {
        var parts: [String] = []
        if !machines.isEmpty {
            parts.append(summary.waiting > 0 ? "\(summary.waiting) waiting for you" : summary.working > 0 ? "\(summary.working) working" : "Agents idle")
            if summary.finishedSinceLook > 0 { parts.append("\(summary.finishedSinceLook) finished") }
            if summary.isStale { parts.append("some machines not answering") }
        }
        if let n = nowPlaying, n.isPlaying { parts.append(n.artist.isEmpty ? n.title : "\(n.title), \(n.artist)") }
        present(title: Date().formatted(date: .abbreviated, time: .shortened), detail: parts.joined(separator: "   "), urgent: summary.waiting > 0, seconds: 4)
        digest.markSeen()
        summary = digest.summary
    }

    // MARK: Music

    func setMusic(_ on: Bool) {
        music = on ? NowPlayingObserver { [weak self] in self?.nowPlaying = $0 } : nil
        if !on { nowPlaying = nil }
    }

    func perform(_ command: MediaCommand) {
        Task {
            switch await media.perform(command) {
            case .sent, .notRunning: problem = nil
            case .permissionDenied: problem = "Allow Horizon to control Music or Spotify in System Settings, Privacy & Security, Automation."
            case .failed(_, let code): problem = "The player did not accept that (error \(code))."
            }
        }
    }

    // MARK: Head gestures

    /// The glasses' own motion is used when there is some; AirPods stand in when there is not.
    func setGestures(_ on: Bool, airPods useAirPods: Bool) {
        gesturesOn = on
        arm(false)
        if on, useAirPods {
            do { try airPods.start() } catch { problem = "AirPods motion is not available right now." }
        } else { airPods.stop() }
    }

    /// Motion is only passed along during the few seconds a gesture could mean something.
    private func arm(_ on: Bool) {
        gestures.isArmed = on
        guard on else { session.pose.onMotion(nil); return }
        session.pose.onMotion { [weak self] t, v in
            // The main queue keeps samples in order; separate tasks would not.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.motion(t, v) } }
        }
    }

    private func askForGesture(seconds: Double) {
        arm(true)
        answerDeadline?.cancel()
        answerDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.arm(false) }
        }
    }

    private func motion(_ time: Double, _ velocity: SIMD3<Double>) {
        guard gestures.isArmed, let g = gestures.add(time: time, angularVelocity: velocity) else { return }
        arm(false)
        session.scene.hideNote()
        // A nod only opens the app that is asking. It never answers an agent for the user.
        if g == .doubleNod { openT3() }
    }

    func openT3() {
        let app = NSWorkspace.shared.runningApplications.first { $0.activationPolicy == .regular && ($0.localizedName ?? "").hasPrefix("T3 Code") }
        app?.activate()
    }

    // MARK: Voice

    func enableVoice(_ on: Bool) async -> Bool {
        guard on else { voice.stop(); voiceReady = false; isListening = false; return true }
        do {
            try await voice.start()
            voiceReady = true
            return true
        } catch {
            problem = switch error {
            case .microphoneDenied: "Voice needs the microphone, in System Settings, Privacy & Security."
            case .speechDenied: "Voice needs Speech Recognition, in System Settings, Privacy & Security."
            case .onDeviceUnsupported: "This Mac cannot recognise speech without sending it away, so voice stays off."
            default: "Voice could not start."
            }
            return false
        }
    }

    /// One press starts listening, another ends it; it also ends by itself.
    func talk() {
        guard voiceReady else { return }
        if isListening { finishTalking(); return }
        do {
            try voice.begin()
            isListening = true
            present(title: "Listening", detail: "Say “focus monitor two”, “recenter”, “next track”…", seconds: 4)
            voiceLimit = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { self?.finishTalking() }
            }
        } catch { problem = "Voice could not start." }
    }

    private func finishTalking() {
        guard isListening else { return }
        voiceLimit?.cancel()
        isListening = false
        voice.end()
        session.scene.hideNote()
    }

    private func heard(_ result: Result<VoiceResult, VoiceError>) {
        guard case .success(let r) = result else { return }
        guard let command = r.command else {
            if !r.transcript.isEmpty { present(title: "Not a command", detail: "“\(r.transcript)”", seconds: 2.5) }
            return
        }
        switch command {
        case .focusMonitor(let n): session.focus(n - 1)
        case .exitFocus: session.scene.clearFocus()
        case .recenter: session.recenter()
        case .nextMonitor: session.focusNext()
        case .playPause: perform(.playPause)
        case .nextTrack: perform(.next)
        case .previousTrack: perform(.previous)
        case .quietOn: setQuiet(true)
        case .quietOff: setQuiet(false)
        }
    }

    func stopAll() {
        airPods.stop()
        voice.stop()
        digestTimer?.invalidate()
        Task { await monitor.pause() }
    }
}
