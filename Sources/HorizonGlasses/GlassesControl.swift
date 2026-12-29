import Foundation
import HorizonCore

/// The glasses' control channel. Reads their settings and changes nothing until asked: the only writes are
/// `takeOverButtons`, `giveBackButtons`, `follow`, `recentreCanvas`, `set`, `borrow` and `giveBack`.
///
/// Callbacks arrive on the control thread. Call `stop` when finished: it gives back the buttons and what was borrowed.
public final class GlassesControl: @unchecked Sendable {
    public enum Link: Equatable, Sendable {
        case off, noNetwork, connecting, connected
        case failed(String)
    }

    public enum Buttons: Equatable, Sendable {
        /// The glasses handle them, as they always do.
        case glasses
        case takingOver
        /// Horizon handles them.
        case horizon
        /// Horizon has asked the glasses to take them back and has no yes yet.
        case givingBack
    }

    /// What the glasses last said. nil means they did not answer, refused, or said something unknown.
    public struct State: Equatable, Sendable {
        public var link = Link.off
        public var firmware: String?
        public var calibration: GlassesCalibration?
        public var is3D: Bool?
        public var isUltrawide: Bool?
        public var anchorOn: Bool?
        public var follow: Bool?
        /// The wearer's screen size in 2D while Horizon has another there, also when that cannot be reached because of Ultrawide or 3D.
        public var owedSize: Int?
        /// The size in `settings` has been read since the kind of picture changed.
        public var isSizeFresh = false
        /// They do not name their mode, and Horizon has put them in Follow.
        public var followSent = false
        public var settings: [ControlWire.Setting: Int] = [:]
        /// How far the glasses let one go, where they say so. Differs between 2D, 3D and Ultrawide.
        public var ranges: [ControlWire.Setting: ClosedRange<Int>] = [:]
        /// Settings changed with `borrow`, and what will be put back.
        public var borrowed: [ControlWire.Setting: Int] = [:]
        /// The newest `set` of each setting that is over and read back. Until then `settings` may still hold an older value.
        public var settled: [ControlWire.Setting: Int] = [:]
        /// Percent, of the glasses' own speakers.
        public var speakerVolume: Int?
        /// °C, of the X1.
        public var chipTemperature: Int?
        public var buttons = Buttons.glasses
        /// Why the last takeover did not happen or ended by itself.
        public var buttonsProblem: String?

        public init() {}

        /// Horizon must not turn the picture against the head: the glasses do it themselves, or in Side View show it small in a corner. nil while they have not said.
        public var holdsPicture: Bool? {
            if isUltrawide == true { return true }
            if let mode = settings[.spaceMode] { return mode != 1 }
            // Spatial Anchor would otherwise keep one monitor flat for good.
            if followSent { return false }
            return anchorOn == nil && isUltrawide == nil ? nil : anchorOn == true
        }

        /// Set when the glasses hold the picture in space themselves. Horizon would then move it a second time.
        public var trackingConflict: String? {
            // The same signal as Ultrawide, one half for each eye.
            if is3D == true { return "The glasses are in 3D, so each eye sees another monitor. Turn 3D off in their menu." }
            if isUltrawide != true, settings[.spaceMode] == 0 || settings[.spaceMode] == nil && anchorOn == true && !followSent { return "The glasses' own anchor is on. Turn it off so only Horizon tracks your head." }
            if isUltrawide == true { return "The glasses are in Ultrawide and track your head themselves. Turn Ultrawide off." }
            if follow == false { return "The glasses are in Side View. Switch them to follow mode." }
            return nil
        }
    }

    /// The guardian as shipped: next to the app's own executable.
    public static var bundledGuardian: URL? {
        Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("horizon-guardian")
    }

    struct Timing: Sendable {
        /// The Aura takes a heartbeat this often. Whether the 1S needs one is unknown.
        var heartbeat = 0.05
        var answer = 2.0
        var refresh = 5.0
        var guardianStart = 5.0
        /// Asking the glasses again to take the buttons back.
        var giveBackAgain = 1.0
        /// The glasses refuse changes for 3 to 5 s after one of their display.
        var busy = 0.5
        var busyLimit = 12.0
        /// They take half a second to resize or move their screen.
        var moving = 0.7
    }

