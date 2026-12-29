import HorizonCore
import SwiftUI

/// The space around the wearer, unrolled: left to right is turning the head, up is looking up.
/// Monitors are drawn as large as they look, dragged into place and pulled by a corner to the size they should have.
struct SkyMap: View {
    let layout: MonitorLayout
    /// Nil for all of them, which a click on the empty sky chooses.
    @Binding var selected: Int?
    /// Head direction in degrees.
    var head: (yaw: Double, pitch: Double)
    var optics: Optics
    var isLive: Bool
    var isDimmed = false
    /// Every change while the hand is down, then once when it lets go.
    var onChange: (MonitorLayout) -> Void
    var onCommit: (String) -> Void
    var onAdd: () -> Void
    var onRemove: (Int) -> Void

    /// How far down the map the horizon lies. The sky behind is drawn to match.
    static let horizon: CGFloat = 0.62

    private struct Space: Equatable {
        var scale: Double, size: CGSize
        func point(_ yaw: Double, _ pitch: Double) -> CGPoint { CGPoint(x: size.width / 2 + yaw * scale, y: size.height * SkyMap.horizon - pitch * scale) }
    }
    /// What was there when the hand went down. The scale stays too, or the map would shrink away under the pointer.
    private struct Hold { var layout: MonitorLayout, start: Placement, space: Space, now: MonitorLayout }

    @State private var hold: Hold?
    @State private var guides: [SnapGuide] = []
    @State private var over: Int?
    @FocusState private var focused: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func space(_ size: CGSize) -> Space {
        if let hold { return hold.space }
        let all = layout.placements + [layout.next].compactMap { $0 }
        // Fits every monitor and the place for one more, and never less than a comfortable turn of the head.
        let side = max(70, all.map { abs($0.yaw) + $0.widthInView / 2 }.max() ?? 0) + 5
        let up = max(28, all.map { $0.pitch + $0.heightInView.up }.max() ?? 0) + 5, down = max(16, all.map { $0.heightInView.down - $0.pitch }.max() ?? 0) + 4
        return Space(scale: min(size.width / 2 / side, size.height * Self.horizon / up, size.height * (1 - Self.horizon) / down), size: size)
    }

