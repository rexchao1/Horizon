import HorizonCore
import HorizonRender
import SwiftUI

/// What is changed now and then while wearing the glasses. The bar, the menu bar panel and the main window all use these.
enum QuickControl: String, CaseIterable, Identifiable {
    case recenter, transparency, size, height, curve, fit
    var id: String { rawValue }
    var title: String {
        switch self {
        case .recenter: "Recenter"
        case .transparency: "Transparency"
        case .size: "Size"
        case .height: "Height"
        case .curve: "Curve"
        case .fit: "Fit to view"
        }
    }
    var symbol: String {
        switch self {
        case .recenter: "scope"
        case .transparency: "circle.lefthalf.filled"
        case .size: "arrow.up.left.and.arrow.down.right"
        case .height: "arrow.up.and.down"
        case .curve: "pano"
        case .fit: "viewfinder"
        }
    }
    var help: String {
        switch self {
        case .recenter: "Brings the monitors to where you look"
        case .transparency: "How much of the room shows through all monitors"
        case .size: "How large this monitor looks"
        case .height: "How high this monitor hangs"
        case .curve: "Bends all monitors around you. From the mark on, letters at the edges look as wide as in the middle."
        case .fit: "As large as fits in your view, where text is sharpest"
        }
    }
    /// Opens a slider. The others act at once.
    var hasValue: Bool { self != .recenter && self != .fit }
    /// Works on the picture itself. The rest is about where monitors hang, which nobody can change while the glasses hold the picture.
    var worksWhenHeld: Bool { self == .transparency }
    var undoName: String { switch self { case .size: "Resize monitor"; case .height: "Move monitor"; case .fit: "Fit to view"; default: "Change \(title.lowercased())" } }

    var range: ClosedRange<Double> {
        switch self {
        case .transparency: 0...Comfort.clearest
        case .size: Placement.sizes
        case .height: -40...40
        default: 0...1
        }
    }
    var step: Double { switch self { case .size: 2; case .height: 1; default: 0.05 } }
}

extension AppModel {
    func value(_ c: QuickControl, _ slot: Int) -> Double {
        let p = shown.placements.first { $0.slot == slot }
        switch c {
        case .transparency: return transparency
        case .curve: return curve
        case .size: return p?.size ?? 0
        case .height: return p?.pitch ?? 0
        case .recenter, .fit: return 0
        }
    }

    func words(_ c: QuickControl, _ slot: Int) -> String {
        let v = value(c, slot)
        switch c {
        case .transparency: return v < 0.005 ? "None" : "\(Int((v * 100).rounded()))%"
        case .curve: return v < 0.005 ? "Flat" : v > 0.995 ? "Full" : "\(Int((v * 100).rounded()))%"
        case .size: return "\(Int((v / Placement.fittingSize(curve: curve) * 100).rounded()))%"
        case .height: return abs(v) < 0.5 ? "Level" : "\(Int(abs(v).rounded()))° \(v < 0 ? "down" : "up")"
        case .recenter, .fit: return ""
        }
    }

    func mark(_ c: QuickControl) -> Double? {
        switch c {
        case .size: Placement.fittingSize(curve: curve)
        case .height: 0
        case .curve: layout.suggestedCurve
        default: nil
        }
    }

    /// While the hand is on a slider. `settle` ends it.
    func set(_ c: QuickControl, to v: Double, _ slot: Int) {
        switch c {
        case .transparency: setTransparency(v)
        case .curve: setCurve(v)
        case .size: adjust(slot) { $0 = $0.sized(v) }
        case .height: adjust(slot) { $0.pitch = v }
        case .recenter, .fit: break
        }
    }

    func settle(_ c: QuickControl) {
        switch c {
        case .transparency, .curve: commitPicture(c.undoName)
        default: commit(c.undoName)
        }
    }

    func press(_ c: QuickControl, _ slot: Int) {
        switch c {
        case .recenter: run(.recenter)
        case .fit: adjust(slot) { $0 = $0.sized(Placement.fittingSize(curve: self.curve)) }; settle(.fit)
        default: break
        }
    }
}

/// The slider for one of them.
struct QuickSlider: View {
    let model: AppModel
    let control: QuickControl
    let slot: Int
    var body: some View {
        let words = model.words(control, slot)
        DuskSlider(name: control.title, value: model.value(control, slot), range: control.range, step: control.step, mark: model.mark(control),
                   spoken: control == .size ? "\(words) of what fits in your view" : words) { model.set(control, to: $0, slot) } ended: { model.settle(control) }
            .help(control.help)
    }
}
