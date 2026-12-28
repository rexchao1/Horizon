import AppKit
import CoreText
import Foundation
import HorizonCore

/// Stand-in monitor pictures with real text sizes, for judging legibility before any
/// virtual display exists.
public enum RehearsalPicture {
    public static func make(slot: Int, scale: Int = 1, shape: Shape = .normal) -> CGImage {
        let w = Resolution.standard.pointsWide * (shape == .ultrawide ? 2 : 1), h = Resolution.standard.pointsHigh
        let c = CGContext(data: nil, width: w * scale, height: h * scale, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
        c.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        c.setFillColor(CGColor(srgbRed: 0.055, green: 0.07, blue: 0.11, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.setFillColor(CGColor(srgbRed: 0.09, green: 0.11, blue: 0.165, alpha: 1))
        c.fill(CGRect(x: 0, y: h - 32, width: w, height: 32))

        func text(_ s: String, _ size: CGFloat, _ x: CGFloat, _ top: CGFloat, mono: Bool = false, dim: CGFloat = 1, weight: NSFont.Weight = .regular) {
            let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [
                .font: font, .foregroundColor: NSColor(srgbRed: 0.93, green: 0.94, blue: 0.97, alpha: dim),
            ]))
            c.textPosition = CGPoint(x: x, y: CGFloat(h) - top - font.ascender)
            CTLineDraw(line, c)
        }
        text("Monitor \(slot + 1)", 13, 20, 8, weight: .semibold)
        text("\(slot + 1)", 220, 90, 70, weight: .thin)
        text("\(w) × \(h)", 20, 100, 330, dim: 0.6)
        var top: CGFloat = 420
        for size in [11, 12, 13, 14, 16, 18, 24] as [CGFloat] {
            text("\(Int(size)) pt  The quick brown fox jumps over the lazy dog 0O 1lI 8B {}[]();", size, 100, top)
            top += size * 1.9
        }
        for (i, line) in [
            "struct Horizon {", "    let monitors = 4", "    var head: simd_quatd", "",
            "    mutating func look(at slot: Int) {", "        guard slot < monitors else { return }",
            "        focus = slot   // il1| O0 rn m", "    }", "}",
        ].enumerated() { text(line, 13, 1080, 140 + CGFloat(i) * 21, mono: true, dim: 0.92) }
        // One-point line pairs show at a glance whether the monitor is at pixel-exact size.
        c.setFillColor(CGColor(gray: 0.95, alpha: 1))
        for i in 0..<60 { c.fill(CGRect(x: 1080 + i * 2, y: 700, width: 1, height: 60)) }
        for i in 0..<30 { c.fill(CGRect(x: 1220, y: 700 + i * 2, width: 120, height: 1)) }
        text("1 pt line pairs", 11, 1080, 510, dim: 0.6)
        return c.makeImage()!
    }
}