    var body: some View {
        GeometryReader { g in
            let s = space(g.size)
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(.rect).onTapGesture { selected = nil; focused = nil }.accessibilityHidden(true)
                if hold == nil, let p = layout.next { empty(p, s) }
                ForEach(layout.placements) { p in monitor(p, s) }
                ForEach(guides, id: \.self) { guide($0, s) }
                view(s)
            }
            .frame(width: g.size.width, height: g.size.height)
            .opacity(isDimmed ? 0.6 : 1)
            .clipped()
            .contentShape(.rect)
            .animation(reduceMotion || hold != nil ? nil : .settle, value: layout)
        }
        // One monitor at a time is chosen, and that is the one the keys move.
        .defaultFocus($focused, selected)
        .onChange(of: focused) { _, slot in if let slot { selected = slot } }
        .onChange(of: selected) { _, slot in if focused != nil { focused = slot } }
        .accessibilityElement(children: .contain).accessibilityLabel("Your monitors around you")
    }

    /// What the glasses can show at once. Being honest about this is the point of the map.
    private func view(_ s: Space) -> some View {
        RoundedRectangle(cornerRadius: 9)
            .strokeBorder((isLive ? Dusk.text.opacity(0.9) : Dusk.light.opacity(0.45)), style: StrokeStyle(lineWidth: isLive ? 1.5 : 1, dash: isLive ? [] : [4, 5]))
            .frame(width: optics.horizontalFOVDegrees * s.scale + 4, height: optics.verticalFOVDegrees * s.scale + 4)
            .position(s.point(head.yaw, head.pitch))
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    /// Where one more monitor would go.
    private func empty(_ p: Placement, _ s: Space) -> some View {
        let w = p.widthInView * s.scale, h = p.apparentHeightDegrees * s.scale
        return Button(action: onAdd) {
            VStack(spacing: 7) {
                Image(systemName: "plus").font(.system(size: 17, weight: .semibold)).foregroundStyle(Dusk.ink).frame(width: 34, height: 34).background(Dusk.light, in: .circle)
                if h > 70 { Text("Add monitor").font(.heading).lineLimit(1).minimumScaleFactor(0.8) }
            }
            .foregroundStyle(Dusk.text)
            .frame(width: w, height: h)
            .background(Dusk.pane.opacity(over == p.slot ? 0.28 : 0.12), in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Dusk.soft.opacity(0.65), style: StrokeStyle(lineWidth: 1.2, dash: [4, 5])))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { over = $0 ? p.slot : over == p.slot ? nil : over }
        .help("Hang one more monitor here")
        .accessibilityLabel("Add monitor")
        .position(s.point(p.yaw, p.pitch))
    }

    private func guide(_ g: SnapGuide, _ s: Space) -> some View {
        Group {
            switch g {
            case .yaw(let v): Rectangle().frame(width: 1, height: s.size.height).position(x: s.point(v, 0).x, y: s.size.height / 2)
            case .pitch(let v): Rectangle().frame(width: s.size.width, height: 1).position(x: s.size.width / 2, y: s.point(0, v).y)
            }
        }
        .foregroundStyle(Dusk.light.opacity(0.7)).allowsHitTesting(false).accessibilityHidden(true)
    }

    // MARK: One monitor

    private func monitor(_ p: Placement, _ s: Space) -> some View {
        let high = p.heightInView, w = p.widthInView * s.scale, h = (high.up + high.down) * s.scale
        let isSelected = selected == nil || p.slot == selected, isHeld = hold?.start.slot == p.slot
        // Being looked at right now.
        let isSeen = isLive && abs(p.yaw - head.yaw) < p.widthInView / 2 && head.pitch < p.pitch + high.up && head.pitch > p.pitch - high.down
        return ZStack {
            let shape = MonitorShape(curve: p.curve, lean: p.lean, radius: min(8, h / 6))
            shape.fill(Dusk.shelf.opacity(0.75))
            shape.fill(LinearGradient(colors: [Dusk.pane.opacity(isSelected ? 0.85 : 0.50), Dusk.pane.opacity(isSelected ? 0.50 : 0.26)], startPoint: .top, endPoint: .bottom))
            shape.strokeBorder(isSelected ? Dusk.light : Dusk.soft.opacity(over == p.slot ? 0.8 : 0.4), lineWidth: focused == p.slot ? 3 : isSelected ? 2 : 1)
            Text("\(p.slot + 1)").font(.system(size: max(13, min(h * 0.32, 54)), weight: .light)).foregroundStyle(isSelected ? Dusk.text : Dusk.soft)
        }
        .frame(width: w, height: h)
        .shadow(color: isSeen ? Dusk.light.opacity(0.45) : .black.opacity(isHeld ? 0.5 : 0.25), radius: isSeen ? 16 : isHeld ? 18 : 8, y: isSeen ? 0 : isHeld ? 8 : 3)
        .contentShape(.rect)
        .pointerStyle(isHeld ? .grabActive : .grabIdle)
        .gesture(move(p, s))
        .simultaneousGesture(TapGesture().onEnded { selected = p.slot; focused = p.slot })
        .focusable().focused($focused, equals: p.slot).focusEffectDisabled()
        .onMoveCommand { d in
            var q = p
            switch d {
            case .left: q.yaw -= 1
            case .right: q.yaw += 1
            case .up: q.pitch += 1
            case .down: q.pitch -= 1
            @unknown default: break
            }
            change(q, "Move monitor")
        }
        .onDeleteCommand {
            onRemove(p.slot)
            // The keys stay with the map: focus is lost with the monitor that had it.
            DispatchQueue.main.async { focused = selected }
        }
        .accessibilityElement()
        .accessibilityLabel("Monitor \(p.slot + 1)").accessibilityValue(place(p))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { selected = p.slot }
        .accessibilityAdjustableAction { change(p.sized(p.size + ($0 == .increment ? 3 : -3)), "Resize monitor") }
        .accessibilityAction(named: "Remove") { onRemove(p.slot) }
        .overlay { if p.slot == selected || over == p.slot { corners(p, s) } }
        .overlay(alignment: .topTrailing) {
            if layout.placements.count > 1, p.slot == selected || over == p.slot, hold == nil { cross(p).padding(h < 90 ? 3 : 8) }
        }
        .onHover { over = $0 ? p.slot : over == p.slot ? nil : over }
        .position(s.point(p.yaw, p.pitch + (high.up - high.down) / 2))
        .zIndex(isHeld ? 2 : p.slot == selected ? 1 : 0)
    }

    private func place(_ p: Placement) -> String {
        let across = abs(p.yaw) < 1 ? "straight ahead" : "\(Int(abs(p.yaw).rounded()))° to the \(p.yaw < 0 ? "left" : "right")"
        let place = abs(p.pitch) < 1 ? across : "\(across), \(Int(abs(p.pitch).rounded()))° \(p.pitch < 0 ? "down" : "up")"
        let curved = p.curve < 0.005 ? "" : ", curved \(Int((p.curve * 100).rounded())) percent"
        return place + curved + (abs(p.lean) < 0.5 ? "" : ", leaning \(Int(abs(p.lean).rounded()))° \(p.lean < 0 ? "towards you" : "back")")
    }

    private func cross(_ p: Placement) -> some View {
        Button { onRemove(p.slot) } label: {
            Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Dusk.text).frame(width: 22, height: 22)
                .background(Dusk.zenith.opacity(0.85), in: .circle).overlay(Circle().strokeBorder(Dusk.line)).contentShape(.circle)
        }
        .buttonStyle(.plain).pointerStyle(.default).help("Remove this monitor").accessibilityLabel("Remove monitor \(p.slot + 1)")
    }

    private func change(_ p: Placement, _ name: String) {
        guard let i = layout.placements.firstIndex(where: { $0.slot == p.slot }) else { return }
        var l = layout
        l.placements[i] = p.clamped()
        onChange(l.makingRoom(for: p.slot))
        onCommit(name)
    }

    private func move(_ p: Placement, _ s: Space) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global).onChanged { d in
            if hold == nil { hold = Hold(layout: layout, start: p, space: s, now: layout); selected = p.slot; focused = p.slot }
            guard let hold, let i = hold.layout.placements.firstIndex(where: { $0.slot == p.slot }) else { return }
            var q = hold.start
            q.yaw += d.translation.width / hold.space.scale
            q.pitch -= d.translation.height / hold.space.scale
            // Command places it freely, as in other apps.
            let free = NSEvent.modifierFlags.contains(.command)
            let snapped = free ? (q, []) : hold.layout.snapped(q.clamped(), reach: 7 / hold.space.scale)
            guides = snapped.1
            var l = hold.layout
            l.placements[i] = snapped.0.clamped()
            self.hold?.now = l
            onChange(l)
        }.onEnded { _ in
            guard let held = hold else { return }
            hold = nil
            guides = []
            onChange(held.now.dropped(p.slot, from: held.start))
            onCommit("Move monitor")
        }
    }

    // MARK: Size

    private func corners(_ p: Placement, _ s: Space) -> some View {
        ZStack {
            corner(p, s, -1, -1, .topLeading)
            corner(p, s, 1, -1, .topTrailing)
            corner(p, s, -1, 1, .bottomLeading)
            corner(p, s, 1, 1, .bottomTrailing)
        }
        .accessibilityHidden(true)
    }

    private func corner(_ p: Placement, _ s: Space, _ x: Double, _ y: Double, _ at: Alignment) -> some View {
        // The far edge is drawn shorter, and its corners are where it ends.
        let inward = (y < 0) == (p.lean > 0) ? MonitorShape.taper(p.lean) * p.widthInView * s.scale : 0
        return RoundedRectangle(cornerRadius: 3).fill(Dusk.light).frame(width: 9, height: 9)
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Dusk.zenith, lineWidth: 1))
            .frame(width: 22, height: 22).contentShape(.rect)
            .pointerStyle(.frameResize(position: x < 0 ? (y < 0 ? .topLeading : .bottomLeading) : (y < 0 ? .topTrailing : .bottomTrailing)))
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { d in
                if hold == nil { hold = Hold(layout: layout, start: p, space: s, now: layout); selected = p.slot; focused = p.slot }
                guard let hold, let i = hold.layout.placements.firstIndex(where: { $0.slot == p.slot }) else { return }
                // Along the diagonal, from the centre, which stays where it is.
                let high = hold.start.heightInView, w = hold.start.widthInView * hold.space.scale / 2 - inward, h = (y < 0 ? high.up : high.down) * hold.space.scale
                let further = (d.translation.width * x * w + d.translation.height * y * h) / (w * w + h * h)
                var l = hold.layout
                l.placements[i] = hold.start.resized(hold.start.size * (1 + further), among: hold.layout, reach: 5 / hold.space.scale)
                onChange(l.makingRoom(for: p.slot))
            }.onEnded { _ in
                hold = nil
                onCommit("Resize monitor")
            })
            .offset(x: x * (11 - inward), y: y * 11)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: at)
    }
}

