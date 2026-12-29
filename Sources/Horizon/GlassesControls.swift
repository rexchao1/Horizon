import HorizonCore
import HorizonGlasses
import SwiftUI

/// Everything about the glasses and the picture as a whole. The menu bar shows only what changes daily.
struct GlassesControls: View {
    @Bindable var model: AppModel

    var body: some View {
        let look = model.look
        VStack(alignment: .leading, spacing: 18) {
            picture(look)
            // What Horizon draws, so it works without the glasses too.
            titled("Transparency", model.words(.transparency)) { QuickSlider(model: model, control: .transparency) }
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
                titled("Brightness", look.brightnessInWords) { BrightnessSlider(model: model) }
            }
            if has(.tint, look) {
                titled("Lens tint", "") {
                    DuskChoice(name: "Lens tint", options: [.init(id: 0, name: "Clear"), .init(id: 1, name: "Shade"), .init(id: 2, name: "Theater")], value: look.settings[.tint]) { model.panel.set(.tint, to: $0) }
                }
            }
            if has(.colourTemperature, look) {
                let v = look.settings[.colourTemperature] ?? 4, words = v == 4 ? "Standard" : v < 4 ? "Warmer" : "Cooler"
                titled("Colour", isOff ? "" : words) {
                    // The glasses count from warm to cool.
                    DuskSlider(name: "Colour", value: Double(v), range: 0...8, step: 1, isStepped: true, mark: 4, spoken: words,
                               tones: [Color(red: 0.90, green: 0.56, blue: 0.32), Color(red: 0.72, green: 0.70, blue: 0.74), Color(red: 0.38, green: 0.56, blue: 0.92)]) { model.panel.set(.colourTemperature, to: Int($0)) }
                }
            }
        }
        .disabled(isOff)
        if isOff {
            Text(look.glasses == nil ? "Plug in the glasses to change these." : "The glasses do not answer. Turn on Ethernet in their own menu.")
                .font(.detail).foregroundStyle(Dusk.soft).fixedSize(horizontal: false, vertical: true).padding(.top, -8)
        }
    }

    @ViewBuilder private func sound(_ look: Look) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            titled("Sound", look.volumeInWords) {
                if look.volume != nil { VolumeSlider(model: model) } else { Text("Set the volume on the device itself.").font(.detail).foregroundStyle(Dusk.soft) }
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
            Toggle(isOn: $model.clearsWhenLookingAway) { words("Fade when I look down", "So that you can see your Mac") }
            Toggle(isOn: $model.softensWhite) { words("Softer white pages", "Dims bright pages, leaves the rest alone") }
            if look.hasAgents { Toggle(isOn: Binding(get: { model.companion.isQuiet }, set: { model.companion.setQuiet($0) })) { words("Quiet", "Holds back notes from your agents") } }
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

/// The two that the menu bar panel shows as well.
struct BrightnessSlider: View {
    let model: AppModel
    var body: some View {
        let now = model.look.settings[.brightness], v = now ?? 5
        DuskSlider(name: "Brightness", value: Double(v), range: 0...9, step: 1, isStepped: true, spoken: "\(v + 1) of 10") { model.panel.set(.brightness, to: Int($0)) }
            .disabled(now == nil).help(now == nil ? "Plug in the glasses to change this" : "How bright the glasses are")
    }
}

struct VolumeSlider: View {
    let model: AppModel
    var body: some View {
        let now = model.look.volume, v = now ?? 0
        DuskSlider(name: "Volume", value: v, range: 0...1, step: 0.05, spoken: "\(Int((v * 100).rounded())) percent") { model.panel.setVolume($0) }
            .disabled(now == nil).help(now == nil ? "Set the volume on the device itself" : "How loud the Mac is")
    }
}

extension Look {
    var brightnessInWords: String { settings[.brightness].map { "\($0 + 1) of 10" } ?? "" }
    var volumeInWords: String { volume.map { "\(Int(($0 * 100).rounded()))%" } ?? "" }
}
