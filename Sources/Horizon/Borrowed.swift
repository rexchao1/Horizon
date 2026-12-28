import HorizonGlasses

/// Decides when Horizon changes the glasses' settings by itself: the tint while the wearer looks at the Mac, and the brightness
/// while saving heat. `GlassesPanel.borrow` remembers the user's value and puts it back however Horizon ends.
@MainActor
final class Borrowed {
    private let panel: GlassesPanel
    private var asked: Set<ControlWire.Setting> = []
    private var losses = 0
    private var isAway = false, turned = 0.0, lastTint = -Double.infinity, next = 0.0
    var runsCool = false

    init(_ panel: GlassesPanel) { self.panel = panel }

    /// About twenty times a second while a session runs. The tint is a slow chemical layer that wears, so a glance leaves
    /// it alone, and it is cleared at most once in five seconds.
    func tick(away: Bool, at now: Double) {
        if away != isAway { (isAway, turned) = (away, now) }
        guard now >= next else { return }
        next = now + 0.2
        // The glasses take everything back when the connection drops, however short that was.
        if panel.losses != losses { (losses, asked) = (panel.losses, []) }
        // `LookAway` has already waited longer than a glance.
        if isAway, now - turned > 0.3, now - lastTint > 5, !asked.contains(.tint), let v = panel.values[.tint], v > 0 {
            borrow(.tint, 0)
            lastTint = now
        } else if !isAway, now - turned > 0.4, asked.contains(.tint), now - lastTint > 1 {
            giveBack(.tint)
        }
        if runsCool, !asked.contains(.brightness), let v = panel.values[.brightness], v > 1 { borrow(.brightness, v * 2 / 3) }
        if !runsCool { giveBack(.brightness) }
    }

    private func borrow(_ s: ControlWire.Setting, _ value: Int) { asked.insert(s); panel.borrow(s, value) }
    private func giveBack(_ s: ControlWire.Setting) { if asked.remove(s) != nil { panel.giveBack(s) } }

    /// At every end of a session, also when `GlassesControl` has already given everything back.
    func giveAllBack() {
        for s in asked { giveBack(s) }
        (isAway, turned, lastTint) = (false, 0, -.infinity)
    }
}
