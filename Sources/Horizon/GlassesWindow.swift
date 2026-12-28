// Adapted in part from Pocket XR for Mac (GPL-3.0), https://github.com/pocket-xr/pocket-xr-mac at 1231572.
// Changed for Horizon, December 2026.
import AppKit
import HorizonRender

/// Covers the glasses' display. Window level and behaviour follow Pocket XR for Mac (GPL-3.0),
/// where they were proven on real glasses.
final class GlassesWindow: NSWindow {
    let surface: SurfaceView
    let displayID: CGDirectDisplayID

    init(screen: NSScreen, displayID: CGDirectDisplayID, surface: SurfaceView) {
        self.surface = surface
        self.displayID = displayID
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        // The pointer never belongs here, but if it strays it must not be trapped.
        ignoresMouseEvents = true
        hasShadow = false
        isOpaque = true
        backgroundColor = .black
        isReleasedWhenClosed = false
        contentView = surface
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
