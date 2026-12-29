import AppKit
import HorizonSystem
import ApplicationServices

/// Moves other apps' windows between monitors. Needs Accessibility, which is only asked for
/// when the user turns this on; everything else in Horizon works without it.
///
/// Every call waits for the app that owns the window, so all of it happens off the main thread.
enum Windows {
    private static let queue = DispatchQueue(label: "Horizon windows", qos: .userInitiated)

    static var isAllowed: Bool { !isStandIn && AXIsProcessTrusted() }
    static func request() { if isStandIn { return }; AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }

    /// Where windows were when monitors went away, kept in memory only.
    struct Remembered: @unchecked Sendable {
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

    private static func frontWindow() -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else { return nil }
        let e = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(e, 0.5)
        guard let w: AXUIElement = value(e, kAXFocusedWindowAttribute) else { return nil }
        AXUIElementSetMessagingTimeout(w, 0.5)
        return w
    }

    /// Keeps the window's relative place and size.
    static func moveFront(to display: CGDirectDisplayID) {
        if isStandIn { return }
        queue.async {
            guard let w = frontWindow(), let f = frame(w) else { return }
            var from: CGDirectDisplayID = 0, n: UInt32 = 0
            CGGetDisplaysWithPoint(CGPoint(x: f.midX, y: f.midY), 1, &from, &n)
            let a = CGDisplayBounds(n > 0 ? from : CGMainDisplayID()), b = CGDisplayBounds(display)
            setFrame(w, place(fraction(f, of: a), in: b))
        }
    }

    /// Apps with an ordinary window centred on this display. Needs no permission.
    static func apps(on display: CGDirectDisplayID) -> [String] {
        if isStandIn { return [] }
        let area = CGDisplayBounds(display)
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let names = all.compactMap { w -> String? in
            guard w[kCGWindowLayer as String] as? Int == 0, w[kCGWindowOwnerPID as String] as? pid_t != getpid(), w[kCGWindowAlpha as String] as? Double ?? 0 > 0,
                  let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b), r.width > 80, r.height > 80,
                  area.contains(CGPoint(x: r.midX, y: r.midY)) else { return nil }
            return w[kCGWindowOwnerName as String] as? String
        }
        return Array(Set(names)).sorted()
    }

    static func appsInBackground(on display: CGDirectDisplayID) async -> [String] {
        await withCheckedContinuation { c in queue.async { c.resume(returning: apps(on: display)) } }
    }

    struct App: Identifiable { var id: pid_t, name: String }

    /// Ordinary apps with a window on any display. Needs no permission.
    static func open() -> [App] {
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let owners = Set(all.filter { $0[kCGWindowLayer as String] as? Int == 0 }.compactMap { $0[kCGWindowOwnerPID as String] as? pid_t })
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() && owners.contains($0.processIdentifier) }
            .map { App(id: $0.processIdentifier, name: $0.localizedName ?? "App") }.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    /// The window it used last, filling the monitor below the menu bar.
    static func move(_ app: App, to display: CGDirectDisplayID) {
        let b = CGDisplayBounds(display)
        queue.async {
            let e = AXUIElementCreateApplication(app.id)
            AXUIElementSetMessagingTimeout(e, 0.5)
            guard let w: AXUIElement = value(e, kAXFocusedWindowAttribute) ?? (value(e, kAXWindowsAttribute) as [AXUIElement]?)?.first else { return }
            setFrame(w, CGRect(x: b.minX, y: b.minY + 32, width: b.width, height: b.height - 32))
            AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        }
    }

    static func moveAll(from: CGDirectDisplayID, to: CGDirectDisplayID) {
        queue.async {
            let all = find(on: [0: from])
            // One in full screen has a space of its own there and cannot be moved before it has left that, which takes a moment.
            let full = all.filter { value($0.window, "AXFullScreen") == true }
            for w in full { AXUIElementSetAttributeValue(w.window, "AXFullScreen" as CFString, kCFBooleanFalse) }
            if !full.isEmpty { Thread.sleep(forTimeInterval: 1.2) }
            for w in all { setFrame(w.window, place(w.fraction, in: CGDisplayBounds(to))) }
        }
    }

    static func fraction(_ f: CGRect, of a: CGRect) -> CGRect {
        CGRect(x: (f.minX - a.minX) / a.width, y: (f.minY - a.minY) / a.height, width: f.width / a.width, height: f.height / a.height)
    }

    static func place(_ r: CGRect, in b: CGRect) -> CGRect {
        let w = min(r.width, 1) * b.width, h = min(r.height, 1) * b.height
        return CGRect(x: min(max(b.minX + r.minX * b.width, b.minX), b.maxX - w), y: min(max(b.minY + r.minY * b.height, b.minY), b.maxY - h), width: w, height: h)
    }

    /// Called before monitors are removed. Apps that do not answer must not hold up stopping.
    static func remember(on monitors: [Int: CGDirectDisplayID]) async -> [Remembered] {
        guard isAllowed else { return [] }
        return (try? await limited(2, "An app") {
            await withCheckedContinuation { c in queue.async { c.resume(returning: find(on: monitors)) } }
        }) ?? []
    }

    private static func find(on monitors: [Int: CGDirectDisplayID]) -> [Remembered] {
        var result: [Remembered] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != getpid() {
            let e = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(e, 0.15)
            for w in (value(e, kAXWindowsAttribute) as [AXUIElement]?) ?? [] {
                AXUIElementSetMessagingTimeout(w, 0.15)
                guard let f = frame(w) else { continue }
                if let (slot, id) = monitors.first(where: { CGDisplayBounds($0.value).contains(CGPoint(x: f.midX, y: f.midY)) }) {
                    result.append(Remembered(window: w, slot: slot, fraction: fraction(f, of: CGDisplayBounds(id))))
                }
            }
        }
        return result
    }

    static func putBack(_ windows: [Remembered], on monitors: [Int: CGDirectDisplayID]) {
        guard isAllowed, !windows.isEmpty else { return }
        queue.async {
            for w in windows { if let id = monitors[w.slot] { setFrame(w.window, place(w.fraction, in: CGDisplayBounds(id))) } }
        }
    }
}
