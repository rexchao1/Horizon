import AppKit
import ApplicationServices

/// Moves other apps' windows between monitors. Needs Accessibility, which is only asked for
/// when the user turns this on; everything else in Horizon works without it.
@MainActor
enum Windows {
    static var isAllowed: Bool { AXIsProcessTrusted() }
    static func request() { AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }

    /// Where windows were when monitors went away, kept in memory only.
    struct Remembered {
        var window: AXUIElement
        var slot: Int
        var fraction: CGRect
    }

    private static func value<T>(_ e: AXUIElement, _ name: String) -> T? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v as? T : nil
    }

    static func frame(_ w: AXUIElement) -> CGRect? {
        guard let p: AXValue = value(w, kAXPositionAttribute), let s: AXValue = value(w, kAXSizeAttribute) else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p, .cgPoint, &point), AXValueGetValue(s, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    static func setFrame(_ w: AXUIElement, _ r: CGRect) {
        var point = r.origin, size = r.size
        // Position, size, position: an app may limit the size to the monitor it is still on.
        let p = AXValueCreate(.cgPoint, &point)!, s = AXValueCreate(.cgSize, &size)!
        AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, p)
        AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, s)
        AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, p)
    }

    static func frontWindow() -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else { return nil }
        let e = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(e, 0.5)
        return value(e, kAXFocusedWindowAttribute)
    }

    /// Keeps the window's relative place and size.
    static func moveFront(to display: CGDirectDisplayID) -> Bool {
        guard let w = frontWindow(), let f = frame(w) else { return false }
        var from: CGDirectDisplayID = 0, n: UInt32 = 0
        CGGetDisplaysWithPoint(CGPoint(x: f.midX, y: f.midY), 1, &from, &n)
        let a = CGDisplayBounds(n > 0 ? from : CGMainDisplayID()), b = CGDisplayBounds(display)
        setFrame(w, place(fraction(f, of: a), in: b))
        return true
    }

    static func fraction(_ f: CGRect, of a: CGRect) -> CGRect {
        CGRect(x: (f.minX - a.minX) / a.width, y: (f.minY - a.minY) / a.height, width: f.width / a.width, height: f.height / a.height)
    }

    static func place(_ r: CGRect, in b: CGRect) -> CGRect {
        let w = min(r.width, 1) * b.width, h = min(r.height, 1) * b.height
        return CGRect(x: min(max(b.minX + r.minX * b.width, b.minX), b.maxX - w), y: min(max(b.minY + r.minY * b.height, b.minY), b.maxY - h), width: w, height: h)
    }

    /// Called before monitors are removed.
    static func remember(on monitors: [Int: CGDirectDisplayID]) -> [Remembered] {
        guard isAllowed else { return [] }
        var result: [Remembered] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != getpid() {
            let e = AXUIElementCreateApplication(app.processIdentifier)
            // An app that does not answer must not hold up stopping.
            AXUIElementSetMessagingTimeout(e, 0.15)
            for w in (value(e, kAXWindowsAttribute) as [AXUIElement]?) ?? [] {
                guard let f = frame(w) else { continue }
                if let (slot, id) = monitors.first(where: { CGDisplayBounds($0.value).contains(CGPoint(x: f.midX, y: f.midY)) }) {
                    result.append(Remembered(window: w, slot: slot, fraction: fraction(f, of: CGDisplayBounds(id))))
                }
            }
        }
        return result
    }

    static func putBack(_ windows: [Remembered], on monitors: [Int: CGDirectDisplayID]) {
        guard isAllowed else { return }
        for w in windows {
            if let id = monitors[w.slot] { setFrame(w.window, place(w.fraction, in: CGDisplayBounds(id))) }
        }
    }
}
