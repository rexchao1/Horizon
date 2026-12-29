import Foundation
import HorizonGlasses
import HorizonSystem
import Observation

/// Everything the user can set on the glasses and about sound, in the units of the interface. Nil means the glasses have not
/// said, so the control is hidden or dimmed. A change shows at once and is corrected by what the glasses then report.
@MainActor @Observable
final class GlassesPanel {
    struct Output: Identifiable, Equatable { var id: String, name: String, symbol: String }

    /// What the user has chosen. While Horizon changes a setting by itself (`automatic`) this stays the user's value, which is put back.
    /// Screen size is in percent of the view, distance in tenths of a metre.
    private(set) var values: [ControlWire.Setting: Int] = [:]
    /// Settings Horizon holds at another value for now, such as the tint while looking away.
    private(set) var automatic: Set<ControlWire.Setting> = []
    private(set) var chipTemperature: Int?
    /// Percent, of the glasses' own speakers. Read only.
    private(set) var speakerVolume: Int?
    private(set) var outputs: [Output] = []
    private(set) var outputID: String?
    /// 0 to 1, of the chosen output. Nil when it has no volume of its own.
    private(set) var volume: Double?
    var isConnected: Bool { !values.isEmpty }
    /// How often the connection was lost. What was borrowed before is then the user's again and has to be asked for anew.
    @ObservationIgnored private(set) var losses = 0

    @ObservationIgnored private weak var control: GlassesControl?
    @ObservationIgnored private var sound: SoundOutput?
    private var limits: [ControlWire.Setting: ClosedRange<Int>] = [:]
    /// The user's newest changes the glasses, or macOS, have not reported back on. Older reports do not move the slider.
    @ObservationIgnored private var waiting: [ControlWire.Setting: Int] = [:]
    @ObservationIgnored private var waitingVolume = 0
    @ObservationIgnored private var waitingOutput = 0

    /// What the slider may offer. For screen size and distance it depends on the glasses and on 2D, 3D or Ultrawide.
    func range(_ s: ControlWire.Setting) -> ClosedRange<Int> { limits[s] ?? s.range }

    func set(_ s: ControlWire.Setting, to value: Int) {
        guard values[s] != nil else { return }
        values[s] = min(max(value, range(s).lowerBound), range(s).upperBound)
        if let control { waiting[s] = control.set(s, to: values[s]!) }
    }

    /// What Horizon wants for now; `giveBack`, or the end of Horizon however it comes, returns the user's own value.
    func borrow(_ s: ControlWire.Setting, _ value: Int) { if values[s] != nil || s == .spaceMode { control?.borrow(s, to: value) } }
    func giveBack(_ s: ControlWire.Setting) { control?.giveBack(s) }

    func setVolume(_ v: Double) {
        guard volume != nil else { return }
        volume = min(max(v, 0), 1)
        if let sound { waitingVolume = sound.setVolume(v) }
    }

    func setOutput(_ id: String) {
        guard outputs.contains(where: { $0.id == id }) else { return }
        outputID = id
        if let sound { waitingOutput = sound.setOutput(id) }
    }

    // MARK: from the glasses and macOS

    func connect(_ c: GlassesControl) { control = c }

    func update(_ s: GlassesControl.State) {
        // Borrowed settings outlive a connection, so only those the glasses have reported count.
        var new = s.settings
        for (setting, theirs) in s.borrowed where new[setting] != nil { new[setting] = theirs }
        if new.isEmpty {
            waiting = [:]
            if isConnected { losses += 1 }
        }
        for (setting, ticket) in waiting {
            if s.settled[setting, default: 0] >= ticket { waiting[setting] = nil } else { new[setting] = values[setting] }
        }
        // Assigned only when different, or every report would redraw the interface.
        if limits != s.ranges { limits = s.ranges }
        if values != new { values = new }
        let borrowed = new.isEmpty ? [] : Set(s.borrowed.keys)
        if automatic != borrowed { automatic = borrowed }
        if chipTemperature != s.chipTemperature { chipTemperature = s.chipTemperature }
        if speakerVolume != s.speakerVolume { speakerVolume = s.speakerVolume }
    }

    func followSound() {
        guard sound == nil else { return }
        sound = SoundOutput { [weak self] s in DispatchQueue.main.async { MainActor.assumeIsolated { self?.update(s) } } }
        sound?.start()
    }

    func update(_ s: SoundOutput.State) {
        // The glasses first, then as macOS lists them.
        let new = (s.devices.filter(\.isGlasses) + s.devices.filter { !$0.isGlasses }).map { Output(id: $0.id, name: $0.name, symbol: $0.symbol) }
        if outputs != new { outputs = new }
        guard s.settled >= waitingOutput else { return }
        let isOther = outputID != s.currentID
        if isOther { outputID = s.currentID }
        if isOther || s.settled >= waitingVolume, volume != s.volume { volume = s.volume }
    }
}
