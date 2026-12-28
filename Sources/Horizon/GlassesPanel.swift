import HorizonGlasses
import Observation

/// Everything the user can set on the glasses and about sound, in the units of the interface. Nil means the glasses have not
/// said, so the control is hidden or dimmed. A change shows at once and is corrected by what the glasses then report.
@MainActor @Observable
final class GlassesPanel {
    struct Output: Identifiable, Equatable { var id: String, name: String, symbol: String }

    private(set) var values: [ControlWire.Setting: Int] = [:]
    private(set) var chipTemperature: Int?
    private(set) var outputs: [Output] = []
    private(set) var outputID: String?
    /// 0 to 1, of the chosen output. Nil when it has no volume of its own.
    private(set) var volume: Double?
    var isConnected: Bool { !values.isEmpty }

    func set(_ s: ControlWire.Setting, to value: Int) { values[s] = value }
    func setVolume(_ v: Double) { volume = v }
    func setOutput(_ id: String) { outputID = id }
}
