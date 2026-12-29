import CoreGraphics
import CoreVideo
import Foundation
import HorizonCore
import IOSurface
import Metal
import QuartzCore
import simd

public enum CompositorError: LocalizedError {
    case unavailable(String)
    public var errorDescription: String? {
        switch self { case .unavailable(let what): "Metal is not available: \(what)." }
    }
}

/// A picture at half size and below, with a view of each level so that the next can be made from it.
private final class Smaller: @unchecked Sendable {
    let texture: MTLTexture
    let levels: [MTLTexture]

    init?(device: MTLDevice, width: Int, height: Int) {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Compositor.pixelFormat, width: width, height: height, mipmapped: true)
        // Down to about 15 pixels wide: smaller than any layout can make a monitor.
        d.mipmapLevelCount = min(8, d.mipmapLevelCount)
        d.storageMode = .private
        d.usage = [.shaderRead, .renderTarget]
        guard let texture = device.makeTexture(descriptor: d) else { return nil }
        self.texture = texture
        levels = (0..<d.mipmapLevelCount).compactMap {
            texture.makeTextureView(pixelFormat: Compositor.pixelFormat, textureType: .type2D, levels: $0..<$0 + 1, slices: 0..<1)
        }
        guard levels.count == d.mipmapLevelCount else { return nil }
    }
}

/// One monitor's picture: the captured surface itself for full detail, and our own smaller levels, which a surface
/// cannot hold and few pictures need. Whoever still draws it keeps it; macOS reuses the surface, and we the levels, only after the last one is done.
private final class Picture: @unchecked Sendable {
    let full: MTLTexture
    private var smaller: Smaller?
    private let lock = NSLock()
    private let wrapper: CVMetalTexture
    fileprivate let surface: CVPixelBuffer
    private let spares: Spares

    init(full: MTLTexture, wrapper: CVMetalTexture, surface: CVPixelBuffer, spares: Spares) {
        self.full = full
        self.wrapper = wrapper
        self.surface = surface
        self.spares = spares
    }

    /// The smaller levels, made by `fill` when first asked for.
    func levels(_ fill: (Smaller) -> Void) -> MTLTexture? {
        lock.withLock {
            if smaller == nil {
                let w = max(1, full.width / 2), h = max(1, full.height / 2)
                smaller = spares.take(width: w, height: h) ?? Smaller(device: full.device, width: w, height: h)
                smaller.map(fill)
            }
            return smaller?.texture
        }
    }

    deinit { smaller.map(spares.put) }
}

/// What pictures leave behind for the next ones, shared by all monitors: smaller levels, and the surfaces' GPU mappings,
/// which cost far more to make than to keep. Freed with its last picture once the compositor lets go.
private final class Spares: @unchecked Sendable {
    private let lock = NSLock()
    private var textures: [Smaller] = []
    let mappings: CVMetalTextureCache?

    init(device: MTLDevice) {
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        mappings = cache
    }

    func take(width: Int, height: Int) -> Smaller? {
        lock.withLock {
            textures.lastIndex { $0.texture.width == width && $0.texture.height == height }.map { textures.remove(at: $0) }
        }
    }

    func put(_ texture: Smaller) {
        lock.withLock {
            textures.append(texture)
            if textures.count > Slots.maximum { textures.removeFirst() }
        }
    }
}

/// What makes the picture easier on the eyes. Why, and which values: docs/comfort.md.
public struct Comfort: Equatable, Sendable {
    /// The lightest white, as a share of the glasses' light. 1 changes nothing; below, only bright pages get darker.
    public var white = 1.0
    /// 0 is the monitor's own white, 1 about 5000 K. For those who like it: it does not reduce eye strain.
    public var warmth = 0.0
    /// How much of the room shows through, 0 to `Comfort.clearest`. The glasses only add light, so this takes light from the whole picture.
    public var transparency = 0.0
    /// Beyond this text could no longer be found again in a bright room: 9% of the light is left, which looks about a third as bright.
    public static let clearest = 0.7
    public init(white: Double = 1, warmth: Double = 0, transparency: Double = 0) { self.white = white; self.warmth = warmth; self.transparency = transparency }

