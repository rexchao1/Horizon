import Foundation
import IOKit

/// What the graphics chip does and for whom, read without a password: `powermetrics` needs one, the driver's own books do not.
/// GPU time is kept by the driver for every process. Energy comes from the chip's meters through IOReport, a private library: nil without it.
struct GPUBooks {
    /// Seconds of GPU time so far, by process: "pid name".
    static func seconds() -> [String: Double] {
        var out: [String: Double] = [:], services: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &services) == KERN_SUCCESS else { return out }
        defer { IOObjectRelease(services) }
        while case let gpu = IOIteratorNext(services), gpu != 0 {
            defer { IOObjectRelease(gpu) }
            var clients: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(gpu, kIOServicePlane, &clients) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(clients) }
            while case let c = IOIteratorNext(clients), c != 0 {
                defer { IOObjectRelease(c) }
                func read(_ k: String) -> Any? { IORegistryEntryCreateCFProperty(c, k as CFString, nil, 0)?.takeRetainedValue() }
                guard let who = read("IOUserClientCreator") as? String, let use = read("AppUsage") as? [[String: Any]] else { continue }
                out[who.replacingOccurrences(of: "pid ", with: "").replacingOccurrences(of: ",", with: ""), default: 0]
                    += use.reduce(0) { $0 + (($1["accumulatedGPUTime"] as? NSNumber)?.doubleValue ?? 0) / 1e9 }
            }
        }
        return out
    }
}

/// The chip's energy meters.
final class EnergyMeter {
    private typealias Copy = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFMutableDictionary>?
    private typealias Subscribe = @convention(c) (UnsafeRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> Unmanaged<CFTypeRef>?
    private typealias Sample = @convention(c) (CFTypeRef, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias Number = @convention(c) (CFDictionary, Int32) -> Int64
    private typealias Text = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private let subscription: CFTypeRef, channels: CFMutableDictionary, sample: Sample, number: Number, name: Text, unit: Text

    init?() {
        guard let lib = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW) else { return nil }
        func f<T>(_ n: String, _: T.Type) -> T? { dlsym(lib, n).map { unsafeBitCast($0, to: T.self) } }
        guard let copy = f("IOReportCopyChannelsInGroup", Copy.self), let subscribe = f("IOReportCreateSubscription", Subscribe.self),
              let sample = f("IOReportCreateSamples", Sample.self), let number = f("IOReportSimpleGetIntegerValue", Number.self),
              let name = f("IOReportChannelGetChannelName", Text.self), let unit = f("IOReportChannelGetUnitLabel", Text.self),
              let all = copy("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue() else { return nil }
        var got: Unmanaged<CFMutableDictionary>?
        guard let s = subscribe(nil, all, &got, 0, nil)?.takeRetainedValue(), let channels = got?.takeRetainedValue() else { return nil }
        (subscription, self.channels, self.sample, self.number, self.name, self.unit) = (s, channels, sample, number, name, unit)
    }

    /// Joules so far, by meter.
    func joules() -> [String: Double] {
        guard let s = sample(subscription, channels, nil)?.takeRetainedValue() as NSDictionary?, let list = s["IOReportChannels"] as? [NSDictionary] else { return [:] }
        var out: [String: Double] = [:]
        for c in list {
            let n = (name(c)?.takeUnretainedValue() as String?) ?? "", u = ((unit(c)?.takeUnretainedValue() as String?) ?? "").trimmingCharacters(in: .whitespaces)
            out[n, default: 0] += Double(number(c, 0)) * (u == "mJ" ? 1e-3 : u == "uJ" ? 1e-6 : u == "nJ" ? 1e-9 : 0)
        }
        return out
    }
}

/// Who uses the GPU and the processor right now, without a password and changing nothing. `scripts/load.sh` runs it around the app.
///
///     horizon-probe load [--seconds N]
enum Load {
    static func main() {
        let seconds = option("seconds").flatMap(Double.init) ?? 8, meter = EnergyMeter()
        let (g0, c0, e0, t0) = (GPUBooks.seconds(), processor(), meter?.joules() ?? [:], ProcessInfo.processInfo.systemUptime)
        Thread.sleep(forTimeInterval: seconds)
        let (g1, c1, e1, t1) = (GPUBooks.seconds(), processor(), meter?.joules() ?? [:], ProcessInfo.processInfo.systemUptime)
        func busiest(_ a: [String: Double], _ b: [String: Double]) -> String {
            let used = b.map { ($0.key, ($0.value - (a[$0.key] ?? 0)) / (t1 - t0) * 100) }.sorted { $0.1 > $1.1 }
            // The first five, and ours wherever they stand.
            return used.enumerated().filter { $0.offset < 5 && $0.element.1 > 0.05 || $0.element.0.hasSuffix(" Horizon") || $0.element.0.hasSuffix(" WindowServer") || $0.element.0.hasSuffix(" replayd") }
                .map { "\($0.element.0) \(f($0.element.1, 1))%" }.joined(separator: ", ")
        }
        print("GPU time   \(busiest(g0, g1))")
        print("processor  \(busiest(c0, c1))   (100% is one core)")
        func watts(_ n: String) -> String { e1[n].map { f(($0 - (e0[n] ?? 0)) / (t1 - t0), 2) + " W" } ?? "not known" }
        print("energy     GPU \(watts("GPU Energy"))   (everything on this Mac)")
    }

    /// Seconds of processor time so far. `ps` may read other users' processes, we may not.
    private static func processor() -> [String: Double] {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "pid=,time=,comm="]
        p.standardOutput = pipe
        guard (try? p.run()) != nil else { return [:] }
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        var out: [String: Double] = [:]
        for l in text.split(separator: "\n") {
            let x = l.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard x.count == 3 else { continue }
            out["\(x[0]) \(x[2].split(separator: "/").last ?? "")"] = x[1].split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }
        }
        return out
    }
}
