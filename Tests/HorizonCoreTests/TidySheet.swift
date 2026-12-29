import AppKit
import XCTest
@testable import HorizonCore

/// Messes as people leave them. `TIDY_SHEET=FILE.png` draws each before and after, which is how the rules of `tidied` are judged.
final class TidySheet: XCTestCase {
    static func mon(_ slot: Int, _ yaw: Double, _ pitch: Double, _ size: Double = 41.1, _ curve: Double = 0, wide: Bool = false) -> Placement {
        var p = Placement(slot: slot, yaw: yaw, pitch: pitch, shape: wide ? .ultrawide : .normal, curve: curve)
        if size != 41.1 { p = p.sized(size) }
        return p
    }
    private static func m(_ name: String, _ p: Placement...) -> (String, MonitorLayout) { (name, MonitorLayout(name: name, placements: p)) }
    static let messes: [(String, MonitorLayout)] = [
        m("two, one slipped", mon(0, -19, 2), mon(1, 27, -4)),
        m("two, one ahead", mon(0, 2, 1), mon(1, 52, -7)),
        m("one far to the side", mon(0, 0, 0), mon(1, 108, 9)),
        m("two diagonal", mon(0, 0, 0), mon(1, 42, 24)),
        m("two, hanging over", mon(0, 0, 0), mon(1, 24, 27)),
        m("two covering each other", mon(0, 3, 0), mon(1, 21, 5)),
        m("stacked askew", mon(0, 2, -3), mon(1, -7, 31)),
        m("stacked, far apart", mon(0, 0, -10), mon(1, 6, 38)),
        m("uneven row", mon(0, 4, 2), mon(1, -52, -5), mon(2, 47, 6)),
        m("row, steps", mon(0, 0, 0), mon(1, -46, -9), mon(2, 45, 11)),
        m("row in a hurry, sizes too", mon(0, -8, 3, 44), mon(1, -58, -2, 39), mon(2, 50, -6, 41)),
        m("two near, one far right", mon(0, -20, 0), mon(1, 24, 1), mon(2, 95, -3)),
        m("one large, two small", mon(0, 3, 0, 58), mon(1, -55, 4, 31), mon(2, 49, -3, 30)),
        m("large, small ones low", mon(0, -2, 0, 58), mon(1, -52, -8, 31), mon(2, 53, -10, 31)),
        m("large, two at one side", mon(0, -10, 0, 58), mon(1, 41, 13, 31), mon(2, 38, -9, 31)),
        m("large at the left end", mon(0, -45, 0, 58), mon(1, 10, 3, 31), mon(2, 50, -4, 31)),
        m("one on top, off centre", mon(0, 0, 0), mon(1, -44, 0), mon(2, 44, 0), mon(3, 11, 31)),
        m("one on top at the side", mon(0, 0, 1), mon(1, -47, -2), mon(2, 46, 2), mon(3, 38, 33)),
        m("one over two", mon(0, -25, 0), mon(1, 22, 3), mon(2, 6, 35)),
        m("one over the right of two", mon(0, -22, 0), mon(1, 24, -3), mon(2, 28, 30)),
        m("two above two", mon(0, -21, -12), mon(1, 27, -16), mon(2, -28, 17), mon(3, 21, 14)),
        m("two above two, covering", mon(0, -15, -9), mon(1, 20, -12), mon(2, -19, 10), mon(3, 25, 13)),
        m("two small above two", mon(0, -23, 0), mon(1, 22, -2), mon(2, -19, 26, 31), mon(3, 22, 29, 31)),
        m("three stacked", mon(0, 0, 0), mon(1, 5, 33), mon(2, -6, -26)),
        m("ultrawide, one each side", mon(0, 4, 0, wide: true), mon(1, -66, 5), mon(2, 70, -4)),
        m("ultrawide, one beside", mon(0, 0, 0, wide: true), mon(1, 68, 8)),
        m("ultrawide, two on top", mon(0, 0, -2, wide: true), mon(1, -31, 26), mon(2, 22, 31)),
        m("ultrawide under one", mon(0, -5, 0, wide: true), mon(1, 9, 30)),
        m("bent and flat", mon(0, 2, 0), mon(1, -50, 3), mon(2, 47, -5, 41.1, 1)),
        m("all bent", mon(0, 2, 0, 41.1, 1), mon(1, -49, 3, 41.1, 1), mon(2, 52, -5, 41.1, 1)),
        m("bent, two above two", mon(0, -25, -12, 41.1, 0.5), mon(1, 24, -15, 41.1, 0.5), mon(2, -27, 18, 41.1, 0.5), mon(3, 23, 14, 41.1, 0.5)),
        m("four in a row", mon(0, -26, 2), mon(1, 20, -1), mon(2, -75, -5), mon(3, 71, 4)),
        m("all in a heap", mon(0, 0, 0), mon(1, 9, 6), mon(2, -12, -5), mon(3, 4, 15)),
        m("small ones around a large", mon(0, 0, 0, 58), mon(1, -52, 3, 25), mon(2, 47, -5, 25), mon(3, 5, 34, 25)),
        m("column beside one", mon(0, -22, 14), mon(1, -25, -15), mon(2, 24, 2)),
        m("one below the middle", mon(0, 0, 0), mon(1, -46, 2), mon(2, 43, -3), mon(3, 6, -32, 31)),
    ]

