import Darwin
import Foundation

/// CPU used by this process, as a percentage of one core, between two readings.
public struct ProcessLoad {
    private var cpu = Self.cpuSeconds()
    private var wall = ProcessInfo.processInfo.systemUptime
    public init() {}

    static func cpuSeconds() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return s(u.ru_utime) + s(u.ru_stime)
    }

    public mutating func percentSinceLast() -> Double {
        let c = Self.cpuSeconds(), w = ProcessInfo.processInfo.systemUptime
        defer { cpu = c; wall = w }
        return w > wall ? (c - cpu) / (w - wall) * 100 : 0
    }

    public static func residentMegabytes() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return r == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}
