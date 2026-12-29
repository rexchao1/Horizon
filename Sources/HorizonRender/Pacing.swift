import Darwin
import Foundation
import Metal

/// Ways to get pictures out on time that are being compared on the glasses (docs/decisions.md 1). All off by default.
public struct Pacing: Sendable {
    /// Whether the layer may bypass WindowServer's own drawing. `sync`: with the layer's synchronising, so without tearing.
    public enum Direct: String, Sendable { case off = "0", on = "1", sync }
    public var direct = Direct.off
    /// The output thread is scheduled ahead of ordinary ones and wakes when it asked to.
    public var realtime = false
    /// The GPU gets something to do shortly before each picture, so that it is awake for it.
    public var warm = false
    /// The picture is given to macOS with the time of its refresh, not "as soon as possible".
    public var timed = false

    public init(_ environment: [String: String]) {
        direct = environment["HORIZON_DIRECT"].flatMap(Direct.init) ?? .off
        realtime = environment["HORIZON_REALTIME"] == "1"
        warm = environment["HORIZON_WARM"] == "1"
        timed = environment["HORIZON_TIMED"] == "1"
    }
    /// The picture waits for the refresh, so how late it appears no longer says how early it was ready.
    var waitsForRefresh: Bool { direct == .sync || timed }

    /// The next `margin`, after a picture appeared `off` seconds after its refresh.
    func adapted(_ margin: Double, off: Double, period: Double) -> Double {
        if waitsForRefresh {
            // Holds still when one in a hundred is late. No more than 6 ms: that is the delay we have without this.
            return min(max(margin + (off > 0.001 ? 2e-4 : -2e-6), 0.0015), min(0.006, period - 0.0005))
        }
        // Creeps to the middle of what happens: pictures appearing at the refresh, half of them just after.
        return min(max(margin + (off > 0.0002 ? 1e-5 : -1e-5), direct == .off ? 0.003 : 0.001), period - 0.0005)
    }

    public static let current = Pacing(ProcessInfo.processInfo.environment)

    private static let ticksPerSecond: Double = {
        var b = mach_timebase_info_data_t()
        mach_timebase_info(&b)
        return 1e9 * Double(b.denom) / Double(b.numer)
    }()

    /// Until a time as `CACurrentMediaTime` counts it, which is mach_absolute_time in seconds.
    static func wait(until time: Double) { mach_wait_until(UInt64(max(0, time) * ticksPerSecond)) }

    /// Real-time scheduling for the calling thread, as Apple's TN2169 describes. A picture takes it about 0.1 ms.
    static func makeRealtime(period: Double) -> Bool {
        var p = thread_time_constraint_policy_data_t(period: UInt32(period * ticksPerSecond), computation: UInt32(0.0005 * ticksPerSecond),
                                                     constraint: UInt32(0.002 * ticksPerSecond), preemptible: 1)
        let count = mach_msg_type_number_t(MemoryLayout.size(ofValue: p) / MemoryLayout<integer_t>.size)
        return withUnsafeMutablePointer(to: &p) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_policy_set(pthread_mach_thread_np(pthread_self()), thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), $0, count) == KERN_SUCCESS
            }
        }
    }
}

/// Keeps the GPU from sleeping and slowing down between pictures. There is no public way to ask for that, so it draws
/// something nobody sees. A render pass, not compute, for the reason given in `Compositor.update`.
final class Warmer {
    /// How long before a picture it begins.
    static let lead = 0.0015
    private let queue: MTLCommandQueue, pipeline: MTLRenderPipelineState, target: MTLTexture
    var rounds: UInt32

    init?(device: MTLDevice, rounds: UInt32 = 200) {
        self.rounds = rounds
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        vertex float4 warm_vertex(uint i [[vertex_id]]) { return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); }
        fragment float4 warm_fragment(float4 p [[position]], constant uint &rounds [[buffer(0)]]) {
            float4 v = p * 0.001;
            for (uint i = 0; i < rounds; i++) v = fract(v.yzwx * 1.37 + sin(v));
            return v;
        }
        """
        let d = MTLRenderPipelineDescriptor()
        d.colorAttachments[0].pixelFormat = .bgra8Unorm
        let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 128, height: 128, mipmapped: false)
        t.usage = .renderTarget
        t.storageMode = .private
        guard let library = try? device.makeLibrary(source: source, options: nil) else { return nil }
        d.vertexFunction = library.makeFunction(name: "warm_vertex")
        d.fragmentFunction = library.makeFunction(name: "warm_fragment")
        guard let queue = device.makeCommandQueue(), let pipeline = try? device.makeRenderPipelineState(descriptor: d),
              let target = device.makeTexture(descriptor: t) else { return nil }
        (self.queue, self.pipeline, self.target) = (queue, pipeline, target)
    }

    @discardableResult func run() -> MTLCommandBuffer? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let buffer = queue.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        buffer.label = "Horizon warm"
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&rounds, length: 4, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.commit()
        return buffer
    }
}
