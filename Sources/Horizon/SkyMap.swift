import HorizonCore
import SwiftUI

/// The space around the wearer, unrolled: left to right is turning the head, up is looking up.
/// Monitors are drawn as large as they look, dragged into place and pulled by a corner to the size they should have.
struct SkyMap: View {
    let layout: MonitorLayout
    @Binding var selected: Int
    /// Head direction in degrees.
    var head: (yaw: Double, pitch: Double)
    var optics: Optics
    var isLive: Bool
    /// How far the monitors are bent, which makes them reach a little further round.
    var curve = 0.0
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
        let side = max(70, all.map { abs($0.yaw) + $0.apparentWidthDegrees(curve: curve) / 2 }.max() ?? 0) + 5
        let up = max(28, all.map { $0.pitch + $0.apparentHeightDegrees / 2 }.max() ?? 0) + 5, down = max(16, all.map { $0.apparentHeightDegrees / 2 - $0.pitch }.max() ?? 0) + 4
        return Space(scale: min(size.width / 2 / side, size.height * Self.horizon / up, size.height * (1 - Self.horizon) / down), size: size)
    }

    var body: some View {
        GeometryReader { g in
            let s = space(g.size)
            ZStack(alignment: .topLeading) {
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
        let w = p.apparentWidthDegrees(curve: curve) * s.scale, h = p.apparentHeightDegrees * s.scale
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
        let w = p.apparentWidthDegrees(curve: curve) * s.scale, h = p.apparentHeightDegrees * s.scale
        let isSelected = p.slot == selected, isHeld = hold?.start.slot == p.slot
        // Being looked at right now.
        let isSeen = isLive && abs(p.yaw - head.yaw) < p.apparentWidthDegrees(curve: curve) / 2 && abs(p.pitch - head.pitch) < p.apparentHeightDegrees / 2
        return ZStack {
            RoundedRectangle(cornerRadius: 8).fill(Dusk.shelf.opacity(0.75))
            RoundedRectangle(cornerRadius: 8).fill(LinearGradient(colors: [Dusk.pane.opacity(isSelected ? 0.85 : 0.50), Dusk.pane.opacity(isSelected ? 0.50 : 0.26)], startPoint: .top, endPoint: .bottom))
            RoundedRectangle(cornerRadius: 8).strokeBorder(isSelected ? Dusk.light : Dusk.soft.opacity(over == p.slot ? 0.8 : 0.4), lineWidth: focused == p.slot ? 3 : isSelected ? 2 : 1)
            Text("\(p.slot + 1)").font(.system(size: max(16, min(h * 0.32, 54)), weight: .light)).foregroundStyle(isSelected ? Dusk.text : Dusk.soft)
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
        .overlay { if isSelected || over == p.slot { corners(p, s) } }
        .overlay(alignment: .topTrailing) {
            if layout.placements.count > 1, isSelected || over == p.slot, hold == nil { cross(p) }
        }
        .onHover { over = $0 ? p.slot : over == p.slot ? nil : over }
        .position(s.point(p.yaw, p.pitch))
        .zIndex(isHeld ? 2 : isSelected ? 1 : 0)
    }

    private func place(_ p: Placement) -> String {
        let across = abs(p.yaw) < 1 ? "straight ahead" : "\(Int(abs(p.yaw).rounded()))° to the \(p.yaw < 0 ? "left" : "right")"
        return abs(p.pitch) < 1 ? across : "\(across), \(Int(abs(p.pitch).rounded()))° \(p.pitch < 0 ? "down" : "up")"
    }

    private func cross(_ p: Placement) -> some View {
        Button { onRemove(p.slot) } label: {
            Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Dusk.text).frame(width: 22, height: 22)
                .background(Dusk.zenith.opacity(0.85), in: .circle).overlay(Circle().strokeBorder(Dusk.line)).contentShape(.circle)
        }
        .buttonStyle(.plain).padding(8).pointerStyle(.default).help("Remove this monitor").accessibilityLabel("Remove monitor \(p.slot + 1)")
    }

    private func change(_ p: Placement, _ name: String) {
        guard let i = layout.placements.firstIndex(where: { $0.slot == p.slot }) else { return }
        var l = layout
        l.placements[i] = p.clamped()
        onChange(l.makingRoom(for: p.slot, curve: curve))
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
            let snapped = free ? (q, []) : hold.layout.snapped(q.clamped(), reach: 7 / hold.space.scale, curve: curve)
            guides = snapped.1
            var l = hold.layout
            l.placements[i] = snapped.0.clamped()
            self.hold?.now = l
            onChange(l)
        }.onEnded { _ in
            guard let held = hold else { return }
            hold = nil
            guides = []
            onChange(held.now.dropped(p.slot, from: held.start, curve: curve))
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
        RoundedRectangle(cornerRadius: 3).fill(Dusk.light).frame(width: 9, height: 9)
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Dusk.zenith, lineWidth: 1))
            .frame(width: 22, height: 22).contentShape(.rect)
            .pointerStyle(.frameResize(position: x < 0 ? (y < 0 ? .topLeading : .bottomLeading) : (y < 0 ? .topTrailing : .bottomTrailing)))
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { d in
                if hold == nil { hold = Hold(layout: layout, start: p, space: s, now: layout); selected = p.slot; focused = p.slot }
                guard let hold, let i = hold.layout.placements.firstIndex(where: { $0.slot == p.slot }) else { return }
                // Along the diagonal, from the centre, which stays where it is.
                let w = hold.start.apparentWidthDegrees(curve: curve) * hold.space.scale / 2, h = hold.start.apparentHeightDegrees * hold.space.scale / 2
                let further = (d.translation.width * x * w + d.translation.height * y * h) / (w * w + h * h)
                var l = hold.layout
                l.placements[i] = hold.start.resized(hold.start.size * (1 + further), among: hold.layout, reach: 5 / hold.space.scale, curve: curve)
                onChange(l.makingRoom(for: p.slot, curve: curve))
            }.onEnded { _ in
                hold = nil
                onCommit("Resize monitor")
            })
            .offset(x: x * 11, y: y * 11)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: at)
    }
}

extension Placement {
    /// Caught gently at the size that fits the view and at the size of another monitor.
    func resized(_ degrees: Double, among l: MonitorLayout, reach: Double, curve: Double) -> Placement {
        let others = l.placements.filter { $0.slot != slot }.map(\.size) + [Self.fittingSize(curve: curve)]
        return sized(others.filter { abs($0 - degrees) < reach }.min { abs($0 - degrees) < abs($1 - degrees) } ?? degrees)
    }
}
