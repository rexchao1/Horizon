import Foundation
import simd

/// A monitor as it should be drawn right now.
public struct PanelState: Equatable, Sendable {
    public var slot: Int
    public var orientation: simd_quatd
    public var distance: Double
    public var width: Double
    public var brightness: Double
    /// Under which key the compositor has its picture; nil for the slot's own.
    public var picture: Int?
    /// Metres to the right within the monitor's own plane.
    public var aside = 0.0
    public var aspect = Slots.aspect
    /// 0 lets everything behind it through.
    public var opacity = 1.0
    /// 0 to 1, the light around the edge of the one being looked at.
    public var glow = 0.0
    /// 0 is flat, 1 bent around the wearer: see `Curve`.
    public var curve = 0.0
    /// Degrees, 0 faces the wearer: see `Lean`.
    public var lean = 0.0
    public var height: Double { width / aspect }

    /// Panel space (unit square centred on zero) to world. For a bent monitor of the plane that touches its middle.
    public var model: simd_double4x4 {
        let scale = simd_double4x4(diagonal: SIMD4(width, height, 1, 1))
        var translate = matrix_identity_double4x4
        translate.columns.3 = SIMD4(aside, 0, -distance, 1)
        guard isLeaning else { return simd_double4x4(orientation) * translate * scale }
        return simd_double4x4(orientation) * translate * simd_double4x4(simd_quatd(angle: -lean * .pi / 180, axis: SIMD3(1, 0, 0))) * scale
    }

    public var corners: [SIMD3<Double>] {
        [(-0.5, -0.5), (0.5, -0.5), (-0.5, 0.5), (0.5, 0.5)].map { point($0, $1) }
    }
}

public enum Visibility: Int, Comparable, Sendable {
    /// The glasses show nothing at all.
    case asleep = -1
    /// Far outside the view: capture is stopped down to a trickle.
    case hidden = 0
    /// Just outside the view, or about to enter it.
    case near
    case visible
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Where the head will be while a stream is being raised, from its speed and how that is changing.
/// Speed alone is too late: neighbours are about 2.4° outside the view, reached 60 ms into a fast glance.
public struct HeadForecast: Sendable {
    public struct Pose: Sendable {
        public var head: simd_quatd
        public var ahead: TimeInterval
    }

    /// Raising a stream took 59 to 109 ms (docs/status.md); the rest is margin.
    public var lead: TimeInterval = 0.16
    private var acceleration = SIMD3<Double>.zero
    private var last: (velocity: SIMD3<Double>, time: TimeInterval)?

    public init() {}

    /// `velocity` in rad/s about the head's own axes. Call it regularly, about every 8 ms.
    public mutating func poses(head: simd_quatd, velocity: SIMD3<Double>, at time: TimeInterval) -> [Pose] {
        if let last, time > last.time, time - last.time < 0.05 {
            // Smoothed over about two calls, or the sensor's noise alone would reach a neighbour now and then.
            let dt = time - last.time
            acceleration += ((velocity - last.velocity) / dt - acceleration) * min(1, dt / 0.016)
        } else { acceleration = .zero }
        last = (velocity, time)
        // Steps small enough that no monitor is jumped over on the way.
        return (1...4).map { i in
            let t = lead * Double(i) / 4
            let turn = velocity * t + acceleration * t * t / 2, angle = simd_length(turn)
            guard angle > 1e-6 else { return Pose(head: head, ahead: t) }
            return Pose(head: head * simd_quatd(angle: min(angle, .pi / 2), axis: turn / angle), ahead: t)
        }
    }
}

/// A number on its way from one value to another, slow at both ends.
public struct Glide: Equatable, Sendable {
    public private(set) var target: Double
    private var from: Double, began = 0.0, over = 0.0, isHurried = false

    public init(_ value: Double) { (target, from) = (value, value) }

    public func value(at time: Double) -> Double {
        guard over > 0, time < began + over else { return target }
        let x = max(0, (time - began) / over)
        return from + (target - from) * (isHurried ? 1 - (1 - x) * (1 - x) * (1 - x) : x * x * (3 - 2 * x))
    }
    public func isMoving(at time: Double) -> Bool { over > 0 && time < began + over }

