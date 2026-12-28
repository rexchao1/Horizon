import HorizonGlasses

/// Glasses settings that Horizon changes for a while and then puts back: the tint while the wearer looks at the Mac, and the
/// brightness while running cool. Only touches what the glasses have told, and leaves alone what the user changes meanwhile.
@MainActor
final class Borrowed {
    private let panel: GlassesPanel
    private struct Loan { var former: Int, set: Int }
    private var loans: [ControlWire.Setting: Loan] = [:]
    private var awaySince: Double?, backSince: Double?, lastTint = -Double.infinity
    private(set) var isAway = false
    var runsCool = false
    private var next = 0.0

    init(_ panel: GlassesPanel) { self.panel = panel }

    func look(away: Bool, at now: Double) {
        guard away != isAway else { return }
        isAway = away
        (awaySince, backSince) = away ? (now, nil) : (nil, now)
    }

    /// About twenty times a second while a session runs. The tint is a slow chemical layer that wears, so a glance leaves
    /// it alone, and it changes at most once in five seconds.
    func tick(at now: Double) {
        guard now >= next else { return }
        next = now + 0.2
        if let since = awaySince, now - since > 0.8, now - lastTint > 5, let v = panel.values[.tint], v > 0, loans[.tint] == nil {
            borrow(.tint, 0)
            lastTint = now
        } else if let since = backSince, now - since > 0.4, loans[.tint] != nil, now - lastTint > 1 {
            giveBack(.tint)
            lastTint = now
        }
        if runsCool, loans[.brightness] == nil, let v = panel.values[.brightness], v > 1 { borrow(.brightness, v * 2 / 3) } else if !runsCool { giveBack(.brightness) }
    }

    private func borrow(_ s: ControlWire.Setting, _ value: Int) {
        guard let v = panel.values[s] else { return }
        loans[s] = Loan(former: v, set: value)
        panel.set(s, to: value)
    }

    private func giveBack(_ s: ControlWire.Setting) {
        // Not known while the glasses are away: then it is still owed.
        guard let loan = loans[s], let v = panel.values[s] else { return }
        loans[s] = nil
        if v == loan.set { panel.set(s, to: loan.former) }
    }

    /// Before the connection to the glasses ends.
    func giveAllBack() {
        for s in loans.keys { giveBack(s) }
        loans = [:]
        (isAway, awaySince, backSince, lastTint) = (false, nil, nil, -.infinity)
    }
}