    func testDraw() throws {
        guard let file = ProcessInfo.processInfo.environment["TIDY_SHEET"] else { throw XCTSkip("Only for looking") }
        let columns = 3, cell = CGSize(width: 640, height: 214), rows = (Self.messes.count + columns - 1) / columns
        let size = CGSize(width: cell.width * Double(columns), height: cell.height * Double(rows))
        let c = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        c.setFillColor(CGColor(gray: 0.1, alpha: 1)); c.fill(CGRect(origin: .zero, size: size))
        func text(_ s: String, _ at: CGPoint, _ points: Double, _ grey: Double) { NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: points), .foregroundColor: NSColor(white: grey, alpha: 1)]).draw(at: at) }
        for (n, (name, l)) in Self.messes.enumerated() {
            let at = CGPoint(x: Double(n % columns) * cell.width, y: size.height - Double(n / columns + 1) * cell.height)
            c.setStrokeColor(CGColor(gray: 0.3, alpha: 1)); c.stroke(CGRect(origin: at, size: cell))
            text("\(n + 1) \(name)", CGPoint(x: at.x + 8, y: at.y + cell.height - 20), 13, 0.9)
            let after = l.hung().tidied()
            print(n + 1, name, after.placements.map { String(format: "%.1f %.1f (%.0f)", $0.yaw, $0.pitch, $0.size) }.joined(separator: " | "))
            let reach = (l.placements + after.placements).map { abs($0.yaw) + $0.footprint.halfWidth }.max()!
            for (k, m) in [l.hung(), after].enumerated() {
                let middle = CGPoint(x: at.x + cell.width * (0.25 + 0.5 * Double(k)), y: at.y + cell.height * 0.44), s = min(2.1, cell.width / 4 / (reach + 4))
                c.saveGState(); c.clip(to: CGRect(x: at.x + cell.width / 2 * Double(k) + 1, y: at.y + 1, width: cell.width / 2 - 2, height: cell.height - 22))
                c.setStrokeColor(CGColor(gray: 0.35, alpha: 1)); c.setLineWidth(1)
                c.strokeLineSegments(between: [CGPoint(x: middle.x - 400, y: middle.y), CGPoint(x: middle.x + 400, y: middle.y), CGPoint(x: middle.x, y: middle.y - 200), CGPoint(x: middle.x, y: middle.y + 200)])
                // As they look: the true outline, not a box.
                for p in SpatialScene(layout: m, optics: .xreal1S).panels(at: 5) {
                    var edge: [(Double, Double)] = []
                    for (from, to) in [((-0.5, 0.5), (0.5, 0.5)), ((0.5, 0.5), (0.5, -0.5)), ((0.5, -0.5), (-0.5, -0.5)), ((-0.5, -0.5), (-0.5, 0.5))] {
                        for i in 0..<20 { let t = Double(i) / 20; edge.append((from.0 + (to.0 - from.0) * t, from.1 + (to.1 - from.1) * t)) }
                    }
                    let points = edge.map { e -> CGPoint in
                        let q = p.point(e.0, e.1), yaw = atan2(q.x, -q.z) * 180 / .pi, pitch = atan2(q.y, hypot(q.x, q.z)) * 180 / .pi
                        return CGPoint(x: middle.x + yaw * s, y: middle.y + pitch * s)
                    }
                    c.addLines(between: points); c.closePath()
                    c.setFillColor(k == 0 ? CGColor(srgbRed: 0.45, green: 0.5, blue: 0.7, alpha: 0.65) : CGColor(srgbRed: 0.95, green: 0.72, blue: 0.4, alpha: 0.8)); c.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
                    c.drawPath(using: .fillStroke)
                    let q = m.placements.first { $0.slot == p.slot }!
                    text("\(p.slot + 1)", CGPoint(x: middle.x + q.yaw * s - 4, y: middle.y + q.pitch * s - 8), 13, 1)
                }
                c.restoreGState()
            }
        }
        try NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: file))
    }
}
