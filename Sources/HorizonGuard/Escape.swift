import AppKit
import Carbon.HIToolbox
import Darwin

/// ⌃⌥Escape from outside Horizon. A second process, `horizon-guardian --escape`, holds the shortcut too, asks Horizon to stop, and ends it by
/// force when it does not. So it works while Horizon's main thread hangs. macOS then removes the monitors, whose process is gone, and
/// the other `horizon-guardian` puts back the glasses' settings.
///
/// One runs for each session. Lines on its standard input: "beat", "stopping", "helper", "over"; on its output: "ready", "refused", "stop", "mark", "force REASON".
public final class EscapeGuard: @unchecked Sendable {
    public struct Calls: Sendable {
        /// On the main thread. Must begin to stop; `stopping` is said for it.
        public var stop: @MainActor @Sendable () -> Void = {}
        /// Not on the main thread, which may be stuck: Horizon is about to be ended.
        public var force: @Sendable (EscapeRules.Reason?) -> Void = { _ in }
        /// Not on the main thread. True: both shortcuts are held. False: macOS refused one.
        public var ready: @Sendable (Bool) -> Void = { _ in }
        /// Not on the main thread. It ended without being asked; another one is started, twice at most.
        public var lost: @Sendable () -> Void = {}
        public init() {}
    }

    private let executable: URL, arguments: [String], calls: Calls
    private let queue = DispatchQueue(label: "Horizon escape", qos: .userInitiated)
    // All on the queue.
    private var line: FileHandle?, isOver = false, starts = 0, usedHelper = false, isStopping = false

    public init(executable: URL, log: EventLog?, version: String, keys: [EscapeKey] = EscapeKey.standard, calls: Calls) {
        self.executable = executable
        self.calls = calls
        arguments = ["--escape", "--version", version, "--keys", keys.map { "\($0.code):\($0.modifiers)" }.joined(separator: ",")]
            + (log.map { ["--log", $0.directory.path(percentEncoded: false)] } ?? [])
    }

    public func start() { queue.async { [self] in launch() } }
    /// The main thread is alive. Every second or so; its absence is what the guardian watches for.
    public func beat() { say("beat") }
    public func stopping() { queue.async { [self] in isStopping = true; write("stopping") } }
    /// A display was changed by a helper process, which does not end with Horizon.
    public func changedForSession() { queue.async { [self] in usedHelper = true; write("helper") } }
    /// The session is over and everything is back.
    public func over() {
        queue.async { [self] in
            write("over")
            isOver = true
            try? line?.close()
            line = nil
        }
    }

    private func say(_ word: String) { queue.async { [self] in write(word) } }
    private func write(_ word: String) {
        guard let line else { return }
        // Never waits: a guardian that does not read is of no use anyway.
        let bytes = Array((word + "\n").utf8)
        _ = Darwin.write(line.fileDescriptor, bytes, bytes.count)
    }

    private func launch() {
        guard !isOver, starts < 3 else { return }
        starts += 1
        let process = Process(), to = Pipe(), from = Pipe()
        let fd = to.fileHandleForWriting.fileDescriptor
        // Another child of the app holding this end would keep the guardian from seeing the app go.
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = to
        process.standardOutput = from
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return calls.lost() }
        try? to.fileHandleForReading.close()
        try? from.fileHandleForWriting.close()
        line = to.fileHandleForWriting
        if usedHelper { write("helper") }
        if isStopping { write("stopping") }
        let output = from.fileHandleForReading
        let t = Thread { [self] in
            Lines.read(output.fileDescriptor, heard)
            try? output.close()
            process.waitUntilExit()
            queue.async { [self] in
                guard !isOver else { return }
                line = nil
                calls.lost()
                // Not at once, in case it cannot live here.
                queue.asyncAfter(deadline: .now() + 1) { [self] in launch() }
            }
        }
        t.name = "Horizon escape"
        t.qualityOfService = .userInitiated
        t.start()
    }

    private func heard(_ word: String) {
        switch word {
        case "ready": calls.ready(true)
        case "refused": calls.ready(false)
        case "stop": onMain { [self] in calls.stop(); stopping() }
        default: if word.hasPrefix("force") { calls.force(EscapeRules.Reason.allCases.first { word == "force \($0)" }) }
        }
    }
}

/// Through the run loop, not the main queue: that one stands still while something waits inside one of its blocks.
func onMain(_ act: @escaping @MainActor @Sendable () -> Void) {
    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { MainActor.assumeIsolated { act() } }
    CFRunLoopWakeUp(CFRunLoopGetMain())
}

enum Lines {
    /// Until the other end closes.
    static func read(_ fd: Int32, _ heard: (String) -> Void) {
        var bytes = [UInt8](repeating: 0, count: 256), rest: [UInt8] = []
        while true {
            let n = Darwin.read(fd, &bytes, bytes.count)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { return }
            rest += bytes.prefix(n)
            while let end = rest.firstIndex(of: 10) {
                heard(String(decoding: rest[..<end], as: UTF8.self))
                rest.removeSubrange(...end)
            }
        }
    }
}

public struct EscapeKey: Sendable, Equatable {
    public var code: Int, modifiers: Int
    public init(code: Int, modifiers: Int) { (self.code, self.modifiers) = (code, modifiers) }
    /// The way out, and "Something went wrong". macOS tells every process that holds a shortcut, so Horizon may hold them as well.
    public static let standard = [EscapeKey(code: kVK_Escape, modifiers: controlKey | optionKey), EscapeKey(code: kVK_ANSI_W, modifiers: controlKey | optionKey)]
}

/// What `horizon-guardian --escape` runs. The keys arrive on the main thread; everything else happens on two others, so that it goes on
/// even if macOS's window server holds up this process as well.
public enum EscapeMain {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var rules = EscapeRules(), isOver = false, isEnding = false, usedHelper = false
        let parent = getppid(), log: EventLog?
        init(log: EventLog?) { self.log = log }

