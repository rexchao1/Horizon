import HorizonCore
import SwiftUI

/// The monitors of a layout as they stand around the wearer, all layouts at the same scale, so a small monitor looks small.
struct LayoutPicture: View {
    let layout: MonitorLayout
    var isSelected: Bool
    var body: some View {
        Canvas { c, size in
            let feet = layout.placements.map { (p: $0, w: $0.widthInView / 2, h: $0.heightInView) }
            let left = feet.map { $0.p.yaw - $0.w }.min() ?? 0, right = feet.map { $0.p.yaw + $0.w }.max() ?? 1
            let top = feet.map { $0.p.pitch + $0.h.up }.max() ?? 1, bottom = feet.map { $0.p.pitch - $0.h.down }.min() ?? 0
            let scale = min(size.width / 134, size.width / (right - left), size.height / (top - bottom))
            for f in feet {
                let x = size.width / 2 + (f.p.yaw - f.w - (left + right) / 2) * scale, y = size.height / 2 - (f.p.pitch + f.h.up - (top + bottom) / 2) * scale
                let r = MonitorShape(curve: f.p.curve, lean: f.p.lean, radius: 2.5).path(in: CGRect(x: x, y: y, width: 2 * f.w * scale, height: (f.h.up + f.h.down) * scale))
                c.fill(r, with: .color(isSelected ? Dusk.light.opacity(0.9) : Dusk.soft.opacity(0.55)))
            }
        }
        .accessibilityHidden(true)
    }
}

/// One click switches, also while running.
struct LayoutTile: View {
    @Bindable var model: AppModel
    let layout: MonitorLayout
    var pictureHeight: CGFloat = 40
    /// The menu bar panel only switches: a question asked there would close it.
    var isFull = true
    @State private var isOver = false
    @State private var isRenaming = false
    @State private var newName = ""

    private var isSelected: Bool { layout.id == model.layout.id }
    private var isBuiltIn: Bool { LayoutStore.isBuiltIn(layout.id) }
    private var isRecommended: Bool { layout.id == MonitorLayout.recommended.id }
    private var count: String { layout.placements.count == 1 ? "1 monitor" : "\(layout.placements.count) monitors" }
    /// While dragging, the picture follows.
    private var shown: MonitorLayout { isSelected ? model.shown : layout.hung() }