    /// Squared, because the eye sees half the light as three quarters as bright: so each step of the slider looks the same.
    public var light: Double { let k = 1 - min(max(transparency, 0), Self.clearest); return k * k }

    fileprivate var tone: SIMD4<Float> {
        let k = Float(min(max(warmth, 0), 1))
        return SIMD4(1, 1 - 0.224 * k, 1 - 0.383 * k, Float(min(max(white, 0.1), 1)))
    }
}

/// Rows of the glasses light up one after another, so a picture drawn for one head leans while the head turns.
/// With this each row is drawn for the head at its own time. Whether the 1S needs it, and from which end it lights, is not known yet.
public struct ScanOut: Equatable, Sendable {
    /// Where the head will be when the last row lights up. `head` is then the one for the first row, so both are
    /// predicted half a scan before and after the moment that was right for the whole picture.
    public var headAtLastRow: simd_quatd
    /// 0 draws everything for the head halfway, 1 corrects fully, −1 is for a panel that lights from the bottom.
    public var strength: Double
    public init(headAtLastRow: simd_quatd, strength: Double) { self.headAtLastRow = headAtLastRow; self.strength = strength }

    /// The heads for the top and the bottom row. The middle row's never depends on the strength.
    public func ends(from first: simd_quatd) -> (top: simd_quatd, bottom: simd_quatd) {
        let middle = simd_slerp(first, headAtLastRow, 0.5), k = min(max(strength, -1), 1)
        let low = simd_slerp(middle, headAtLastRow, abs(k)), high = simd_slerp(middle, first, abs(k))
        return k < 0 ? (low, high) : (high, low)
    }
}

/// Draws up to four monitor pictures for one head pose. Used unchanged by the glasses output,
/// the on-screen preview, the offscreen benchmark and the tests.
public final class Compositor: @unchecked Sendable {
    public static let pixelFormat = MTLPixelFormat.bgra8Unorm_srgb

    public let device: MTLDevice
    public let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let curvedPipeline: MTLRenderPipelineState
    private let notePipeline: MTLRenderPipelineState
    private let halvePipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState

    private let lock = NSLock()
    private var pictures: [Int: Picture] = [:]
    private var spares: Spares
    private var contentVersion = 0
    private var uploads = 0
    /// Slots last drawn from their smaller levels: those of their next picture are made as it comes, not while the head's picture waits.
    private var small: Set<Int> = []

    /// Slot number reserved for the note, so it shares the monitors' upload path.
    private static let noteSlot = -1

    private struct NoteUniform {
        var centre: SIMD2<Float>
        var halfSize: SIMD2<Float>
        var opacity: Float
    }

    private struct PanelUniform {
        var clipFromPanel: simd_float4x4
        var clipFromPanelAtEnd: simd_float4x4
        var tone: SIMD4<Float>
        var size: SIMD2<Float>
        var brightness: Float
        var opacity: Float
        var glow: Float
        var enhance: Float
        var pairs: Int32
        var level: Int32
        var light: Float
    }

    private struct BendUniform {
        var angle: Float
        var columns: Int32
    }

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device else { throw CompositorError.unavailable("no GPU") }
        guard let queue = device.makeCommandQueue() else { throw CompositorError.unavailable("no command queue") }
        self.device = device
        self.queue = queue
        spares = Spares(device: device)
        let library = try device.makeLibrary(source: shaderSource, options: nil)
        let d = MTLRenderPipelineDescriptor()
        d.label = "Monitors"
        d.vertexFunction = library.makeFunction(name: "panel_vertex")
        d.fragmentFunction = library.makeFunction(name: "panel_fragment")
        let c = d.colorAttachments[0]!
        c.pixelFormat = Self.pixelFormat
        c.isBlendingEnabled = true
        c.sourceRGBBlendFactor = .one
        c.sourceAlphaBlendFactor = .one
        c.destinationRGBBlendFactor = .oneMinusSourceAlpha
        c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try device.makeRenderPipelineState(descriptor: d)
        d.label = "Curved monitors"
        d.vertexFunction = library.makeFunction(name: "curved_vertex")
        curvedPipeline = try device.makeRenderPipelineState(descriptor: d)
        d.label = "Note"
        d.vertexFunction = library.makeFunction(name: "note_vertex")
        d.fragmentFunction = library.makeFunction(name: "note_fragment")
        notePipeline = try device.makeRenderPipelineState(descriptor: d)
        d.label = "Halve"
        d.vertexFunction = library.makeFunction(name: "halve_vertex")
        d.fragmentFunction = library.makeFunction(name: "halve_fragment")
        c.isBlendingEnabled = false
        halvePipeline = try device.makeRenderPipelineState(descriptor: d)