        func say(_ word: String) {
            let bytes = Array((word + "\n").utf8)
            _ = Darwin.write(STDOUT_FILENO, bytes, bytes.count)
        }

        func pressed() {
            log?.note("escape pressed")
            act(lock.withLock { rules.pressed(at: upSeconds()) })
        }

        func act(_ action: EscapeRules.Action?) {
            switch action {
            case nil: break
            case .ask: say("stop")
            case .force(let reason): force(reason)
            }
        }

        private func force(_ reason: EscapeRules.Reason) {
            let begins = lock.withLock { () -> Bool in
                defer { isEnding = true }
                return !isEnding && !isOver
            }
            guard begins else { return }
            // Not on the thread the keys arrive on, and not holding up anything else.
            Thread.detachNewThread { [self] in
                log?.note("ending Horizon by force", ["because": .init(reason)])
                say("force \(reason)")
                log?.flush()
                // A moment for Horizon to write down why, and perhaps to finish after all.
                Thread.sleep(forTimeInterval: 0.3)
                // The parent, as long as it still is: its number cannot have gone to another process then.
                guard !lock.withLock({ isOver }), parent > 1, getppid() == parent else { return leave() }
                kill(parent, SIGKILL)
                let end = upSeconds() + 5
                while getppid() == parent, upSeconds() < end { Thread.sleep(forTimeInterval: 0.02) }
                log?.note(getppid() == parent ? "Horizon does not end" : "Horizon ended by force")
                leave()
            }
        }

        /// Horizon is gone, or its session.
        func leave() {
            let (over, helper) = lock.withLock { (isOver, usedHelper) }
            if !over, helper {
                // Everything else ended with Horizon. After macOS has done that, or it would be undone again.
                Thread.sleep(forTimeInterval: 1.5)
                CGRestorePermanentDisplayConfiguration()
                log?.note("displays put back")
            }
            log?.flush()
            exit(EX_OK)
        }

        func isHeld() -> Bool {
            var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, parent]
            guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0 else { return false }
            return info.kp_proc.p_flag & P_TRACED != 0 || Int32(info.kp_proc.p_stat) == SSTOP
        }
    }

    public static func run(_ arguments: [String]) -> Int32 {
        var options: [String: String] = [:], rest = arguments[...]
        while let key = rest.popFirst() {
            guard key.hasPrefix("--"), let value = rest.popFirst() else { return EX_USAGE }
            options[key] = value
        }
        let keys = (options["--keys"] ?? "").split(separator: ",").compactMap { k -> EscapeKey? in
            let p = k.split(separator: ":").compactMap { Int($0) }
            return p.count == 2 ? EscapeKey(code: p[0], modifiers: p[1]) : nil
        }
        // It must outlive whatever ends the app: Ctrl-C, a closed terminal, a kill of the whole group.
        for s in [SIGINT, SIGHUP, SIGTERM, SIGPIPE] { signal(s, SIG_IGN) }
        setsid()
        let state = State(log: options["--log"].map { EventLog(directory: URL(fileURLWithPath: $0, isDirectory: true), by: "guardian", version: options["--version"] ?? "") })

        let reader = Thread {
            Lines.read(STDIN_FILENO) { word in
                state.lock.withLock {
                    switch word {
                    case "beat": state.rules.beat()
                    case "stopping": state.rules.stopping(at: upSeconds())
                    case "helper": state.usedHelper = true
                    case "over": state.isOver = true
                    default: break
                    }
                }
            }
            let (over, ending) = state.lock.withLock { (state.isOver, state.isEnding) }
            if ending { return } // `force` does the rest.
            if !over { state.log?.note("Horizon ended during a session") }
            state.leave()
        }
        let watch = Thread {
            while true {
                Thread.sleep(forTimeInterval: 0.25)
                let held = state.isHeld()
                state.act(state.lock.withLock { state.isOver ? nil : state.rules.tick(at: upSeconds(), isHeld: held) })
            }
        }
        // The same as a press, for whoever has no keyboard at hand: `pkill -USR1 -f 'horizon-guardian --escape'`, also over the network.
        signal(SIGUSR1, SIG_IGN)
        let asked = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: DispatchQueue(label: "Horizon asked"))
        asked.setEventHandler { state.pressed() }
        asked.resume()
        for t in [reader, watch] { t.qualityOfService = .userInitiated; t.start() }

        MainActor.assumeIsolated {
            // No icon, no windows, never in front.
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            let holds = Shortcuts.hold(keys) { $0 == 0 ? state.pressed() : state.log?.note("went wrong") }
            state.say(holds ? "ready" : "refused")
            withExtendedLifetime(asked) { app.run() }
        }
        return EX_OK
    }
}

/// Through Carbon, which needs no permission.
@MainActor
enum Shortcuts {
    private static var pressed: (Int) -> Void = { _ in }
    static let signature: OSType = 0x485A_4553
    private static var handler: EventHandlerRef?

    /// False if macOS refused one. The others are held then.
    static func hold(_ keys: [EscapeKey], _ act: @escaping (Int) -> Void) -> Bool {
        pressed = act
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard id.signature == Shortcuts.signature else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated { Shortcuts.pressed(Int(id.id)) }
            return noErr
        }, 1, &spec, nil, &handler)
        var all = handler != nil
        for (i, k) in keys.enumerated() {
            var reference: EventHotKeyRef?
            if RegisterEventHotKey(UInt32(k.code), UInt32(k.modifiers), EventHotKeyID(signature: signature, id: UInt32(i)), GetApplicationEventTarget(), 0, &reference) != noErr { all = false }
        }
        return all
    }
}
