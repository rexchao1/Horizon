// Adapted in part from Pocket XR for Mac (GPL-3.0), https://github.com/pocket-xr/pocket-xr-mac at 1231572.
// Changed for Horizon, December 2026.
import Foundation
import IOKit

public struct USBDevice: Equatable, Sendable {
    public var vendor: Int
    public var product: Int
    public var name: String

    public init(vendor: Int, product: Int, name: String = "") {
        self.vendor = vendor
        self.product = product
        self.name = name
    }
}

/// Finds the glasses on USB by reading the IO registry. No device is ever opened, so no root is needed.
public enum GlassesUSB {
    public static let vendor = 0x3318

    /// Ids adapted from Pocket XR for Mac (GPL-3.0). The 1S's are not yet confirmed on hardware.
    public enum Model: String, CaseIterable, Sendable {
        case oneS = "XREAL 1S"
        case one = "XREAL One"
        case onePro = "XREAL One Pro"
        case oneProPlus = "XREAL One Pro+"

        public var name: String { rawValue }
        var products: Set<Int> {
            switch self {
            case .oneS: [0x043D, 0x043E]
            case .one: [0x0437, 0x0438]
            case .onePro: [0x0435, 0x0436]
            case .oneProPlus: [0x0443, 0x0444]
            }
        }
    }

    public static func model(of device: USBDevice) -> Model? {
        guard device.vendor == vendor else { return nil }
        return Model.allCases.first { $0.products.contains(device.product) }
    }

    public static func find(in devices: [USBDevice]) -> Model? { devices.lazy.compactMap(model).first }

    public static func connected() -> Model? { find(in: devices()) }

    public static func devices() -> [USBDevice] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var out: [USBDevice] = []
        while case let device = IOIteratorNext(iterator), device != 0 {
            defer { IOObjectRelease(device) }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(device, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            guard let vendor = property("idVendor") as? Int, let product = property("idProduct") as? Int else { continue }
            out.append(USBDevice(vendor: vendor, product: product, name: property("USB Product Name") as? String ?? ""))
        }
        return out
    }
}