/// A monitor as pictures of it show it: bent, its upper and lower edges sink towards the middle, as on a curved screen seen from the front.
/// Only a sign. In the glasses a fully bent one looks as high at its sides as in the middle. Leaning, its far edge is shorter, a little more than it looks.
struct MonitorShape: InsettableShape {
    var curve: Double
    var lean = 0.0
    var radius: CGFloat
    var inset: CGFloat = 0
    /// How much shorter the far edge is at each end, in parts of the width.
    static func taper(_ lean: Double) -> Double { 0.12 * abs(lean) / Lean.range.upperBound }
    var animatableData: AnimatablePair<Double, Double> { get { .init(curve, lean) } set { (curve, lean) = (newValue.first, newValue.second) } }
    func inset(by amount: CGFloat) -> MonitorShape { var s = self; s.inset += amount; return s }
    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset), corner = max(0, min(radius - inset, r.height / 2, r.width / 2))
        if abs(lean) > 0.25 { return leaning(r, corner, 2 * CGFloat(curve) * min(rect.height * 0.10, 14)) }
        guard curve > 0.005 else { return Path(roundedRect: r, cornerRadius: corner) }
        // A control point sinks twice as far as the line.
        let sink = 2 * CGFloat(curve) * min(rect.height * 0.10, 14)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY + corner))
        p.addQuadCurve(to: CGPoint(x: r.minX + corner, y: r.minY + sink * corner / r.width), control: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - corner, y: r.minY + sink * corner / r.width), control: CGPoint(x: r.midX, y: r.minY + sink))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + corner), control: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - corner))
        p.addQuadCurve(to: CGPoint(x: r.maxX - corner, y: r.maxY - sink * corner / r.width), control: CGPoint(x: r.maxX, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX + corner, y: r.maxY - sink * corner / r.width), control: CGPoint(x: r.midX, y: r.maxY - sink))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - corner), control: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
    /// The four corners, rounded, joined by lines that sink by half of `sink` in the middle of the upper and lower edge.
    private func leaning(_ r: CGRect, _ corner: CGFloat, _ sink: CGFloat) -> Path {
        let short = r.width * Self.taper(lean), top = lean > 0 ? short : 0, bottom = lean > 0 ? 0 : short
        let at = [CGPoint(x: r.minX + top, y: r.minY), CGPoint(x: r.maxX - top, y: r.minY), CGPoint(x: r.maxX - bottom, y: r.maxY), CGPoint(x: r.minX + bottom, y: r.maxY)]
        // Which way each edge leaves its corner, a curved one towards its control point.
        let level = [CGPoint(x: r.midX, y: r.minY + sink), CGPoint(x: r.midX, y: r.maxY - sink)]
        func step(_ a: CGPoint, _ b: CGPoint) -> CGPoint { let d = max(hypot(b.x - a.x, b.y - a.y), 0.001); return CGPoint(x: a.x + (b.x - a.x) / d * corner, y: a.y + (b.y - a.y) / d * corner) }
        var p = Path()
        p.move(to: step(at[0], level[0]))
        p.addQuadCurve(to: step(at[1], level[0]), control: level[0])
        p.addQuadCurve(to: step(at[1], at[2]), control: at[1])
        p.addLine(to: step(at[2], at[1]))
        p.addQuadCurve(to: step(at[2], level[1]), control: at[2])
        p.addQuadCurve(to: step(at[3], level[1]), control: level[1])
        p.addQuadCurve(to: step(at[3], at[0]), control: at[3])
        p.addLine(to: step(at[0], at[3]))
        p.addQuadCurve(to: step(at[0], level[0]), control: at[0])
        p.closeSubpath()
        return p
    }
}

extension Placement {
    /// Caught gently at the size that fits the view and at the size of another monitor.
    func resized(_ degrees: Double, among l: MonitorLayout, reach: Double) -> Placement {
        let others = l.placements.filter { $0.slot != slot }.map(\.size) + [Self.fittingSize(curve: curve, lean: lean)]
        return sized(others.filter { abs($0 - degrees) < reach }.min { abs($0 - degrees) < abs($1 - degrees) } ?? degrees)
    }
}

/// The map as the main window and the menu bar panel show it. Follows the head at a gentle rate, and only while there is a head to follow and someone to see it.
struct LiveMap: View {
    let model: AppModel
    var isDimmed: Bool
    var isHidden = false
    var body: some View {
        let live = model.look.isShown
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: !live || isHidden)) { _ in
            let scene = model.session.scene
            SkyMap(layout: model.shown, selected: Binding(get: { model.selected }, set: { model.choose($0) }), head: scene.headInLayout(at: CACurrentMediaTime()), optics: scene.optics, isLive: live, isDimmed: isDimmed,
                   onChange: { model.update($0) }, onCommit: { model.commit($0) }, onAdd: { model.addMonitor() }, onRemove: { model.removeMonitor($0) })
        }
    }
}