    var timing = Timing()
    /// Everything the glasses send, for exploring. Set before `start`. Presses show up here even while the glasses keep their buttons.
    public var trace: (@Sendable (UInt16, [UInt8]) -> Void)?
    private let endpoint: ControlEndpoint
    private let guardian: URL?
    private let onState: @Sendable (State) -> Void
    private let onButton: @Sendable (ButtonGesture) -> Void
    private let lock = NSLock()
    private var session: ControlSession?
    private var current = State()
    private var doubles: Set<GlassesButton> = []
    private var ticket = 0

    public init(endpoint: ControlEndpoint = .glasses, guardian: URL? = GlassesControl.bundledGuardian,
                onState: @escaping @Sendable (State) -> Void = { _ in }, onButton: @escaping @Sendable (ButtonGesture) -> Void = { _ in }) {
        self.endpoint = endpoint
        self.guardian = guardian
        self.onState = onState
        self.onButton = onButton
    }

    public var state: State { lock.withLock { current } }

    public func start() {
        lock.withLock {
            guard session == nil else { return }
            let s = ControlSession(owner: self, endpoint: endpoint, guardian: guardian, timing: timing)
            s.post(.doubles(doubles))
            session = s
            s.start()
        }
    }

    /// Gives the buttons back if Horizon has them, waiting up to `wait` seconds. If the glasses do not
    /// confirm in time, the guardian carries on. Then ends the connection.
    public func stop(wait: TimeInterval = 2.5) {
        let s = lock.withLock { () -> ControlSession? in
            defer { session = nil }
            return session
        }
        guard let s else { return }
        s.stop(wait: wait)
        let changed = lock.withLock { () -> Bool in
            guard session == nil, current != State() else { return false }
            current = State()
            return true
        }
        if changed { onState(State()) }
    }

    /// Asks for the buttons. Happens once the glasses have answered something on this connection and the
    /// guardian is on watch. If the connection is lost afterwards the buttons go back, and it must be asked again.
    public func takeOverButtons() { post(.buttons(true)) }
    public func giveBackButtons() { post(.buttons(false)) }

    /// Buttons with a double press action. All others report a single press at once.
    public func setDoublePressButtons(_ buttons: Set<GlassesButton>) {
        lock.withLock {
            doubles = buttons
            session?.post(.doubles(buttons))
        }
    }

    /// Stops the glasses holding the picture in place. Dropped if they are not connected.
    public func follow() { post(.write(.follow)) }
    /// Brings the glasses' own canvas in front of the head. Dropped if they are not connected.
    public func recentreCanvas() { post(.write(.recentreCanvas)) }

    /// What the user wants. It stays when Horizon ends. Read back afterwards, so `State.settings` says what the glasses made of it,
    /// once `State.settled` has reached the number returned here. Of several in a row only the last is sent.
    /// Dropped if the glasses are not connected or do not have the setting.
    @discardableResult
    public func set(_ s: ControlWire.Setting, to value: Int) -> Int {
        lock.withLock {
            ticket += 1
            session?.post(.set(s, value, ticket: ticket))
            return ticket
        }
    }

    /// What Horizon wants for now. What was there before is put back by `giveBack`, `stop`, the next connection if this one is
    /// lost, and the guardian if Horizon is killed. If the user changes the setting meanwhile, here or on the glasses, theirs stays.
    /// Waits until the glasses have answered. After a lost connection it must be asked again; see `State.borrowed`.
    /// `spaceMode` is asked for even if the glasses do not say which one they are in; then it cannot be put back.
    /// Screen size only in the ordinary 2D picture, since the glasses keep it apart for each. Not for the distance.
    public func borrow(_ s: ControlWire.Setting, to value: Int) { post(.borrow(s, value)) }
    public func giveBack(_ s: ControlWire.Setting) { post(.giveBack(s)) }
    public func giveBackAll() { post(.giveBack(nil)) }
    /// Their mode and kind of picture, now rather than at the next round.
    public func lookAgain() { post(.lookAgain) }

    private func post(_ c: ControlSession.Command) { lock.withLock { session?.post(c) } }

    func publish(_ state: State, from s: ControlSession) {
        let isNews = lock.withLock { () -> Bool in
            guard session === s else { return false }
            defer { current = state }
            return current != state
        }
        if isNews { onState(state) }
    }

    func report(_ gesture: ButtonGesture, from s: ControlSession) {
        if lock.withLock({ session === s }) { onButton(gesture) }
    }
}
