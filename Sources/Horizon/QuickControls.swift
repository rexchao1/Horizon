import HorizonCore
import HorizonRender
import SwiftUI

/// What is changed now and then while wearing the glasses, for the monitor that is chosen or for all of them. The bar, the menu bar panel and
/// the main window all use these.
enum QuickControl: String, CaseIterable, Identifiable {
    case recenter, tidy, transparency, size, height, curve, lean
    var id: String { rawValue }
    var title: String {
        switch self {
        case .recenter: "Recenter"
        case .tidy: "Tidy up"
        case .transparency: "Transparency"
        case .size: "Size"
        case .height: "Height"
        case .curve: "Curve"
        case .lean: "Lean"
        }
    }
    var symbol: String {
        switch self {
        case .recenter: "scope"
        case .tidy: "align.vertical.center"
        case .transparency: "circle.lefthalf.filled"
        case .size: "arrow.up.left.and.arrow.down.right"
        case .height: "arrow.up.and.down"
        case .curve: "pano"
        case .lean: "perspective"
        }
    }
    var help: String {
        switch self {
        case .recenter: "Brings the monitors to where you look"
        case .tidy: "Hangs everything straight, evenly spaced and around you. What is beside or above what stays so."
        case .transparency: "How much of the room shows through all monitors"
        case .size: "How large it looks. At the mark it just fits in your view, where text is sharpest."
        case .height: "How high it hangs"
        case .curve: "Bends it around you. From the mark on, letters at the edges look as wide as in the middle."
        case .lean: "Tips its top away from you or towards you, like a laptop's screen. At the mark it faces you."
        }
    }
    /// Opens a slider. The others act at once.
    var hasValue: Bool { self != .recenter && self != .tidy }
    /// Works on the picture itself. The rest is about where monitors hang, which nobody can change while the glasses hold the picture.
    var worksWhenHeld: Bool { self == .transparency }
    var undoName: String { switch self { case .size: "Resize monitor"; case .height: "Move monitor"; default: "Change \(title.lowercased())" } }

    var range: ClosedRange<Double> {
        switch self {
        case .transparency: 0...Comfort.clearest
        case .size: Placement.sizes
        case .height: -40...40
        case .lean: Lean.range
        default: 0...1
        }
    }
    var step: Double { switch self { case .size: 2; case .height, .lean: 1; default: 0.05 } }
}

extension AppModel {
    /// Of several: the size of the largest, and else what they have on average.
    func value(_ c: QuickControl) -> Double {
        let p = chosen
        guard !p.isEmpty else { return 0 }
        switch c {
        case .transparency: return transparency
        case .curve: return p.map(\.curve).reduce(0, +) / Double(p.count)
        case .lean: return p.map(\.lean).reduce(0, +) / Double(p.count)
        case .size: return p.map(\.size).max()!
        case .height: return p.map(\.pitch).reduce(0, +) / Double(p.count)
        case .recenter, .tidy: return 0
        }
    }

    func words(_ c: QuickControl) -> String {
        let v = value(c), p = chosen
        func differ(_ by: (Placement) -> Double, _ most: Double) -> Bool { p.map(by).max() ?? 0 > (p.map(by).min() ?? 0) + most }
        switch c {
        case .transparency: return v < 0.005 ? "None" : "\(Int((v * 100).rounded()))%"
        case .curve: return differ(\.curve, 0.005) ? "Mixed" : v < 0.005 ? "Flat" : v > 0.995 ? "Full" : "\(Int((v * 100).rounded()))%"
        case .lean: return differ(\.lean, 0.5) ? "Mixed" : abs(v) < 0.5 ? "Faces you" : "\(Int(abs(v).rounded()))° \(v < 0 ? "forward" : "back")"
        // Against the view, flat: else bending one would seem to change its size.
        case .size: return "\(differ(\.size, 0.2) ? "Up to " : "")\(Int((v / Placement.fittingSize(curve: 0) * 100).rounded()))%"
        case .height: return abs(v) < 0.5 ? "Level" : "\(Int(abs(v).rounded()))° \(v < 0 ? "down" : "up")"
        case .recenter, .tidy: return ""
        }
    }

    func mark(_ c: QuickControl) -> Double? {
        let largest = chosen.max { $0.size < $1.size }
        switch c {
        case .size: return Placement.fittingSize(curve: largest?.curve ?? 0, lean: largest?.lean ?? 0)
        case .height, .lean: return 0
        case .curve: return chosen.map(\.suggestedCurve).max()
        default: return nil
        }
    }

