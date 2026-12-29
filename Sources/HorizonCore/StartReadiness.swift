import CoreGraphics
import Foundation

/// The waits and choices of starting and stopping, in one place so that they can be tried on a real Mac without
/// building again: HORIZON_START="creation=single,arrangedQuiet=300". Times are in milliseconds.
public struct StartTuning: Equatable, Sendable, CustomStringConvertible {
    public enum Order: String, Sendable {
        /// All at the same time.
        case parallel
        /// One call after another, without waiting for the result to show.
        case sequence
        /// Each one finished before the next begins: slowest, and how Horizon first did it.
        case single
    }

    public var creation = Order.parallel
    public var removal = Order.parallel
    public var streams = Order.parallel
    /// The glasses fade to black for this long before anything else, because macOS stops the fade while it makes a monitor.
    public var fade = 130.0
    /// How many monitors are made before the session runs. The others follow.
    public var first = 1.0
    /// 1: ask what can be recorded while still arranging. 0: only afterwards.
    public var earlyContent = 1.0
    public var poll = 10.0
    /// The new monitors must be listed and nothing may move for this long before arranging.
    public var listedQuiet = 40.0
    /// After separating mirrored glasses: longer, because a real display has to find its signal again.
    public var apartQuiet = 200.0
    public var apartLimit = 1500.0
    /// The arrangement must be as planned for this long to count as reached.
    public var arrangedQuiet = 120.0
    /// Another arrangement must have lasted this long to count as macOS overriding ours.
    public var overriddenAfter = 250.0
    /// Then starting goes on whatever the arrangement is.
    public var arrangedLimit = 1500.0
    /// How often to arrange again before accepting what macOS does.
    public var retries = 3.0
    /// How long after starting a late override is still put right.
    public var watch = 4000.0
    /// Then the session runs even if a monitor has not sent a picture yet.
    public var pictureLimit = 2000.0

    public init() {}

    private static let orders: [(String, WritableKeyPath<Self, Order>)] = [("creation", \.creation), ("removal", \.removal), ("streams", \.streams)]
    private static let numbers: [(String, WritableKeyPath<Self, Double>)] = [
        ("fade", \.fade), ("first", \.first), ("earlyContent", \.earlyContent), ("poll", \.poll), ("listedQuiet", \.listedQuiet), ("apartQuiet", \.apartQuiet), ("apartLimit", \.apartLimit),
        ("arrangedQuiet", \.arrangedQuiet), ("overriddenAfter", \.overriddenAfter), ("arrangedLimit", \.arrangedLimit),
        ("retries", \.retries), ("watch", \.watch), ("pictureLimit", \.pictureLimit),
    ]

    /// Nil when any part is not understood, so that a typing mistake is not measured as if it were a setting.
    public init?(_ text: String) {
        for part in text.split(separator: ",") {
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2 else { return nil }
            if let (_, path) = Self.orders.first(where: { $0.0 == pair[0] }), let order = Order(rawValue: pair[1]) {
                self[keyPath: path] = order
            } else if let (_, path) = Self.numbers.first(where: { $0.0 == pair[0] }), let n = Double(pair[1]), (0...10_000).contains(n) {
                self[keyPath: path] = n
            } else { return nil }
        }
        poll = max(1, poll)
    }

    public var description: String {
        (Self.orders.map { "\($0.0)=\(self[keyPath: $0.1].rawValue)" } + Self.numbers.map { "\($0.0)=\(Int(self[keyPath: $0.1]))" }).joined(separator: ",")
    }
}

/// When each part of starting or stopping was done.
public struct Timeline: Sendable, CustomStringConvertible {
    public private(set) var marks: [(name: String, milliseconds: Double)] = []
    private let began: Double

    public init(at now: Double) { began = now }
    public func milliseconds(at now: Double) -> Double { (now - began) * 1000 }
    public mutating func mark(_ name: String, at now: Double) { marks.append((name, (now - began) * 1000)) }
    public var description: String { marks.map { "\($0.name) \(Int($0.milliseconds.rounded()))" }.joined(separator: " · ") + " ms" }
}

/// Where one display is and how sharp.
public struct DisplayPlace: Equatable, Sendable {
    public var bounds: CGRect
    public var pixelsWide: Int
    public init(bounds: CGRect, pixelsWide: Int) {
        self.bounds = bounds
        self.pixelsWide = pixelsWide
    }
}

/// How long something has stayed the same.
public struct Steadiness<State: Equatable> {
    private var last: State?
    private var since = 0.0
    public init() {}

    public mutating func seconds(_ state: State, at now: Double) -> Double {
        if state != last {
            last = state
            since = now
        }
        return now - since
    }
}

/// Tells an arrangement that holds from one macOS is about to change or already did.
/// Arranged too early, macOS has not placed new monitors yet and does it over (found by Pocket XR).
public struct ArrangementCheck {
    public enum Verdict: Equatable, Sendable {
        case wait, asPlanned
        /// macOS did something else. Arrange again, then call `arranged`.
        case arrangeAgain
        /// It is steady but not as planned, and asking again has not helped.
        case accepted
    }

    public private(set) var plan: [UInt32: DisplayPlace] = [:]
    private var steadiness = Steadiness<[UInt32: DisplayPlace]>()
    private var retries: Int
    private let quiet: Double, overriddenAfter: Double

    public init(_ tuning: StartTuning) {
        retries = Int(tuning.retries)
        quiet = tuning.arrangedQuiet / 1000
        overriddenAfter = tuning.overriddenAfter / 1000
    }

    /// A new arrangement has just been asked for.
    public mutating func arranged(_ plan: [UInt32: DisplayPlace]) {
        self.plan = plan
        steadiness = .init()
    }

    /// Something new was arranged on purpose, so macOS may override that as often as at the start.
    public mutating func renew(_ tuning: StartTuning) { retries = Int(tuning.retries) }

    /// `now` holds the displays of the plan that are there.
    public mutating func look(_ places: [UInt32: DisplayPlace], at now: Double) -> Verdict {
        let steady = steadiness.seconds(places, at: now)
        if places == plan { return steady >= quiet ? .asPlanned : .wait }
        // One is missing: that is an unplugged display, which arranging cannot bring back.
        guard Set(places.keys) == Set(plan.keys), steady >= overriddenAfter else { return .wait }
        guard retries > 0 else { return .accepted }
        retries -= 1
        return .arrangeAgain
    }
}
