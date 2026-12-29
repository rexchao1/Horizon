import HorizonCore
import HorizonGlasses
import SwiftUI

/// Brightness and volume are wanted often, the rest now and then. The menu bar shows only the first kind.
struct GlassesControls: View {
    @Bindable var model: AppModel
    var isShort = false

    var body: some View {
        let look = model.look
        VStack(alignment: .leading, spacing: isShort ? 14 : 18) {
            picture(look)
            space(look)
            if !look.outputs.isEmpty { sound(look) }
            comfort(look)
        }
    }

    /// Nil from glasses that answer means they do not have it, so it is left out. Without an answer it is there, but dimmed.
    private func has(_ s: ControlWire.Setting, _ look: Look) -> Bool { look.settings.isEmpty || look.settings[s] != nil }

    @ViewBuilder private func picture(_ look: Look) -> some View {
        let isOff = look.settings.isEmpty
        VStack(alignment: .leading, spacing: 12) {
            if has(.brightness, look) {
                let v = look.settings[.brightness] ?? 5
                titled("Brightness", isOff ? "" : "\(v + 1) of 10") {
                    DuskSlider(name: "Brightness", value: Double(v), range: 0...9, step: 1, isStepped: true, spoken: "\(v + 1) of 10") { model.panel.set(.brightness, to: Int($0)) }
                }
            }
            if has(.tint, look) {
                titled("Lens tint", "") {
                    DuskChoice(name: "Lens tint", options: [.init(id: 0, name: "Clear"), .init(id: 1, name: "Shade"), .init(id: 2, name: "Theater")], value: look.settings[.tint]) { model.panel.set(.tint, to: $0) }
                }
            }
            if !isShort {
                if has(.colourTemperature, look) {
                    let v = look.settings[.colourTemperature] ?? 4, words = v == 4 ? "Standard" : v < 4 ? "Warmer" : "Cooler"
                    titled("Colour", isOff ? "" : words) {
                        // The glasses count from warm to cool.
                        DuskSlider(name: "Colour", value: Double(v), range: 0...8, step: 1, isStepped: true, mark: 4, spoken: words,
                                   tones: [Color(red: 0.90, green: 0.56, blue: 0.32), Color(red: 0.72, green: 0.70, blue: 0.74), Color(red: 0.38, green: 0.56, blue: 0.92)]) { model.panel.set(.colourTemperature, to: Int($0)) }
                    }
                }
            }
        }
        .disabled(isOff)
        if isOff, !isShort {
            Text(look.glasses == nil ? "Plug in the glasses to change these." : "The glasses do not answer. Turn on Ethernet in their own menu.")
                .font(.detail).foregroundStyle(Dusk.soft).fixedSize(horizontal: false, vertical: true).padding(.top, -8)
        }
    }

    /// What Horizon draws, so it works without the glasses too.
    @ViewBuilder private func space(_ look: Look) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            titled("Transparency", model.words(.transparency, 0)) { QuickSlider(model: model, control: .transparency, slot: 0) }
            titled("Curve", look.heldBecause == nil ? model.words(.curve, 0) : "") { QuickSlider(model: model, control: .curve, slot: 0).disabled(look.heldBecause != nil) }
            if let why = look.heldBecause { Text(why).font(.detail).foregroundStyle(Dusk.soft).fixedSize(horizontal: false, vertical: true).padding(.top, -4) } else if !isShort,
                model.layout.placements.contains(where: { $0.shape == .ultrawide }), model.curve < model.layout.suggestedCurve - 0.04 {
                Button("Curve the ultrawide, \(Int((model.layout.suggestedCurve * 100).rounded()))%") { model.setCurve(model.layout.suggestedCurve); model.settle(.curve) }
                    .buttonStyle(QuietButton(height: 26)).help("Keeps letters at its far edges nearly as wide as in the middle")
            }
        }
    }

    @ViewBuilder private func sound(_ look: Look) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            titled("Sound", look.volume.map { "\(Int(($0 * 100).rounded()))%" } ?? "") {
                if let v = look.volume {
                    DuskSlider(name: "Volume", value: v, range: 0...1, step: 0.05, spoken: "\(Int((v * 100).rounded())) percent") { model.panel.setVolume($0) }
                } else { Text("Set the volume on the device itself.").font(.detail).foregroundStyle(Dusk.soft) }
            }
            if look.outputs.count <= 3 {
                DuskChoice(name: "Sound comes from", options: look.outputs.map { .init(id: $0.id, name: $0.name, symbol: $0.symbol) }, value: look.outputID) { model.panel.setOutput($0) }
            } else {
                Menu {
                    ForEach(look.outputs) { o in Button { model.panel.setOutput(o.id) } label: { Label(o.name, systemImage: o.id == look.outputID ? "checkmark" : o.symbol) } }
                } label: {
                    let now = look.outputs.first { $0.id == look.outputID }
                    HStack(spacing: 8) {
                        Image(systemName: now?.symbol ?? "speaker.wave.2").frame(width: 18)
                        Text(now?.name ?? "Choose an output").lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 11)).foregroundStyle(Dusk.soft)
                    }
                }
                .menuStyle(.button).buttonStyle(QuietButton(fills: true, height: 30)).menuIndicator(.hidden).accessibilityLabel("Sound comes from")
            }
        }
    }

    @ViewBuilder private func comfort(_ look: Look) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: $model.runsCool) { words("Low heat", look.heat ?? "Dimmer and calmer, so the glasses stay cool") }
            if !isShort { Toggle(isOn: $model.clearsWhenLookingAway) { words("Fade when I look down", "So that you can see your Mac") }
                Toggle(isOn: $model.softensWhite) { words("Softer white pages", "Dims bright pages, leaves the rest alone") } }
        }
        .toggleStyle(DuskSwitch())
    }

    private func words(_ name: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.label).foregroundStyle(Dusk.text)
            Text(detail).font(.detail).foregroundStyle(Dusk.soft)
        }
        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
    }

    private func titled(_ name: String, _ value: String, @ViewBuilder _ control: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { Text(name).font(.label).foregroundStyle(Dusk.text); Spacer(); Text(value).font(.detail.monospacedDigit()).foregroundStyle(Dusk.soft) }
                .accessibilityHidden(true)
            control()
        }
    }
}
