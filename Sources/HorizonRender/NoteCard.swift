import AppKit
import CoreText

/// The small card shown low in the glasses. One title, one line of detail, no controls.
public enum NoteCard {
    public static func make(title: String, detail: String, isUrgent: Bool = false) -> CGImage {
        let titleFont = NSFont.systemFont(ofSize: 24, weight: .semibold), detailFont = NSFont.systemFont(ofSize: 18)
        func line(_ s: String, _ font: NSFont, _ colour: NSColor, _ limit: CGFloat) -> CTLine {
            let full = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: colour]))
            guard CTLineGetTypographicBounds(full, nil, nil, nil) > limit else { return full }
            let dots = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: [.font: font, .foregroundColor: colour]))
            return CTLineCreateTruncatedLine(full, limit, .end, dots) ?? full
        }
        let limit: CGFloat = 760, pad: CGFloat = 30
        let a = line(title, titleFont, NSColor(srgbRed: 1, green: 0.97, blue: 0.93, alpha: 1), limit)
        let b = detail.isEmpty ? nil : line(detail, detailFont, NSColor(srgbRed: 0.80, green: 0.82, blue: 0.90, alpha: 1), limit)
        let text = max(CTLineGetTypographicBounds(a, nil, nil, nil), b.map { CTLineGetTypographicBounds($0, nil, nil, nil) } ?? 0)
        let w = Int(text + pad * 2), h = b == nil ? 72 : 100
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
        let r = CGRect(x: 0, y: 0, width: w, height: h)
        c.addPath(CGPath(roundedRect: r, cornerWidth: 22, cornerHeight: 22, transform: nil))
        c.clip()
        c.setFillColor(CGColor(srgbRed: 0.07, green: 0.08, blue: 0.14, alpha: 0.96))
        c.fill(r)
        // Horizon's line along the lower edge: warm when something waits for the wearer.
        c.setFillColor(isUrgent ? CGColor(srgbRed: 1, green: 0.72, blue: 0.42, alpha: 1) : CGColor(srgbRed: 0.55, green: 0.60, blue: 0.85, alpha: 0.8))
        c.fill(CGRect(x: 0, y: 0, width: w, height: 3))
        c.textPosition = CGPoint(x: pad, y: b == nil ? 28 : 58)
        CTLineDraw(a, c)
        if let b {
            c.textPosition = CGPoint(x: pad, y: 24)
            CTLineDraw(b, c)
        }
        return c.makeImage()!
    }
}