    /// While the hand is on a slider. `settle` ends it.
    func set(_ c: QuickControl, to v: Double) {
        switch c {
        case .transparency: setTransparency(v)
        case .curve: setCurve(v, selected)
        case .lean: setLean(v, selected)
        case .size: if let slot = selected { adjust(slot) { $0 = $0.sized(v) } } else { adjustAll { $0.zoomed(to: v) } }
        case .height:
            if let slot = selected { adjust(slot) { $0.pitch = v } } else {
                adjustAll { l in
                    var copy = l
                    let by = v - l.placements.map(\.pitch).reduce(0, +) / Double(l.placements.count)
                    for i in l.placements.indices { copy.placements[i].pitch += by }
                    return copy
                }
            }
        case .recenter, .tidy: break
        }
    }

    func settle(_ c: QuickControl) { if c == .transparency { commitPicture(c.undoName) } else { commit(c.undoName) } }

    func press(_ c: QuickControl) {
        switch c {
        case .recenter: run(.recenter)
        case .tidy: tidyUp()
        default: break
        }
    }
}

extension AppModel.Tidying {
    var title: String { self == .done ? "Tidied" : "All tidy" }
}

/// The slider for one of them. Off while the glasses hold the picture, if it could then change nothing.
struct QuickSlider: View {
    let model: AppModel
    let control: QuickControl
    var body: some View {
        let words = model.words(control)
        DuskSlider(name: control.title, value: model.value(control), range: control.range, step: control.step, mark: model.mark(control),
                   spoken: control == .size ? "\(words) of what fits in your view" : words) { model.set(control, to: $0) } ended: { model.settle(control) }
            .disabled(model.look.heldBecause != nil && !control.worksWhenHeld)
            .help(control.help)
    }
}

/// A name, its slider and its value on one line, all lines of a group with their sliders at the same place.
struct ControlRow<Control: View>: View {
    static var nameWidth: CGFloat { 88 }
    let name: String, words: String
    @ViewBuilder var control: Control
    var body: some View {
        HStack(spacing: 10) {
            Text(name).font(.label).lineLimit(1).frame(width: Self.nameWidth, alignment: .leading).accessibilityHidden(true)
            control
            Text(words).font(.detail.monospacedDigit()).foregroundStyle(Dusk.soft).lineLimit(1).fixedSize().frame(width: 68, alignment: .trailing).accessibilityHidden(true)
        }
        .frame(height: 22)
    }
}

/// Which monitor the controls beside it are for, or all of them. The map does the same, but not everyone thinks of clicking the empty sky.
struct MonitorChoice: View {
    let model: AppModel
    var size = CGSize(width: 40, height: 26)
    /// Only for the quick bar: see `QuickBarView.pointer`.
    var pointer: CGPoint?
    var body: some View {
        let all = model.layout.placements
        HStack(spacing: 6) {
            ForEach(all) { p in one("\(p.slot + 1)", model.selected == p.slot || all.count == 1, "Monitor \(p.slot + 1)") { model.choose(p.slot) } }
            if all.count > 1 { one("All", model.selected == nil, "All monitors") { model.choose(nil) }.help("Changes all monitors together") }
        }
        .accessibilityElement(children: .contain).accessibilityLabel("What to change")
    }
    private func one(_ name: String, _ isOn: Bool, _ spoken: String, _ act: @escaping () -> Void) -> some View {
        NumberButton(name: name, isOn: isOn, size: size, pointer: pointer, act: act).accessibilityLabel(spoken)
    }
}

private struct NumberButton: View {
    let name: String
    var isOn: Bool
    var size: CGSize
    var pointer: CGPoint?
    var act: () -> Void
    @State private var place = CGRect.zero
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let isOver = isEnabled && (pointer.map(place.contains) ?? isHovered)
        Button(action: act) {
            Text(name).font(.heading.monospacedDigit()).foregroundStyle(isOn ? Dusk.ink : Dusk.text).frame(width: size.width, height: size.height)
                .background(isOn ? AnyShapeStyle(Dusk.light) : AnyShapeStyle(Dusk.pane.opacity(isOver ? 0.6 : 0.36)), in: .rect(cornerRadius: 8)).contentShape(.rect).opacity(isEnabled ? 1 : 0.8)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("bar")) } action: { place = $0 }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Says in its own place what it did, so that nothing else moves.
struct TidyButton: View {
    let model: AppModel
    var fills = false
    var height: CGFloat = 34
    var body: some View {
        let said = model.tidying
        Button { model.tidyUp() } label: {
            ZStack {
                // As wide as its longest words.
                ForEach(["Tidy up", "Tidied", "All tidy"], id: \.self) { Label($0, systemImage: "checkmark").hidden().accessibilityHidden(true) }
                Label(said?.title ?? QuickControl.tidy.title, systemImage: said == nil ? QuickControl.tidy.symbol : "checkmark").contentTransition(.opacity)
            }
        }
        .buttonStyle(QuietButton(fills: fills, height: height))
        .disabled(model.layout.placements.count < 2 || model.look.heldBecause != nil)
        .help(QuickControl.tidy.help).accessibilityLabel(QuickControl.tidy.title)
    }
}
