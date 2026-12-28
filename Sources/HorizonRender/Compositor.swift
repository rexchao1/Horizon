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

/// Keeps a captured frame alive until the GPU has read it.
private struct Held: @unchecked Sendable {
    let texture: CVMetalTexture
    let buffer: CVPixelBuffer
}

/// Draws up to four monitor pictures for one head pose. Used unchanged by the glasses output,
/// the on-screen preview, the offscreen benchmark and the tests.
public final class Compositor: @unchecked Sendable {
    public static let pixelFormat = MTLPixelFormat.bgra8Unorm_srgb

    public let device: MTLDevice
    public let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let notePipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private var cache: CVMetalTextureCache?

    private let lock = NSLock()
    private var textures: [Int: MTLTexture] = [:]
    private var spare: [Int: MTLTexture] = [:]
    private var contentVersion = 0
    private var uploads = 0

    /// Slot number reserved for the note, so it shares the monitors' upload path.
    private static let noteSlot = -1

    private struct NoteUniform {
        var centre: SIMD2<Float>
        var halfSize: SIMD2<Float>
        var opacity: Float
    }

    private struct PanelUniform {
        var clipFromPanel: simd_float4x4
        var size: SIMD2<Float>
        var brightness: Float
        var glow: Float
    }

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device else { throw CompositorError.unavailable("no GPU") }
        guard let queue = device.makeCommandQueue() else { throw CompositorError.unavailable("no command queue") }
        self.device = device
        self.queue = queue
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
        d.label = "Note"
        d.vertexFunction = library.makeFunction(name: "note_vertex")
        d.fragmentFunction = library.makeFunction(name: "note_fragment")
        notePipeline = try device.makeRenderPipelineState(descriptor: d)

        let s = MTLSamplerDescriptor()
        s.minFilter = .linear
        s.magFilter = .linear
        s.mipFilter = .linear
        s.maxAnisotropy = 8
        s.sAddressMode = .clampToEdge
        s.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: s) else { throw CompositorError.unavailable("no sampler") }
        self.sampler = sampler
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
    }

    // MARK: Pictures

    /// Bumped whenever any picture changes, so a still head and still screens draw nothing.
    public var version: Int { lock.withLock { contentVersion } }
    public var uploadCount: Int { lock.withLock { uploads } }

    /// Takes a captured frame. The captured surface is only read by the GPU, never by the CPU.
    /// Pictures alternate between two textures, so a frame being drawn is never overwritten.
    public func update(slot: Int, pixelBuffer: CVPixelBuffer) {
        guard let cache else { return }
        var ref: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, pixelBuffer, nil, Self.pixelFormat,
                                                  CVPixelBufferGetWidth(pixelBuffer), CVPixelBufferGetHeight(pixelBuffer), 0, &ref)
        guard let ref, let source = CVMetalTextureGetTexture(ref) else { return }
        let held = Held(texture: ref, buffer: pixelBuffer)
        copy(source, to: slot) { _ in withExtendedLifetime(held) {} }
    }

    /// Takes a picture drawn by the app itself, for rehearsal and tests.
    public func update(slot: Int, image: CGImage) {
        let w = image.width, h = image.height
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.pixelFormat, width: w, height: h, mipmapped: false)
        d.storageMode = .shared
        guard let source = device.makeTexture(descriptor: d),
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        source.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: context.data!, bytesPerRow: w * 4)
        copy(source, to: slot) { _ in }
    }

    private func copy(_ source: MTLTexture, to slot: Int, done: @escaping @Sendable (MTLCommandBuffer) -> Void) {
        guard let buffer = queue.makeCommandBuffer(), let blit = buffer.makeBlitCommandEncoder() else { return }
        buffer.label = "Monitor picture"
        let target = lock.withLock { () -> MTLTexture? in
            if let t = spare.removeValue(forKey: slot), t.width == source.width, t.height == source.height { return t }
            return nil
        } ?? makeTexture(width: source.width, height: source.height)
        guard let target else { blit.endEncoding(); return }
        blit.copy(from: source, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: source.width, height: source.height, depth: 1),
                  to: target, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
        blit.generateMipmaps(for: target)
        blit.endEncoding()
        buffer.addCompletedHandler(done)
        // Committed before it becomes visible to `draw`, so queue order guarantees it is ready.
        buffer.commit()
        lock.withLock {
            if let old = textures[slot] { spare[slot] = old }
            textures[slot] = target
            contentVersion += 1
            uploads += 1
        }
    }

    private func makeTexture(width: Int, height: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.pixelFormat, width: width, height: height, mipmapped: true)
        d.storageMode = .private
        d.usage = .shaderRead
        return device.makeTexture(descriptor: d)
    }

    /// Shows a small picture low in the view, one of its pixels to one glasses pixel.
    public func setNote(_ image: CGImage?) {
        if let image { update(slot: Self.noteSlot, image: image) } else { removePicture(slot: Self.noteSlot) }
    }

    public func removePicture(slot: Int) {
        lock.withLock {
            textures[slot] = nil
            spare[slot] = nil
            contentVersion += 1
        }
    }

    public func removeAllPictures() {
        lock.withLock {
            textures.removeAll()
            spare.removeAll()
            contentVersion += 1
        }
        if let cache { CVMetalTextureCacheFlush(cache, 0) }
    }

    // MARK: Drawing

    /// Encodes one view into `target`. Monitors outside the view cost nothing.
    @discardableResult
    public func encode(into target: MTLTexture, buffer: MTLCommandBuffer, panels: [PanelState], head: simd_quatd,
                       optics: Optics, highlighted: Int? = nil, noteOpacity: Double = 0, background: MTLClearColor = MTLClearColorMake(0, 0, 0, 1)) -> Int {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = background
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return 0 }
        encoder.label = "Monitors"
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentSamplerState(sampler, index: 0)
        let clipFromWorld = optics.projection() * simd_double4x4(head.inverse)
        let current = lock.withLock { textures }
        var drawn = 0
        for panel in panels {
            guard let texture = current[panel.slot],
                  SpatialScene.visibility(of: panel, head: head, optics: optics) == .visible else { continue }
            var u = PanelUniform(clipFromPanel: Self.float(clipFromWorld * panel.model),
                                 size: SIMD2(Float(panel.width), Float(panel.height)),
                                 brightness: Float(panel.brightness), glow: panel.slot == highlighted ? 1 : 0)
            encoder.setVertexBytes(&u, length: MemoryLayout<PanelUniform>.stride, index: 0)
            encoder.setFragmentBytes(&u, length: MemoryLayout<PanelUniform>.stride, index: 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            drawn += 1
        }
        if noteOpacity > 0, let note = current[Self.noteSlot] {
            // Snapped to whole pixels, so its text stays sharp.
            let w = Float(optics.pixelsWide), h = Float(optics.pixelsHigh)
            let left = ((w - Float(note.width)) / 2).rounded(), top = (h * 0.86 - Float(note.height) / 2).rounded()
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
