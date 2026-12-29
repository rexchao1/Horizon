import Darwin
import Foundation
import HorizonCore
import QuartzCore
import simd

/// Latest head pose, written by the network thread and read by the render thread.
public final class PoseStore: @unchecked Sendable {
    private let lock = NSLock()
    private var tracker = HeadTracker()
    private var clock = SampleClock()
    private var predictor = HeadPredictor()
    private var calibration: GlassesCalibration?
    private var lead = 0.0
    private var arrival: CFTimeInterval = 0
    private var judge = PictureJudge()
    private var motion: (@Sendable (Double, SIMD3<Double>) -> Void)?
    private var lastMotion = 0.0
    /// The raw motion, only for tuning the prediction and only when asked for with HORIZON_RECORD_MOTION=file:
    /// eight little-endian doubles a sample (time, gyro, accelerometer, temperature), ten minutes at most.
    private var recording: [Double]? = ProcessInfo.processInfo.environment["HORIZON_RECORD_MOTION"] == nil ? nil : []

    public init() {}

    /// Angular velocity about a hundred times a second, on the network thread, for gestures.
    public func onMotion(_ handler: (@Sendable (_ time: Double, _ radiansPerSecond: SIMD3<Double>) -> Void)?) { lock.withLock { motion = handler } }

    public func ingest(_ samples: [IMUSample], at time: CFTimeInterval) {
        guard !samples.isEmpty else { return }
        let (handler, due) = lock.withLock { () -> ((@Sendable (Double, SIMD3<Double>) -> Void)?, [(Double, SIMD3<Double>)]) in
            var due: [(Double, SIMD3<Double>)] = []
            for s in samples {
                tracker.add(s)
                let host = clock.toHost(s.time, arrived: time)
                predictor.add(tracker.orientation, tracker.rate, host)
                judge.really(tracker.orientation, at: host, speed: tracker.angularSpeed)
                if motion != nil, abs(s.time - lastMotion) >= 0.0095 {
                    lastMotion = s.time
                    due.append((s.time, tracker.angularVelocity))
                }
            }
            arrival = time
            if let n = recording?.count, n < 8 * 600_000 {
                for s in samples { recording! += [s.time, s.gyro.x, s.gyro.y, s.gyro.z, s.accel.x, s.accel.y, s.accel.z, s.temperature] }
            }
            return (motion, due)
        }
        if let handler { for (t, v) in due { handler(t, v) } }
    }

    /// Where the head will be when light from a frame shown at `time` leaves the glasses, `displayLead` later.
    public func orientation(at time: CFTimeInterval) -> simd_quatd { lock.withLock { predictor.predict(time + lead) ?? tracker.orientation } }
    /// Seconds from the moment macOS calls a frame shown to the middle of its light: half the panel's own
    /// scan and whatever the glasses add. It cannot be read from them; see docs/decisions.md.
    public var displayLead: Double { get { lock.withLock { lead } } set { lock.withLock { lead = min(max(newValue, 0), 0.05) } } }
    public func recenter() { lock.withLock { tracker.recenter(); predictor.reset() } }
    public func calibrate(_ c: GlassesCalibration) { lock.withLock { calibration = c; tracker.calibrate(c); predictor.reset() } }
    public func reset() {
        lock.withLock {
            tracker = HeadTracker()
            if let calibration { tracker.calibrate(calibration) }
            predictor.reset()
            clock.reset()
            arrival = 0
        }
    }
    /// A picture drawn for `head` appeared at `time`.
    public func drew(_ head: simd_quatd, shown time: CFTimeInterval) { lock.withLock { judge.drew(head, lit: time + lead) } }
    /// How well pictures have stayed in place since the last call.
    public func takeScore() -> PictureJudge.Score { lock.withLock { defer { judge.startOver() }; return judge.score } }
    public func saveRecording() {
        guard let path = ProcessInfo.processInfo.environment["HORIZON_RECORD_MOTION"],
              let r = lock.withLock({ () -> [Double]? in defer { recording = [] }; return recording }), !r.isEmpty else { return }
        try? r.withUnsafeBytes { Data($0) }.write(to: URL(fileURLWithPath: path + "-\(Int(Date().timeIntervalSince1970)).f64"))
    }
    public var isReady: Bool { lock.withLock { tracker.isReady } }
    public var age: CFTimeInterval { lock.withLock { arrival == 0 ? .infinity : CACurrentMediaTime() - arrival } }
    /// rad/s about the head's own axes. Zero when the motion has stopped coming, so nothing is predicted from it.
    public var angularVelocity: SIMD3<Double> { lock.withLock { CACurrentMediaTime() - arrival < 0.1 ? tracker.angularVelocity : .zero } }
    public var speed: Double { lock.withLock { tracker.angularSpeed } }
}

/// Reads the One series motion stream. It only connects and reads: no command is ever sent.
public final class GlassesLink: @unchecked Sendable {
    public enum Status: Equatable, Sendable {
        case off, noNetwork, connecting, streaming
        case failed(String)
    }

    public static let host = "169.254.2.1"
    public static let port: UInt16 = 52998
    private let store: PoseStore
    private let lock = NSLock()
    private var generation = 0
    private var state = Status.off
    private var counters = IMUStreamParser.Counters()
    private var nodTo = 0.0
    private var refused = false