        let s = MTLSamplerDescriptor()
        s.minFilter = .linear
        s.magFilter = .linear
        s.mipFilter = .linear
        s.maxAnisotropy = 8
        s.sAddressMode = .clampToEdge
        s.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: s) else { throw CompositorError.unavailable("no sampler") }
        self.sampler = sampler
    }

    // MARK: Pictures

    /// Bumped whenever any picture changes, so a still head and still screens draw nothing.
    public var version: Int { lock.withLock { contentVersion } }
    public var uploadCount: Int { lock.withLock { uploads } }

    /// Takes a captured frame. Its surface is not copied: it is drawn from directly and held until a newer picture has
    /// replaced it and the GPU is done, so each stream needs one buffer more than it would otherwise.
    public func update(slot: Int, pixelBuffer: CVPixelBuffer) {
        let width = CVPixelBufferGetWidth(pixelBuffer), height = CVPixelBufferGetHeight(pixelBuffer)
        let spares = lock.withLock { self.spares }
        guard let mappings = spares.mappings else { return }
        var ref: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, mappings, pixelBuffer, nil, Self.pixelFormat, width, height, 0, &ref)
        guard let ref, let full = CVMetalTextureGetTexture(ref) else { return }
        let picture = Picture(full: full, wrapper: ref, surface: pixelBuffer, spares: spares)
        // Committed before it becomes visible to `draw`, so queue order guarantees it is ready.
        if lock.withLock({ small.contains(slot) }) { _ = levels(of: picture) }
        // The old picture is let go outside the lock.
        let old = lock.withLock { () -> Picture? in
            contentVersion += 1
            uploads += 1
            return pictures.updateValue(picture, forKey: slot)
        }
        withExtendedLifetime(old) {}
    }

    /// They cost as much as drawing the whole view, so only for pictures that are drawn from them.
    private func levels(of picture: Picture) -> MTLTexture? {
        picture.levels { smaller in
            guard let buffer = queue.makeCommandBuffer() else { return }
            buffer.label = "Smaller levels"
            // Render passes only: the driver keeps some 64 MB for each kind of GPU work a process does, so
            // `generateMipmaps` would cost more than all the levels it fills.
            var source = picture.full
            for level in smaller.levels {
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = level
                pass.colorAttachments[0].loadAction = .dontCare
                pass.colorAttachments[0].storeAction = .store
                guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
                encoder.setRenderPipelineState(halvePipeline)
                encoder.setFragmentTexture(source, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                encoder.endEncoding()
                source = level
            }
            buffer.addCompletedHandler { _ in withExtendedLifetime(picture) {} }
            buffer.commit()
        }
    }

    /// Takes a picture drawn by the app itself, for rehearsal and tests.
    public func update(slot: Int, image: CGImage) {
        let w = image.width, h = image.height
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &made)
        guard let made else { return }
        CVPixelBufferLockBaseAddress(made, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(made), width: w, height: h, bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(made), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        // The memory may be used again, and a note has clear corners.
        context?.clear(CGRect(x: 0, y: 0, width: w, height: h))
        context?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        CVPixelBufferUnlockBaseAddress(made, [])
        if context != nil { update(slot: slot, pixelBuffer: made) }
    }

    /// Shows a small picture low in the view, one of its pixels to one glasses pixel.
    public func setNote(_ image: CGImage?) {
        if let image { update(slot: Self.noteSlot, image: image) } else { removePicture(slot: Self.noteSlot) }
    }

    /// How bright the middle of a picture is, 0 to 1. For checks.
    public func brightness(slot: Int) -> Double? {
        guard let b = lock.withLock({ pictures[slot] })?.surface, CVPixelBufferLockBaseAddress(b, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let row = CVPixelBufferGetBytesPerRow(b), at = CVPixelBufferGetHeight(b) / 2 * row + CVPixelBufferGetWidth(b) / 2 * 4
        return CVPixelBufferGetBaseAddress(b).map { Double($0.assumingMemoryBound(to: UInt8.self)[at + 1]) / 255 }
    }

    public func removePicture(slot: Int) {
        let old = lock.withLock { () -> Picture? in
            contentVersion += 1
            return pictures.removeValue(forKey: slot)
        }
        withExtendedLifetime(old) {}
    }

    public func removeAllPictures() {
        var old = lock.withLock { () -> [Int: Picture] in
            contentVersion += 1
            // A new store, so pictures still being drawn do not leave their textures behind here.
            spares = Spares(device: device)
            defer { pictures = [:] }
            return pictures
        }
        old.removeAll()
    }

    // MARK: Drawing

    /// How the text filter reads a picture: how many pairs of pixels each way, and at which of its levels.
    /// Chosen for the whole monitor as seen from straight ahead, so that turning the head never switches it.
    static func reading(pixelsWide: Int, panel: PanelState, optics: Optics) -> (pairs: Int32, level: Int32) {
        var perPixel = Double(pixelsWide) * panel.distance / (panel.width * optics.focal.x), level: Int32 = 0
        while perPixel > 3, level < 8 { perPixel /= 2; level += 1 }
        return (perPixel <= 1.25 ? 3 : perPixel <= 2.3 ? 4 : 5, level)
    }

    /// Steps of 0.7°. A straight step leaves the arc by its angle squared over 8: 0.01 glasses pixels at the top edge.
    static func columns(_ bend: Double) -> Int { max(4, Int((bend / 0.0125).rounded(.up))) }

    /// Encodes one view into `target`. Monitors outside the view cost nothing. `margin`: that many pixels more on each side of it.
    /// `seen`: the part of `target` that can come into view (`PicturePath.seen`); the rest stays background.
    @discardableResult
    public func encode(into target: MTLTexture, buffer: MTLCommandBuffer, panels: [PanelState], head: simd_quatd,
                       optics: Optics, highlighted: Int? = nil, noteOpacity: Double = 0, enhance: Double = 0,
                       scanOut: ScanOut? = nil, comfort: Comfort = Comfort(), background: MTLClearColor = MTLClearColorMake(0, 0, 0, 1), margin: Int = 0, seen: PicturePath.Part? = nil) -> Int {
        let view = optics, optics = Optics(pixelsWide: view.pixelsWide + 2 * margin, pixelsHigh: view.pixelsHigh + 2 * margin, focal: view.focal)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = background
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return 0 }
        encoder.label = "Monitors"
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentSamplerState(sampler, index: 0)
        if let seen { encoder.setScissorRect(MTLScissorRect(x: seen.x, y: seen.y, width: seen.width, height: seen.height)) }
        let ends = scanOut?.ends(from: head) ?? (head, head)
        // The view's first and last rows keep their heads; those of the margin go on beyond them.
        let (top, bottom) = Self.beyond(ends, by: Double(margin) / Double(view.pixelsHigh)), head = simd_slerp(top, bottom, 0.5)
        let atTop = optics.projection() * simd_double4x4(top.inverse), atBottom = optics.projection() * simd_double4x4(bottom.inverse)
        let (current, wereSmall) = lock.withLock { (pictures, small) }
        // Nothing drawn here is handed back for reuse before the GPU is done with it.
        buffer.addCompletedHandler { _ in withExtendedLifetime(current) {} }
        var drawn = 0, isCurved = false
        for panel in panels {
            guard panel.opacity > 0, let picture = current[panel.slot],
                  SpatialScene.visibility(of: panel, head: head, optics: optics) == .visible else { continue }
            let (pairs, level) = Self.reading(pixelsWide: picture.full.width, panel: panel, optics: optics)
            var u = PanelUniform(clipFromPanel: Self.float(atTop * panel.model), clipFromPanelAtEnd: Self.float(atBottom * panel.model),
                                 tone: comfort.tone, size: SIMD2(Float(panel.width), Float(panel.height)),
                                 brightness: Float(panel.brightness), opacity: Float(min(panel.opacity, 1)), glow: panel.slot == highlighted ? 1 : Float(panel.glow),
                                 enhance: Float(enhance), pairs: pairs, level: level, light: Float(comfort.light))
            encoder.setVertexBytes(&u, length: MemoryLayout<PanelUniform>.stride, index: 0)
            encoder.setFragmentBytes(&u, length: MemoryLayout<PanelUniform>.stride, index: 0)
            encoder.setFragmentTexture(picture.full, index: 0)
            // Text enhancement reads one level only, for most monitors the picture itself.
            let isSmall = enhance <= 0 || level > 0
            if isSmall != wereSmall.contains(panel.slot) { lock.withLock { if isSmall { small.insert(panel.slot) } else { small.remove(panel.slot) } } }
            encoder.setFragmentTexture(isSmall ? levels(of: picture) : picture.full, index: 1)
            if panel.isCurved != isCurved {
                isCurved = panel.isCurved
                encoder.setRenderPipelineState(isCurved ? curvedPipeline : pipeline)
            }
            // Two corners for each edge between the shader's 32 bands.
            if isCurved {
                var b = BendUniform(angle: Float(panel.bend), columns: Int32(Self.columns(panel.bend)))
                encoder.setVertexBytes(&b, length: MemoryLayout<BendUniform>.stride, index: 1)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 66, instanceCount: Int(b.columns))
            } else { encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 66) }
            drawn += 1
        }
        if noteOpacity > 0, let note = current[Self.noteSlot]?.full {
            // Snapped to whole pixels, so its text stays sharp.
            let w = Float(optics.pixelsWide), h = Float(optics.pixelsHigh)
            let left = ((w - Float(note.width)) / 2).rounded(), top = (Float(margin) + Float(view.pixelsHigh) * 0.86 - Float(note.height) / 2).rounded()
            var u = NoteUniform(centre: SIMD2((left + Float(note.width) / 2) / w * 2 - 1, 1 - (top + Float(note.height) / 2) / h * 2),
                                halfSize: SIMD2(Float(note.width) / w, Float(note.height) / h), opacity: Float(noteOpacity))
            encoder.setRenderPipelineState(notePipeline)
            encoder.setVertexBytes(&u, length: MemoryLayout<NoteUniform>.stride, index: 0)
            encoder.setFragmentBytes(&u, length: MemoryLayout<NoteUniform>.stride, index: 0)
            encoder.setFragmentTexture(note, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.endEncoding()
        return drawn
    }

    private static func beyond(_ e: (top: simd_quatd, bottom: simd_quatd), by share: Double) -> (simd_quatd, simd_quatd) {
        let turn = e.top.inverse * e.bottom, sine = simd_length(turn.imag)
        guard share > 0, sine > 1e-9 else { return e }
        let more = simd_quatd(angle: 2 * atan2(sine, turn.real) * share, axis: turn.imag / sine)
        return (e.top * more.inverse, e.bottom * more)
    }

    private static func float(_ m: simd_double4x4) -> simd_float4x4 {
        simd_float4x4(SIMD4<Float>(m.columns.0), SIMD4<Float>(m.columns.1), SIMD4<Float>(m.columns.2), SIMD4<Float>(m.columns.3))
    }

    public func makeOffscreenTarget(optics: Optics) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.pixelFormat, width: optics.pixelsWide, height: optics.pixelsHigh, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        return device.makeTexture(descriptor: d)
    }

    public static func image(from texture: MTLTexture) -> CGImage? {
        let w = texture.width, h = texture.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        texture.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: info),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
