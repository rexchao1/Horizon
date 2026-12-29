// Adapted in part from Pocket XR for Mac (GPL-3.0), https://github.com/pocket-xr/pocket-xr-mac at 1231572.
// Changed for Horizon, December 2026.
import AppKit
import HorizonRender
import QuartzCore

/// Horizon's picture on the glasses' display.
@MainActor
protocol PictureWindow: AnyObject {
    var displayID: CGDirectDisplayID { get }
    var alphaValue: CGFloat { get set }
    /// Nothing is drawn, because it is black anyway.
    var rests: Bool { get set }
    var statistics: FrameStatistics { get }
    func resetStatistics()
    func bringUp()
    func takeDown()
    func cover(_ b: CGRect)
    func cover(_ s: NSScreen)
    func fade(to alpha: CGFloat, over seconds: Double)
    func appear(over seconds: Double) async
    var state: String { get }
    var handOver: String { get }
}
/// For tests, see docs/robot.md: what stands in for the window. It gets what is drawn at a time, and tells when something was shown.
@MainActor
enum StandInWindow {
    static var make: ((CGDirectDisplayID, @escaping (Double) -> FrameInput, @escaping (Double) -> Void) -> PictureWindow)?
}

/// Covers the glasses' display. Window level and behaviour follow Pocket XR for Mac (GPL-3.0),
/// where they were proven on real glasses.
final class GlassesWindow: NSWindow, PictureWindow {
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

    var rests: Bool { get { surface.rests } set { surface.rests = newValue } }
    var statistics: FrameStatistics { surface.statistics }
    func resetStatistics() { surface.resetStatistics() }
    func bringUp() { orderFrontRegardless() }
    func takeDown() {
        surface.stop()
        orderOut(nil)
        contentView = nil
    }
    func cover(_ s: NSScreen) { if frame != s.frame { setFrame(s.frame, display: false) } }

    /// What decides how macOS brings the pictures to the screen, for `scripts/eval.sh`.
    var handOver: String {
        let way = switch surface.compositingStatus {
        case nil: "way unknown"
        case 0: "straight to the screen"
        case UInt64.max: "no screen"
        case let s?: "drawn by macOS (0x\(String(s, radix: 16)))"
        }
        let here = CGDisplayBounds(displayID)
        let above = (CGWindowListCopyWindowInfo(.optionOnScreenAboveWindow, CGWindowID(windowNumber)) as? [[String: Any]] ?? []).filter { w in
            guard let b = (w[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }) else { return false }
            return b.intersects(here) && (w[kCGWindowAlpha as String] as? Double ?? 1) > 0
        }.map { w in "\(w[kCGWindowOwnerName as String] as? String ?? "?") level \(w[kCGWindowLayer as String] as? Int ?? 0)" }
        let painted = contentView?.superview?.layer?.backgroundColor != nil
        return way + (painted ? ", window paints a background" : "") + (above.isEmpty ? "" : ", under " + above.joined(separator: " and "))
    }

    /// The Mac's desktop is under it, which would otherwise come and go at once.
    func fade(to alpha: CGFloat, over seconds: Double) {
        NSAnimationContext.runAnimationGroup { c in
            c.duration = seconds
            c.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animator().alphaValue = alpha
        }
    }

    /// Comes over the desktop. macOS may take 150 ms until it shows a new window at all, which must not eat the fade.
    func appear(over seconds: Double) async {
        guard alphaValue < 1 else { return }
        let end = CACurrentMediaTime() + 0.3
        // Stopped on the way, it stays as it is: whoever stopped it fades it out from there.
        while !isOnScreen, CACurrentMediaTime() < end { do { try await Task.sleep(for: .milliseconds(5)) } catch { return } }
        // By hand, because AppKit's own animation was seen to do it in one step.
        let began = CACurrentMediaTime()
        while seconds > 0, CACurrentMediaTime() < began + seconds {
            let x = (CACurrentMediaTime() - began) / seconds
            alphaValue = x * x * (3 - 2 * x)
            do { try await Task.sleep(for: .milliseconds(8)) } catch { return }
        }
        alphaValue = 1
    }
    private var isOnScreen: Bool { known[kCGWindowIsOnscreen as String] as? Bool ?? false }
    /// What macOS itself knows of the window, which can differ from what AppKit believes.
    private var known: [String: Any] { (CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(windowNumber)) as? [[String: Any]])?.first ?? [:] }
    var state: String {
        let b = (known[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
        return "on \(displayID) at \(b.map { "\($0)" } ?? "?") for AppKit \(frame) alpha \(alphaValue) for macOS \(known[kCGWindowAlpha as String] ?? "?") on screen \(isOnScreen)"
    }

    /// Where the display now is, counted from the top left of the main one as macOS itself does.
    func cover(_ b: CGRect) {
        let f = NSRect(x: b.minX, y: CGDisplayBounds(CGMainDisplayID()).height - b.maxY, width: b.width, height: b.height)
        if f != frame { setFrame(f, display: false) }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
