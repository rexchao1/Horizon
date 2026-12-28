import HorizonCore
import SwiftUI

/// The space around the wearer, unrolled: left to right is turning the head, up is looking up.
/// Monitors are drawn at their true apparent size and dragged into place.
struct SkyMap: View {
    let layout: MonitorLayout
    @Binding var selected: Int
    /// Head direction in degrees, or nil when nothing is moving it.
    var head: (yaw: Double, pitch: Double)
    var optics: Optics
    var isLive: Bool
    var onMove: (Placement) -> Void
    var onCommit: () -> Void
    var onAdd: () -> Void

    static let horizon: CGFloat = 0.66
    @State private var dragStart: Placement?

    /// Fits every monitor, and never less than a comfortable turn of the head.
    private var reach: Double {
        max(82, ((layout.placements + [layout.next].compactMap { $0 }).map { abs($0.yaw) + $0.apparentWidthDegrees / 2 }.max() ?? 0) + 8)
    }

    var body: some View {
        GeometryReader { g in
            let scale = g.size.width / (reach * 2)
            ZStack(alignment: .topLeading) {
                view(scale, g.size)
                if let p = layout.next { empty(p, scale, g.size) }
                ForEach(layout.placements) { p in monitor(p, scale, g.size) }
            }
            .frame(width: g.size.width, height: g.size.height)
            .clipped()
        }
    }

    private func point(_ yaw: Double, _ pitch: Double, _ scale: Double, _ size: CGSize) -> CGPoint {
        CGPoint(x: size.width / 2 + yaw * scale, y: size.height * Self.horizon - pitch * scale)
    }

    /// What the glasses can show at once. Being honest about this is the point of the map.
    private func view(_ scale: Double, _ size: CGSize) -> some View {
        RoundedRectangle(cornerRadius: 10)
            .strokeBorder(Dusk.light.opacity(isLive ? 0.9 : 0.45), style: StrokeStyle(lineWidth: 1, dash: isLive ? [] : [4, 5]))
            .frame(width: optics.horizontalFOVDegrees * scale, height: optics.verticalFOVDegrees * scale)
            .position(point(head.yaw, head.pitch, scale, size))
            .allowsHitTesting(false)
            .accessibilityLabel("What the glasses show at once")
    }

    /// Where one more monitor would go.
    private func empty(_ p: Placement, _ scale: Double, _ size: CGSize) -> some View {
        let w = p.apparentWidthDegrees * scale, h = atan(p.width / Slots.aspect / 2 / p.distance) * 360 / .pi * scale
        return Button(action: onAdd) {
            VStack(spacing: 6) {
                Image(systemName: "plus").font(.system(size: 22, weight: .light))
                Text("Add monitor").font(.system(size: 12))
            }
            .foregroundStyle(Dusk.soft)
            .frame(width: w, height: h)
            .background(Dusk.pane.opacity(0.10), in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Dusk.soft.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [3, 4])))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .position(point(p.yaw, p.pitch, scale, size))
    }

    private func monitor(_ p: Placement, _ scale: Double, _ size: CGSize) -> some View {
        let w = p.apparentWidthDegrees * scale, h = atan(p.width / Slots.aspect / 2 / p.distance) * 360 / .pi * scale
        let isSelected = p.slot == selected
        return RoundedRectangle(cornerRadius: 7)
            .fill(LinearGradient(colors: [Dusk.pane.opacity(isSelected ? 0.62 : 0.36), Dusk.pane.opacity(isSelected ? 0.42 : 0.20)], startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(isSelected ? Dusk.light : Dusk.soft.opacity(0.35), lineWidth: isSelected ? 1.5 : 1))
            .overlay {
                Text("\(p.slot + 1)").font(.system(size: max(16, h * 0.34), weight: .light)).foregroundStyle(isSelected ? Dusk.text : Dusk.soft)
            }
            .frame(width: w, height: h)
            .contentShape(.rect)
            .position(point(p.yaw, p.pitch, scale, size))
            .gesture(DragGesture(minimumDistance: 1).onChanged { d in
                if dragStart == nil { dragStart = p; selected = p.slot }
                guard var q = dragStart else { return }
                q.yaw += d.translation.width / scale
                q.pitch -= d.translation.height / scale
                // Level with the horizon is where most monitors want to be.
                if abs(q.pitch) < 1.5 { q.pitch = 0 }
                onMove(q.clamped())
            }.onEnded { _ in dragStart = nil; onCommit() })
            .simultaneousGesture(TapGesture().onEnded { selected = p.slot })
            .accessibilityElement()
            .accessibilityLabel("Monitor \(p.slot + 1), \(Int(p.yaw))° across, \(Int(p.pitch))° up")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { selected = p.slot }
    }
}