    public init(store: PoseStore) { self.store = store }
    public var status: Status { lock.withLock { state } }
    /// The glasses' network is there, but macOS lets nothing through: Local Network is off for Horizon, or macOS takes it for another app.
    public var isRefused: Bool { lock.withLock { refused } }
    public var statistics: IMUStreamParser.Counters { lock.withLock { counters } }

    /// The Mac's end of the glasses' USB network link. Without one, connecting would send
    /// packets out of Wi-Fi, so Horizon does not try.
    public static func interface() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        for i in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let p = i?.pointee, let a = p.ifa_addr, a.pointee.sa_family == UInt8(AF_INET) else { continue }
            let address = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            if address >> 8 == 0xA9FE02 { return String(cString: p.ifa_name) }
        }
        return nil
    }

    public func start() {
        let mine = lock.withLock { () -> Int in
            generation += 1
            state = .connecting
            counters = .init()
            return generation
        }
        if let s = Displays.standIn { return s.motion(store, true) }
        let thread = Thread { [weak self] in self?.run(mine) }
        thread.name = "Horizon motion"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    public func stop() { Displays.standIn?.motion(store, false); lock.withLock { generation += 1; state = .off } }

    private func isCurrent(_ g: Int) -> Bool { lock.withLock { generation == g } }
    private func set(_ s: Status, _ g: Int) { lock.withLock { if generation == g { state = s } } }

    /// For "still": where the head should turn, in degrees up, in about 0.3 s.
    public func nod(to pitch: Double) { lock.withLock { nodTo = pitch } }

    /// A head that rests, and nods when told to.
    private func rest(_ g: Int) {
        set(.streaming, g)
        let began = CACurrentMediaTime()
        var i = 0, pitch = 0.0, speed = 0.0
        while isCurrent(g) {
            let now = CACurrentMediaTime(), goal = lock.withLock { nodTo } * .pi / 180
            var samples: [IMUSample] = []
            while Double(i) / 1000 <= now - began {
                // A spring without overshoot.
                speed += ((goal - pitch) * 225 - speed * 30) * 0.001
                pitch += speed * 0.001
                samples.append(IMUSample(time: began + Double(i) / 1000, gyro: SIMD3(speed, 0, 0), accel: SIMD3(0, -cos(pitch), sin(pitch)) * 9.81, temperature: 40))
                i += 1
            }
            store.ingest(samples, at: now)
            Thread.sleep(forTimeInterval: 0.001)
        }
    }

    /// For testing without a head: HORIZON_REPLAY_MOTION=recording.f64 (or "still") plays that instead of listening to the glasses.
    private func replay(_ g: Int, _ url: URL) {
        if url.lastPathComponent == "still" { return rest(g) }
        guard let samples = try? Recording.read(url), let first = samples.first else { return set(.failed("The recording cannot be read."), g) }
        set(.streaming, g)
        let began = CACurrentMediaTime()
        var i = 0
        while isCurrent(g), i < samples.count {
            let now = CACurrentMediaTime(), from = i
            while i < samples.count, samples[i].time - first.time <= now - began { i += 1 }
            if i > from {
                store.ingest(samples[from..<i].map { var s = $0; s.time += began - first.time; return s }, at: now)
                lock.withLock { counters.imu += i - from }
            }
            Thread.sleep(forTimeInterval: 0.001)
        }
        set(.failed("The recording has ended."), g)
    }

    private func run(_ g: Int) {
        if let path = ProcessInfo.processInfo.environment["HORIZON_REPLAY_MOTION"] { return replay(g, URL(fileURLWithPath: path)) }
        var wait = 0.25
        while isCurrent(g) {
            if let interface = Self.interface() {
                do {
                    try read(g, interface: interface) { wait = 0.25 }
                } catch { set(.failed(error.localizedDescription), g) }
            } else {
                set(.noNetwork, g)
            }
            Thread.sleep(forTimeInterval: wait)
            wait = min(wait * 2, 4)
        }
    }

    private func read(_ g: Int, interface: String, onData: () -> Void) throws {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { throw SystemError("No socket.") }
        defer { close(s) }
        var on: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &on, 4)
        var seconds: Int32 = 2
        setsockopt(s, IPPROTO_TCP, TCP_CONNECTIONTIMEOUT, &seconds, 4)
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        // Never leaves by another interface.
        var index = if_nametoindex(interface)
        setsockopt(s, IPPROTO_IP, IP_BOUND_IF, &index, 4)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = Self.port.bigEndian
        inet_pton(AF_INET, Self.host, &address.sin_addr)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        let why = errno
        lock.withLock { if generation == g { refused = connected != 0 && why == EHOSTUNREACH } }
        guard connected == 0 else { throw SystemError("Cannot reach the glasses: \(String(cString: strerror(why))).") }

        var parser = IMUStreamParser()
        var bytes = [UInt8](repeating: 0, count: 16384)
        while isCurrent(g) {
            let n = recv(s, &bytes, bytes.count, 0)
            guard n > 0 else { throw SystemError(n == 0 ? "The glasses closed the motion stream." : "The motion stream stopped.") }
            let samples = parser.append(bytes[0..<n])
            guard !samples.isEmpty else { continue }
            store.ingest(samples, at: CACurrentMediaTime())
            onData()
            let c = parser.counters
            lock.withLock {
                guard generation == g else { return }
                state = .streaming
                counters = c
            }
        }
    }
}
