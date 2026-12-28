// Draws the app icon: the same sky, line and light as the app. Usage: swift make-icon.swift OUT.iconset
import AppKit
let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: space, components: [r, g, b, a])! }
func draw(_ px: Int) -> Data {
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(px) / 1024
    c.scaleBy(x: s, y: s)
    c.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil))
    c.clip()
    func fade(_ colours: [CGColor], _ at: [CGFloat], _ y0: CGFloat, _ y1: CGFloat) {
        c.drawLinearGradient(CGGradient(colorsSpace: space, colors: colours as CFArray, locations: at)!, start: CGPoint(x: 0, y: y0), end: CGPoint(x: 0, y: y1), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    fade([rgb(0.04, 0.05, 0.11), rgb(0.12, 0.14, 0.29), rgb(0.42, 0.27, 0.36)], [0, 0.6, 1], 924, 400)
    c.saveGState()
    c.clip(to: CGRect(x: 0, y: 0, width: 1024, height: 400))
    fade([rgb(0.09, 0.07, 0.12), rgb(0.03, 0.035, 0.07)], [0, 1], 400, 100)
    c.restoreGState()
    c.saveGState()
    c.setShadow(offset: .zero, blur: 90 * s, color: rgb(1, 0.78, 0.55, 0.95))
    c.setFillColor(rgb(1, 0.85, 0.68))
    c.fill(CGRect(x: 100, y: 394, width: 824, height: 12))
    c.restoreGState()
    c.setShadow(offset: .zero, blur: 40 * s, color: rgb(1, 0.8, 0.58, 0.35))
    c.addPath(CGPath(roundedRect: CGRect(x: 312, y: 470, width: 400, height: 250), cornerWidth: 30, cornerHeight: 30, transform: nil))
    c.setFillColor(rgb(0.93, 0.93, 1, 0.94))
    c.fillPath()
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}
for n in [16, 32, 128, 256, 512] {
    try draw(n).write(to: out.appendingPathComponent("icon_\(n)x\(n).png"))
    try draw(n * 2).write(to: out.appendingPathComponent("icon_\(n)x\(n)@2x.png"))
}