    var body: some View {
        Button { model.selectLayout(layout.id) } label: {
            VStack(spacing: 5) {
                LayoutPicture(layout: shown, isSelected: isSelected).frame(height: pictureHeight).padding(.horizontal, 8).padding(.top, 8)
                Text(layout.name).font(.detail.weight(isSelected ? .semibold : .regular)).foregroundStyle(isSelected ? Dusk.text : Dusk.soft)
                    .lineLimit(1).frame(height: 15).padding(.horizontal, 2).padding(.bottom, 7)
            }
            .frame(maxWidth: .infinity)
            .background(Dusk.pane.opacity(isSelected ? 0.42 : isOver ? 0.30 : 0.16), in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isSelected ? Dusk.light : Dusk.line, lineWidth: isSelected ? 1.5 : 1))
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if isFull, !isBuiltIn, isOver || isSelected {
                Menu { menu } label: { Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).foregroundStyle(Dusk.text).frame(width: 22, height: 18).contentShape(.rect) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().padding(3)
                    .accessibilityLabel("Rename or delete \(layout.name)")
            }
        }
        .overlay(alignment: .top) {
            if isRecommended, isFull {
                Text("Recommended").font(.system(size: 11, weight: .semibold)).foregroundStyle(Dusk.ink).padding(.horizontal, 6).frame(height: 16)
                    .background(Dusk.light, in: .capsule).fixedSize().offset(y: -8).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .contextMenu { if isFull, !isBuiltIn { menu } }
        .onHover { isOver = $0 }
        .help(isRecommended ? "\(layout.name), \(count). Recommended to start with." : "\(layout.name), \(count)")
        .accessibilityLabel("\(layout.name), \(count)\(isRecommended ? ", recommended" : "")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .alert("Rename this layout", isPresented: $isRenaming) {
            TextField("Name", text: $newName)
            Button("Rename") { model.renameLayout(layout.id, to: newName) }.disabled(newName.isBlank)
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private var menu: some View {
        Button("Rename…") { newName = layout.name; isRenaming = true }
        Button("Delete", role: .destructive) { model.deleteLayout(layout.id) }
    }
}

/// Always in sight above the map: the built-in layouts, then the user's own, then a place to save this one.
struct LayoutStrip: View {
    @Bindable var model: AppModel
    /// Nil in the menu bar panel, where a question would close it. The tiles are smaller there.
    var onSave: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { g in
            let built = MonitorLayout.gallery.count
            // Narrower while that shows them all, down to where the names still fit. Then it scrolls.
            let all = CGFloat(model.layouts.count + 1), tile = onSave == nil ? 74 : min(94, max(69, (g.size.width - 8 * all - 10) / all))
            HStack(spacing: 8) {
                ScrollViewReader { way in ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.layouts) { l in
                            if l.id == model.layouts.dropFirst(built).first?.id { Rectangle().fill(Dusk.line).frame(width: 1, height: 44).accessibilityHidden(true) }
                            LayoutTile(model: model, layout: l, pictureHeight: onSave == nil ? 26 : 40, isFull: onSave != nil).frame(width: tile).id(l.id)
                        }
                    }
                    .padding(.top, onSave == nil ? 1 : 10).padding(.bottom, onSave == nil ? 1 : 2)
                }
                // Starts at the chosen one and follows it.
                .defaultScrollAnchor(UnitPoint(x: start(tile: tile, built: built, width: g.size.width), y: 0), for: .initialOffset)
                .onChange(of: model.layout.id) { _, id in withAnimation(reduceMotion ? nil : .settle) { way.scrollTo(id, anchor: .center) } }
                }
                .mask {
                    // A soft end says that there is more to scroll to.
                    let isLong = (tile + 8) * all > g.size.width + 8
                    HStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .black.opacity(isLong ? 0.2 : 1)], startPoint: .leading, endPoint: .trailing).frame(width: 14) }
                }
                // As wide as its tiles, so that saving sits right after the last one while there is room.
                .frame(maxWidth: CGFloat(model.layouts.count) * (tile + 8) + (model.layouts.count > built ? 9 : 0) - 8)
                if let onSave { Button(action: onSave) {
                    VStack(spacing: 5) {
                        Image(systemName: "plus").font(.system(size: 16)).frame(height: 40).padding(.top, 8)
                        Text("Save mine").font(.detail).lineLimit(1).frame(height: 15).padding(.bottom, 7)
                    }
                    .foregroundStyle(Dusk.soft).frame(width: tile)
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Dusk.soft.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [3, 4])))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).padding(.top, 8).help("Keep these monitors under a name of your own").accessibilityLabel("Save as a layout of my own") }
                Spacer(minLength: 0)
            }
        }
        .frame(height: onSave == nil ? 64 : 88)
    }

    /// How far along it opens, 0 to 1, for the chosen layout to stand in the middle.
    private func start(tile: CGFloat, built: Int, width: CGFloat) -> CGFloat {
        let i = CGFloat(model.layouts.firstIndex { $0.id == model.layout.id } ?? 0), line: CGFloat = model.layouts.count > built ? 9 : 0
        let view = onSave == nil ? width : width - tile - 8, hidden = CGFloat(model.layouts.count) * (tile + 8) + line - 8 - view
        let middle = i * (tile + 8) + tile / 2 + (i >= CGFloat(built) ? line : 0)
        return hidden > 0 ? min(1, max(0, (middle - view / 2) / hidden)) : 0
    }
}