    /// Leaves from wherever it is. `hurried` starts fast: for a target that is itself being dragged.
    public mutating func go(to new: Double, at time: Double, over seconds: Double, hurried: Bool = false) {
        guard new != target else { return }
        (from, target, began, over, isHurried) = (value(at: time), new, time, seconds, hurried)
    }
    /// For a slider: its small steps count at once, and a click far away glides there.
    public mutating func follow(_ new: Double, at time: Double, small: Double = 0.04) {
        let wasMoving = isMoving(at: time)
        if abs(new - target) < small, !wasMoving { self = Glide(new) } else { go(to: new, at: time, over: wasMoving ? 0.2 : 0.3, hurried: wasMoving) }
    }
    public mutating func restart(from old: Double, to new: Double, at time: Double, over seconds: Double, hurried: Bool = false) {
        (from, target, began, over, isHurried) = (old, new, time, seconds, hurried)
    }
}

/// The monitors around the wearer, and everything about them that changes with time: each fades in once it has a picture,
/// fades out when it is removed, slides to a new place, and changes one picture for another by dissolving.
/// Focus brings one monitor to where the wearer is looking at pixel-exact size. The layout itself is never modified by that.
public struct SpatialScene: Sendable {
    public private(set) var layout: MonitorLayout
    public var optics: Optics
    public static let transition: TimeInterval = 0.25
    public static let slide: TimeInterval = 0.45

    /// How a new layout comes about.
    public enum Change: Sendable {
        case atOnce
        /// The user is dragging something: small steps count at once.
        case live
        case calm
    }

    private struct Place: Equatable, Sendable {
        var yaw, pitch, distance, width, aspect: Double
        init(_ p: Placement) { (yaw, pitch, distance, width, aspect) = (p.yaw, p.pitch, p.distance, p.width, p.shape.aspect) }
        func mixed(_ b: Place, _ k: Double) -> Place {
            if k >= 1 { return b }
            var r = self
            r.yaw += Angles.wrap(b.yaw - yaw) * k
            r.pitch += (b.pitch - pitch) * k
            r.distance += (b.distance - distance) * k
            r.width += (b.width - width) * k
            r.aspect += (b.aspect - aspect) * k
            return r
        }
        func isAcross(from b: Place) -> Bool { hypot(Angles.wrap(yaw - b.yaw), pitch - b.pitch) > 60 }
        func isFar(from b: Place) -> Bool {
            abs(Angles.wrap(yaw - b.yaw)) > 3 || abs(pitch - b.pitch) > 3 || abs(width / b.width - 1) > 0.06 || abs(distance / b.distance - 1) > 0.06 || aspect != b.aspect
        }
    }

    /// One monitor's way through time.
    private struct Track: Sendable {
        var from: Place, to: Place, move = Glide(1)
        var curve: Glide, lean: Glide
        /// Too far to slide across the view: it fades out where it was and in where it goes.
        var left: Place?, leap = Glide(1)
        var isWanted = true, hasPicture: Bool
        var presence: Glide, light: Glide
        var focus = Glide(0), focusFrom = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), focusTo = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), turn = Glide(1)
        var picture: Int, swap = Glide(1)
        /// Its place in another shape, taken up with the first picture of that shape: macOS needs a second to make it.
        var reshaped: Place?
        var oldPicture: Int?

