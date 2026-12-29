import AppKit
import CoreVideo

/// Four coloured fields in a monitor's upper left corner for a tenth of a second, before it is first shown, to see whether its
/// stream shows that monitor. macOS 27.0.1 records another one instead, in every process, when a display is added after an earlier
/// one was removed and lands in the place in its list that a display still there once had: after the glasses were
/// unplugged, or a monitor was removed and another added. See docs/decisions.md.
@MainActor
final class Marker {
    struct Colours: Equatable, Sendable { var fields: [Int] }
    private static var count = 0
    /// Of the width and height of the monitor.
    private nonisolated static let wide = 32, high = 16

    let colours: Colours
    private let id: CGDirectDisplayID
    private let window: NSWindow
    /// For tests: what is shown on a display, nil for nothing.
    static var standIn: ((CGDirectDisplayID, Colours?) -> Void)?

    init(on id: CGDirectDisplayID) {
        Self.count += 1
        var n = Self.count % 81
        // White, then four of red, green and blue.
        var fields = [7]
        for _ in 0..<4 { fields.append([1, 2, 4][n % 3]); n /= 3 }
        colours = Colours(fields: fields)
        self.id = id
        window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: isStandIn)
        if let show = Self.standIn { show(id, colours); return }
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.colorSpace = .sRGB
        let view = NSView()
        view.wantsLayer = true
        for (i, f) in fields.enumerated() {
            let l = CALayer()
            l.backgroundColor = CGColor(srgbRed: f & 1 != 0 ? 1 : 0, green: f & 2 != 0 ? 1 : 0, blue: f & 4 != 0 ? 1 : 0, alpha: 1)
            l.frame = CGRect(x: Double(i) / Double(fields.count), y: 0, width: 1 / Double(fields.count), height: 1)
            view.layer?.addSublayer(l)
        }
        window.contentView = view
        follow()
        window.orderFrontRegardless()
    }

    /// The monitor may be moved meanwhile.
    func follow() {
        if Self.standIn != nil { return }
        let b = CGDisplayBounds(id), n = CGFloat(colours.fields.count)
        let size = CGSize(width: (b.width / CGFloat(Self.wide)).rounded() * n, height: (b.height / CGFloat(Self.high)).rounded())
        let f = NSRect(x: b.minX, y: CGDisplayBounds(CGMainDisplayID()).height - b.minY - size.height, width: size.width, height: size.height)
        guard f != window.frame else { return }
        window.setFrame(f, display: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, l) in (window.contentView?.layer?.sublayers ?? []).enumerated() { l.frame = CGRect(x: size.width / n * CGFloat(i), y: 0, width: size.width / n, height: size.height) }
        CATransaction.commit()
    }

    func close() { if let show = Self.standIn { return show(id, nil) }; window.orderOut(nil) }

    nonisolated static func isIn(_ b: CVPixelBuffer, _ colours: Colours) -> Bool { read(b, colours.fields.count) == colours.fields }
    nonisolated static func isAny(in b: CVPixelBuffer) -> Bool { let r = read(b, 5); return r.first == 7 && r.dropFirst().allSatisfy { [1, 2, 4].contains($0) } }

    /// The colour in the middle of each field, -1 for one that is not full or empty in every part.
    private nonisolated static func read(_ b: CVPixelBuffer, _ n: Int) -> [Int] {
        guard CVPixelBufferLockBaseAddress(b, .readOnly) == kCVReturnSuccess else { return [] }
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(b)?.assumingMemoryBound(to: UInt8.self) else { return [] }
        let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b)
        return (0..<n).map { i in
            let p = base + h / (2 * high) * row + (2 * i + 1) * w / (2 * wide) * 4
            let parts = [p[2], p[1], p[0]]
            // Full colours of sRGB arrive a little less full after macOS's own conversion.
            guard parts.allSatisfy({ $0 < 75 || $0 > 180 }) else { return -1 }
            return (parts[0] > 180 ? 1 : 0) + (parts[1] > 180 ? 2 : 0) + (parts[2] > 180 ? 4 : 0)
        }
    }
}
