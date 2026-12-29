import Foundation
import HorizonGlasses

/// Decides when Horizon changes the glasses' settings by itself: the tint while the wearer looks at the Mac, the brightness
/// while saving heat, and Follow at full size while Horizon tracks the head. `GlassesPanel.borrow` remembers the user's value and puts it back however Horizon ends.
@MainActor
final class Borrowed {
    private let panel: GlassesPanel
    private var asked: Set<ControlWire.Setting> = []
    private var losses = 0
    private var isAway = false, turned = 0.0, lastTint = -Double.infinity, next = 0.0
    var runsCool = false
    /// The glasses were seen in Follow, and then the wearer switched them to Anchor.
    private var followed = false, theirs = false, isBack = false
    private var askedMode = 0.0, triesMode = 0
    /// The wearer switched to Anchor and from there to Follow, or away from it again.
    var onFollow: (Bool) -> Void = { _ in }

    init(_ panel: GlassesPanel) { self.panel = panel }

    /// About twenty times a second while a session runs. The tint is a slow chemical layer that wears, so a glance leaves
    /// it alone, and it is cleared at most once in five seconds.
    func tick(away: Bool, at now: Double) {
        if away != isAway { (isAway, turned) = (away, now) }
        guard now >= next else { return }
        next = now + 0.2
        // The glasses take everything back when the connection drops, however short that was.
        noticeLosses()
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

    private func noticeLosses() {
        guard panel.losses != losses else { return }
        (losses, asked, followed, triesMode) = (panel.losses, [], false, 0)
        // What they come back in is not a choice of the wearer.
        isBack = true
    }

    /// In Anchor the glasses turn the picture against the head too, so everything would turn twice and end at the edge of their screen. So Follow,
    /// and their screen as large as the view: smaller it has a black border, larger its edges are cut off. A press of theirs back to
    /// Anchor stands; `Session` then leaves the holding to them.
    func track(_ wanted: Bool, _ s: GlassesControl.State, at now: Double = CACurrentMediaTime()) {
        noticeLosses()
        // Ultrawide needs their Anchor, so that is given back too, and it leaves them in it.
        guard wanted, s.isUltrawide != true else {
            giveBack(.screenSize)
            giveBack(.spaceMode)
            (followed, theirs, triesMode) = (false, false, 0)
            return
        }
        let mode = s.settings[.spaceMode]
        if mode == 1 {
            // With a loan it is Horizon's own Follow, asked for before the wearer's last press was known.
            if theirs, !isBack, s.borrowed[.spaceMode] == nil { onFollow(true) }
            (followed, theirs) = (true, false)
        } else if mode != nil, followed, !theirs {
            theirs = true
            onFollow(false)
        }
        if mode != nil { isBack = false }
        if theirs { return giveBack(.screenSize) }
        // Refused once, they may still take it later. Without it one flat monitor would be all there is.
        let isMissing = mode != nil ? mode != 1 : s.link == .connected && !s.followSent
        if isMissing, asked.contains(.spaceMode), triesMode < 4, now - askedMode > 5 { asked.remove(.spaceMode) }
        if !asked.contains(.spaceMode) { (askedMode, triesMode) = (now, triesMode + 1); borrow(.spaceMode, 1) }
        if mode != 0, !asked.contains(.screenSize), panel.values[.screenSize] != nil { borrow(.screenSize, 100) }
    }

    private func borrow(_ s: ControlWire.Setting, _ value: Int) { asked.insert(s); panel.borrow(s, value) }
    private func giveBack(_ s: ControlWire.Setting) { if asked.remove(s) != nil { panel.giveBack(s) } }

    /// At every end of a session, also when `GlassesControl` has already given everything back.
    func giveAllBack() {
        giveBackComfort()
        for s in asked { giveBack(s) }
        (followed, theirs, triesMode) = (false, false, 0)
    }
    /// While the picture is still fading out: the glasses must not begin to turn it as well.
    func giveBackComfort() {
        for s in asked where s != .spaceMode && s != .screenSize { giveBack(s) }
        (isAway, turned, lastTint) = (false, 0, -.infinity)
    }
}