        func place(at t: Double) -> Place { from.mixed(to, move.value(at: t)) }
        func focusOrientation(at t: Double) -> simd_quatd { let k = turn.value(at: t); return k >= 1 ? focusTo : simd_slerp(focusFrom, focusTo, k) }
        mutating func appear(at t: Double) {
            let shows = isWanted && hasPicture
            presence.go(to: shows ? 1 : 0, at: t, over: shows ? SpatialScene.transition : 0.2)
        }
        func isMoving(at t: Double) -> Bool { [move, curve, lean, leap, presence, light, focus, turn, swap].contains { $0.isMoving(at: t) } }
    }
    private var tracks: [Int: Track] = [:]
    public private(set) var focusedSlot: Int?
    /// Monitors brought to the front by focus, the last one on top. Each comes over the others by dissolving, or a monitor under
    /// another would be on top of it from one picture to the next.
    private var fronts: [(slot: Int, cover: Glide)] = []

    /// Where the layout's own zero hangs in the world: set by recentring, in degrees.
    public private(set) var origin = (yaw: 0.0, pitch: 0.0)
    private var formerOrigin = (yaw: 0.0, pitch: 0.0), settling = Glide(1)

    public init(layout: MonitorLayout, optics: Optics) {
        self.layout = layout
        self.optics = optics
        begin(layout, havePictures: true)
    }

    // MARK: What is there

    /// Starts over, with everything in its place. Without pictures each monitor stays dark until `show(picture:of:)`.
    public mutating func begin(_ new: MonitorLayout, havePictures: Bool) {
        layout = new
        focusedSlot = nil
        fronts = []
        tracks = [:]
        for p in new.placements {
            tracks[p.slot] = Track(from: Place(p), to: Place(p), curve: Glide(p.curve), lean: Glide(p.lean), hasPicture: havePictures, presence: Glide(havePictures ? 1 : 0), light: Glide(1), picture: p.slot)
        }
    }

    /// `havePictures` says whether monitors that are new here already have one.
    public mutating func show(_ new: MonitorLayout, _ change: Change, havePictures: Bool, at time: TimeInterval) {
        if change == .atOnce, havePictures { return begin(new, havePictures: true) }
        layout = new
        for p in new.placements {
            guard var t = tracks[p.slot] else {
                var t = Track(from: Place(p), to: Place(p), curve: Glide(p.curve), lean: Glide(p.lean), hasPicture: havePictures, presence: Glide(0), light: Glide(focusedSlot == nil ? 1 : 0.2), picture: p.slot)
                t.appear(at: time)
                tracks[p.slot] = t
                continue
            }
            var goal = Place(p)
            t.reshaped = nil
            if change == .atOnce || t.presence.value(at: time) < 0.01 { (t.curve, t.lean) = (Glide(p.curve), Glide(p.lean)) } else if change == .live {
                t.curve.follow(p.curve, at: time)
                t.lean.follow(p.lean, at: time, small: 2)
            } else {
                t.curve.go(to: p.curve, at: time, over: Self.slide)
                t.lean.go(to: p.lean, at: time, over: Self.slide)
            }
            if goal.aspect != t.to.aspect, change != .atOnce, !havePictures, t.hasPicture, t.presence.value(at: time) > 0.01 {
                t.reshaped = goal
                (goal.aspect, goal.width) = (t.to.aspect, t.to.width)
            }
            if goal != t.to {
                let isFar = goal.isFar(from: t.to), wasMoving = t.move.isMoving(at: time)
                if change == .atOnce || t.presence.value(at: time) < 0.01 || t.focus.value(at: time) == 1 || (change == .live && !isFar && !wasMoving) {
                    (t.from, t.to, t.move) = (goal, goal, Glide(1))
                } else if change == .live, !isFar {
                    // It arrives in the same time, a little further on.
                    t.to = goal
                } else if goal.isAcross(from: t.place(at: time)) {
                    t.left = t.place(at: time)
                    (t.from, t.to, t.move) = (goal, goal, Glide(1))
                    t.leap.restart(from: 0, to: 1, at: time, over: 0.35)
                } else {
                    let live = change == .live
                    t.from = t.place(at: time)
                    t.to = goal
                    t.move.restart(from: 0, to: 1, at: time, over: live ? (wasMoving ? 0.2 : 0.3) : Self.slide, hurried: live && wasMoving)
                }
            }
            if !t.isWanted, focusedSlot != p.slot {
                t.focus.go(to: 0, at: time, over: Self.transition)
                t.light.go(to: focusedSlot == nil ? 1 : 0.2, at: time, over: Self.transition)
            }
            t.isWanted = true
            t.appear(at: time)
            tracks[p.slot] = t
        }
        for slot in tracks.keys where !new.placements.contains(where: { $0.slot == slot }) {
            tracks[slot]!.isWanted = false
            tracks[slot]!.appear(at: time)
        }
        // The others are dimmed for as long as one is focused.
        if let f = focusedSlot, tracks[f]?.isWanted != true { clearFocus(at: time) }
    }

    /// A key no picture on show uses, for the next picture of a monitor.
    public func freePictureKey(_ slot: Int) -> Int {
        let t = tracks[slot]
        // While a slot still waits for its first one, whatever lies under its key is not shown.
        guard let t, t.hasPicture || t.presence.value(at: .infinity) > 0 || t.oldPicture != nil else { return slot }
        return (0...2).map { slot + $0 * 10 }.first { $0 != t.picture && $0 != t.oldPicture }!
    }

    /// The monitor has a new picture: the first makes it appear, a later one takes the place of the last by dissolving.
    public mutating func show(picture key: Int, of slot: Int, at time: TimeInterval) {
        guard var t = tracks[slot] else { return }
        if t.presence.value(at: time) > 0.01, t.picture != key {
            t.oldPicture = t.picture
            t.swap.restart(from: 0, to: 1, at: time, over: 0.3)
        } else { t.oldPicture = nil; t.swap = Glide(1) }
        if let goal = t.reshaped {
            t.from = t.place(at: time)
            t.to = goal
            t.move.restart(from: 0, to: 1, at: time, over: 0.3)
            t.reshaped = nil
        }
        t.picture = key
        t.hasPicture = true
        t.appear(at: time)
        tracks[slot] = t
    }

    /// The real monitor is gone. If its place is wanted again it waits for the picture of the next one.
    public mutating func forgetPicture(of slot: Int, at time: TimeInterval) {
        tracks[slot]?.hasPicture = false
        tracks[slot]?.appear(at: time)
    }

    /// Pictures that are no longer shown since the last call.
    public mutating func finished(at time: TimeInterval) -> [Int] {
        var keys: [Int] = []
        for (slot, t) in tracks {
            if let old = t.oldPicture, !t.swap.isMoving(at: time) { keys.append(old); tracks[slot]!.oldPicture = nil }
            if !t.isWanted, t.presence.value(at: time) == 0 { keys += [t.picture, tracks[slot]!.oldPicture].compactMap { $0 }; tracks[slot] = nil }
        }
        return keys
    }

    /// Monitors that wait for their first picture.
    public var waiting: Set<Int> { Set(tracks.filter { $0.value.isWanted && !$0.value.hasPicture }.keys) }

    // MARK: Where it is

    /// Hangs the layout so that its middle is where the wearer looks. Each monitor is lifted by itself and stays
    /// level with the room. A single monitor is its own middle, wherever it stands in the layout.
    public mutating func place(yaw: Double, pitch: Double, at time: TimeInterval = 0, over seconds: TimeInterval = 0) {
        let middle = layout.placements.count == 1 ? layout.placements[0] : nil
        let now = origin(at: time)
        origin = (Angles.wrap(yaw - (middle?.yaw ?? 0)), min(max(pitch, -50), 50) - (middle?.pitch ?? 0))
        formerOrigin = now
        settling.restart(from: 0, to: 1, at: time, over: seconds)
    }

    private func origin(at time: TimeInterval) -> (yaw: Double, pitch: Double) {
        let k = settling.value(at: time)
        guard k < 1 else { return origin }
        return (formerOrigin.yaw + Angles.wrap(origin.yaw - formerOrigin.yaw) * k, formerOrigin.pitch + (origin.pitch - formerOrigin.pitch) * k)
    }

    /// Roll is dropped on purpose: a focused monitor is always level.
    public mutating func setFocus(_ slot: Int, head: simd_quatd, at time: TimeInterval) {
        guard tracks[slot]?.isWanted == true else { return }
        let look = Angles.yawPitch(of: head), goal = Angles.orientation(yawDegrees: look.yaw, pitchDegrees: look.pitch)
        focusedSlot = slot
        fronts = fronts.enumerated().filter { i, f in
            tracks[f.slot].map { $0.focus.value(at: time) > 0 } ?? false && !fronts[(i + 1)...].contains { $0.slot == f.slot && $0.cover.value(at: time) == 1 }
        }.map(\.element)
        if fronts.last?.slot != slot {
            var cover = Glide(0)
            cover.go(to: 1, at: time, over: Self.transition)
            fronts.append((slot, cover))
        }
        for s in tracks.keys {
            tracks[s]!.light.go(to: s == slot ? 1 : 0.2, at: time, over: Self.transition)
            guard s == slot else { tracks[s]!.focus.go(to: 0, at: time, over: Self.transition); continue }
            if tracks[s]!.focus.value(at: time) < 0.01 { tracks[s]!.turn = Glide(1) } else {
                tracks[s]!.focusFrom = tracks[s]!.focusOrientation(at: time)
                tracks[s]!.turn.restart(from: 0, to: 1, at: time, over: Self.transition)
            }
            tracks[s]!.focusTo = goal
            tracks[s]!.focus.go(to: 1, at: time, over: Self.transition)
        }
    }

    public mutating func clearFocus(at time: TimeInterval) {
        guard focusedSlot != nil else { return }
        focusedSlot = nil
        // One that is leaving fades out where it is.
        for s in tracks.keys where tracks[s]!.isWanted {
            tracks[s]!.focus.go(to: 0, at: time, over: Self.transition)
            tracks[s]!.light.go(to: 1, at: time, over: Self.transition)
        }
    }

    public func isAnimating(at time: TimeInterval) -> Bool { settling.isMoving(at: time) || tracks.values.contains { $0.isMoving(at: time) } }

    private func panel(_ slot: Int, _ t: Track, _ origin: (yaw: Double, pitch: Double), at time: TimeInterval, place: Place? = nil) -> PanelState {
        let p = place ?? t.place(at: time), k = t.focus.value(at: time)
        var state = PanelState(slot: slot, orientation: Angles.orientation(yawDegrees: p.yaw + origin.yaw, pitchDegrees: p.pitch + origin.pitch),
                               distance: p.distance, width: p.width, brightness: t.light.value(at: time), aspect: p.aspect)
        state.curve = t.curve.value(at: time)
        // Focus is for reading, and a monitor reads best facing the wearer.
        state.lean = t.lean.value(at: time) * (1 - k)
        if k > 0 {
            state.orientation = simd_slerp(state.orientation, t.focusOrientation(at: time), k)
            state.width += (optics.fillingWidth(distance: p.distance, curve: state.curve) * p.aspect / Slots.aspect - state.width) * k
        }
        return state
    }

    /// Adds which picture each shows and how strongly, and under a dissolving one the last.
    private func dressed(_ panels: [PanelState], at time: TimeInterval) -> [PanelState] {
        panels.flatMap { p -> [PanelState] in
            guard let t = tracks[p.slot] else { return [] }
            let presence = p.opacity, k = t.swap.value(at: time)
            guard presence > 0 else { return [] }
            var new = p
            new.picture = t.picture
            new.opacity = presence * k
            guard let key = t.oldPicture, k < 1 else { return [new] }
            var old = p
            old.picture = key
            old.opacity = presence
            return [old, new]
        }
    }

    /// Back to front, so the focused monitor covers the others. More than one for a slot while its picture changes.
    public func panels(at time: TimeInterval) -> [PanelState] {
        let origin = origin(at: time)
        // How much of each monitor is in its ordinary place in the order, and how much in front. Together never more than the monitor itself.
        var rest = tracks.mapValues { presence(of: $0, at: time) }, inFront: [PanelState] = []
        for f in fronts.reversed() {
            guard let t = tracks[f.slot], case let k = f.cover.value(at: time) * min(1, 2 * t.focus.value(at: time)), k > 0, let left = rest[f.slot], left > 0 else { continue }
            var p = panel(f.slot, t, origin, at: time)
            p.opacity = left * k
            inFront.insert(p, at: 0)
            rest[f.slot] = k >= 1 ? 0 : left * (1 - k) / (1 - left * k)
        }
        let all = tracks.map { slot, t in
            var p = panel(slot, t, origin, at: time)
            p.opacity = rest[slot]!
            return (isWanted: t.isWanted, panel: p)
        }
        let ghosts = tracks.compactMap { slot, t -> PanelState? in
            guard let left = t.left, t.leap.isMoving(at: time) else { return nil }
            var p = panel(slot, t, origin, at: time, place: left)
            p.picture = t.picture
            p.opacity = (1 - t.leap.value(at: time)) * t.presence.value(at: time)
            return p
        }
        return ghosts + dressed(all.sorted { a, b in
            // One that is leaving goes behind those that take its place.
            if a.isWanted != b.isWanted { return !a.isWanted }
            return (b.panel.distance, a.panel.slot) < (a.panel.distance, b.panel.slot)
        }.map(\.panel) + inFront, at: time)
    }

    private func presence(of t: Track, at time: TimeInterval) -> Double { t.presence.value(at: time) * t.leap.value(at: time) }

    /// Each monitor of the layout once, whether or not it can be seen yet.
    private func present(at time: TimeInterval) -> [PanelState] {
        let origin = origin(at: time)
        return tracks.filter(\.value.isWanted).map { panel($0.key, $0.value, origin, at: time) }
    }

    /// Where each monitor comes to rest, in degrees of the world: its middle and half its size. The focused one is where it was brought up.
    public var directions: [(yaw: Double, pitch: Double, halfWidth: Double, halfHeight: Double)] {
        layout.placements.map { p in
            guard p.slot == focusedSlot, let t = tracks[p.slot] else { let high = p.heightInView; return (Angles.wrap(p.yaw + origin.yaw), p.pitch + origin.pitch + (high.up - high.down) / 2, p.widthInView / 2, (high.up + high.down) / 2) }
            let q = Angles.yawPitch(of: t.focusTo), high = optics.fillingWidth(distance: 1, curve: p.curve) / Slots.aspect / 2
            let edge = Curve.place(high * t.to.aspect, distance: 1, curve: p.curve)
            return (q.yaw, q.pitch, atan2(edge.aside, edge.ahead) * 180 / .pi, atan(high) * 180 / .pi)
        }
    }

    /// One monitor filling the view, fixed to the head: for when the glasses' own chip holds the picture.
    public func steadyPanel(_ slot: Int, at time: TimeInterval = 0) -> [PanelState] {
        guard let p = layout.placements.first(where: { $0.slot == slot }) else { return [] }
        return held([PanelState(slot: slot, orientation: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), distance: 1, width: optics.fillingWidth(distance: 1), brightness: 1, aspect: tracks[slot]?.place(at: time).aspect ?? p.shape.aspect)], at: time)
    }

    /// The same for the glasses' ultrawide picture.
    public func widePanels(_ slots: [Int], canvas: Optics, at time: TimeInterval) -> [PanelState] {
        held(Self.widePanels(slots, canvas: canvas, shape: layout.placements.first { $0.slot == slots.first }?.shape ?? .normal), at: time)
    }

    private func held(_ panels: [PanelState], at time: TimeInterval) -> [PanelState] {
        dressed(panels.map { var p = $0; p.opacity = tracks[p.slot].map { presence(of: $0, at: time) } ?? 0; return p }, at: time)
    }

    /// The two monitors to show on the glasses' ultrawide picture: `slot` and its closest neighbour, left one first.
    /// Those already shown stay when `slot` is one of them, so that work between two monitors moves nothing.
    public func pair(with slot: Int, shown: [Int] = []) -> [Int] {
        let placed = layout.placements
        guard let p = placed.first(where: { $0.slot == slot }) else { return [] }
        // An ultrawide monitor fills that picture by itself.
        if p.shape == .ultrawide { return [slot] }
        let all = placed.filter { $0.shape == .normal }
        if shown.count == min(2, all.count), shown.contains(slot), shown.allSatisfy({ s in all.contains { $0.slot == s } }) { return shown }
        // Beside before above, and of two equally close the one nearer the middle.
        func cost(_ q: Placement) -> Double { abs(q.yaw - p.yaw) + 3 * abs(q.pitch - p.pitch) + abs(q.yaw) / 1000 }
        let other = all.filter { $0.slot != slot }.min { cost($0) < cost($1) }
        return ([p] + (other.map { [$0] } ?? [])).sorted { ($0.yaw, $0.slot) < ($1.yaw, $1.slot) }.map(\.slot)
    }

    /// Those monitors side by side, as large as the picture allows: 90% on 3840 × 1080. For when the chip holds it.
    public static func widePanels(_ slots: [Int], canvas: Optics, shape: Shape = .normal) -> [PanelState] {
        let perPixel = 1 / canvas.focal.x, gap = 24.0
        let wide = shape == .ultrawide ? min(Double(canvas.pixelsHigh) * shape.aspect, Double(canvas.pixelsWide)) : min(Double(canvas.pixelsHigh) * Slots.aspect, (Double(canvas.pixelsWide) - gap) / 2)
        return slots.enumerated().map { i, slot in
            var p = PanelState(slot: slot, orientation: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), distance: 1, width: wide * perPixel, brightness: 1, aspect: shape.aspect)
            p.aside = (Double(i) - Double(slots.count - 1) / 2) * (wide + gap) * perPixel
            return p
        }
    }

    /// The monitor under the centre of view.
    public func gazedSlot(head: simd_quatd, at time: TimeInterval) -> Int? {
        let ray = head.act(SIMD3(0, 0, -1))
        // The focused one covers the others.
        for panel in present(at: time).sorted(by: { ($0.slot == focusedSlot ? 0 : 1, $0.distance) < ($1.slot == focusedSlot ? 0 : 1, $1.distance) }) {
            if panel.hit(ray) != nil { return panel.slot }
        }
        return nil
    }

    /// What capture should prepare for: a monitor the head is about to reach already counts as visible.
    /// `standby` widens the view for a still head too, in tangents: 0.06 keeps the direct neighbours at full rate
    /// all the time, the only way to have them fresh in a fast glance from rest. See docs/status.md for the price.
    public func visibility(head: simd_quatd, forecast: [HeadForecast.Pose], at time: TimeInterval, standby: Double = 0) -> [Int: Visibility] {
        var result = Dictionary(uniqueKeysWithValues: present(at: time).map { ($0.slot, Self.visibility(of: $0, head: head, optics: optics, margin: standby)) })
        for pose in forecast {
            for panel in present(at: time + pose.ahead) where result[panel.slot] != .visible {
                if Self.visibility(of: panel, head: pose.head, optics: optics) == .visible { result[panel.slot] = .visible }
            }
        }
        return result
    }

    /// Conservative: it may call a hidden monitor visible, never the reverse.
    public static func visibility(of panel: PanelState, head: simd_quatd, optics: Optics, margin: Double = 0) -> Visibility {
        let toHead = head.inverse
        let half = optics.halfTangents
        let corners = panel.outline.map { toHead.act($0) }
        if corners.allSatisfy({ $0.z >= -1e-6 }) { return .hidden }
        // A corner beside or behind the wearer has no useful projection: fall back to angles.
        if corners.contains(where: { $0.z > -0.05 }) {
            let centre = simd_normalize(toHead.act(panel.orientation.act(SIMD3(0, 0, -1))))
            let angle = acos(max(-1, min(1, -centre.z)))
            let reach = panel.isCurved || panel.isLeaning ? corners.map { acos(max(-1, min(1, simd_dot(simd_normalize($0), centre)))) }.max()!
                : atan((panel.width * panel.width + panel.height * panel.height).squareRoot() / 2 / panel.distance)
            let view = atan(simd_length(half))
            return angle < reach + view ? .visible : (angle < reach + view + 0.35 ? .near : .hidden)
        }
        let xs = corners.map { $0.x / -$0.z }, ys = corners.map { $0.y / -$0.z }
        func overlaps(_ margin: Double) -> Bool {
            xs.max()! > -half.x - margin && xs.min()! < half.x + margin &&
                ys.max()! > -half.y - margin && ys.min()! < half.y + margin
        }
        return overlaps(margin) ? .visible : (overlaps(0.25) ? .near : .hidden)
    }
}
