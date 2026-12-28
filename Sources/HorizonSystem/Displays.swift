import AppKit
import CoreGraphics
import CVirtualDisplay
import HorizonCore
import IOKit

/// Read-only facts about the displays macOS sees.
public enum Displays {
    public static var horizonVendor: UInt32 { HZVirtualDisplayVendor }

    public static func online() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(32, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    public static func screen(for id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
    }

    public static func facts() -> [DisplayFacts] {
        online().map { id in
            let mode = CGDisplayCopyDisplayMode(id)
            return DisplayFacts(id: id, name: screen(for: id)?.localizedName ?? productName(of: id) ?? "Display \(id)", vendor: CGDisplayVendorNumber(id),
                                pixelsWide: mode?.pixelWidth ?? 0, pixelsHigh: mode?.pixelHeight ?? 0,
                                refreshRate: mode?.refreshRate ?? 0, isBuiltIn: CGDisplayIsBuiltin(id) != 0,
                                isHorizon: CGDisplayVendorNumber(id) == horizonVendor)
        }
    }

    /// The name the display gives itself. AppKit leaves out mirrored displays, and glasses often start mirrored.
    static func productName(of id: CGDirectDisplayID) -> String? {
        var all: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebuffer"), &all) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(all) }
        while case let service = IOIteratorNext(all), service != 0 {
            defer { IOObjectRelease(service) }
            guard let a = IORegistryEntryCreateCFProperty(service, "DisplayAttributes" as CFString, nil, 0)?.takeRetainedValue() as? [String: Any],
                  let product = a["ProductAttributes"] as? [String: Any],
                  (product["LegacyManufacturerID"] as? NSNumber)?.uint32Value == CGDisplayVendorNumber(id),
                  (product["ProductID"] as? NSNumber)?.uint32Value == CGDisplayModelNumber(id) else { continue }
            return product["ProductName"] as? String
        }
        return nil
    }

    public static func modes(of id: CGDirectDisplayID) -> [String] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []
        var seen = Set<String>()
        return modes.map { "\($0.pixelWidth)x\($0.pixelHeight) px (\($0.width)x\($0.height) pt) @\(Int($0.refreshRate.rounded()))" }
            .filter { seen.insert($0).inserted }
    }

    /// Everything that must be the same after a session as before it.
    public struct Snapshot: Equatable, CustomStringConvertible {
        public struct Entry: Equatable {
            public var id: CGDirectDisplayID
            public var bounds: CGRect
            public var mode: String
            public var mirrors: CGDirectDisplayID
        }
        public var main: CGDirectDisplayID
        public var entries: [Entry]
        public var description: String {
            entries.map { "  \($0.id == main ? "*" : " ")\($0.id)  \($0.bounds)  \($0.mode)\($0.mirrors == 0 ? "" : "  mirrors \($0.mirrors)")" }.joined(separator: "\n")
        }
    }

    public static func snapshot() -> Snapshot {
        Snapshot(main: CGMainDisplayID(), entries: online().sorted().map { id in
            let m = CGDisplayCopyDisplayMode(id)
            return .init(id: id, bounds: CGDisplayBounds(id),
                         mode: m.map { "\($0.pixelWidth)x\($0.pixelHeight)@\($0.refreshRate)" } ?? "?", mirrors: CGDisplayMirrorsDisplay(id))
        })
    }

    static func offers(_ id: CGDirectDisplayID) -> ([CGDisplayMode], [ModeOffer]) {
        // Without this option macOS leaves out the 2x modes.
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] ?? []).filter { $0.isUsableForDesktopGUI() }
        return (modes, modes.map { ModeOffer(width: $0.width, height: $0.height, pixelWidth: $0.pixelWidth, refreshRate: $0.refreshRate) })
    }

    /// One change to several displays at once, so the screens blink once. `.forAppOnly` means
    /// WindowServer undoes it when the process ends, including after a crash.
    public struct Change {
        public var origins: [CGDirectDisplayID: CGPoint] = [:]
        public var modes: [CGDirectDisplayID: CGDisplayMode] = [:]
        public var unmirror: [CGDirectDisplayID] = []
        public init() {}
        public var isEmpty: Bool { origins.isEmpty && modes.isEmpty && unmirror.isEmpty }
    }

    public static func apply(_ change: Change) throws {
        guard !change.isEmpty else { return }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { throw SystemError("macOS would not start arranging displays.") }
        var result = CGError.success
        for id in change.unmirror where result == .success { result = CGConfigureDisplayMirrorOfDisplay(config, id, kCGNullDirectDisplay) }
        for (id, mode) in change.modes where result == .success { result = CGConfigureDisplayWithDisplayMode(config, id, mode, nil) }
        for (id, p) in change.origins where result == .success { result = CGConfigureDisplayOrigin(config, id, Int32(p.x), Int32(p.y)) }
        guard result == .success else {
            CGCancelDisplayConfiguration(config)
            throw SystemError("macOS refused the display arrangement (error \(result.rawValue)).")
        }
        result = CGCompleteDisplayConfiguration(config, .forAppOnly)
        guard result == .success else { throw SystemError("macOS refused the display arrangement (error \(result.rawValue)).") }
    }

    /// Returns displays to the arrangement the user saved. Changes nothing the user set.
    public static func restoreSaved() { CGRestorePermanentDisplayConfiguration() }

    /// The mode the glasses should run in, or nil if they are already in it or do not offer it.
    public static func glassesMode(_ id: CGDirectDisplayID) -> CGDisplayMode? {
        let (modes, offers) = offers(id)
        guard let i = ModeChoice.glasses(offers) else { return nil }
        let now = CGDisplayCopyDisplayMode(id)
        return now?.width == modes[i].width && now?.height == modes[i].height && now?.refreshRate == modes[i].refreshRate ? nil : modes[i]
    }
}

public struct SystemError: LocalizedError {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Owns the virtual monitors. Dropping this object removes them.
@MainActor
public final class VirtualMonitors {
    public private(set) var ids: [Int: CGDirectDisplayID] = [:]
    private var displays: [Int: HZVirtualDisplay] = [:]
    /// WindowServer took a monitor away without being asked.
    public var onLost: ((Int) -> Void)?

    public init() {}
    public nonisolated static var isSupported: Bool { HZVirtualDisplay.isSupported() }

    public func create(slot: Int, resolution: Resolution, sharp: Bool) async throws {
        guard displays[slot] == nil else { return }
        // The wanted size goes first: macOS opens a new monitor in the first mode it is given.
        let sizes = ([resolution] + Resolution.allCases.filter { $0 != resolution }).map { NSValue(size: NSSize(width: $0.pointsWide, height: $0.pointsHigh)) }
        let display = try HZVirtualDisplay(name: "Horizon \(slot + 1)", serial: UInt32(slot + 1), sizes: sizes, hiDPI: sharp, refreshRate: 60) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.displays[slot] != nil else { return }
                self.displays[slot] = nil
                self.ids[slot] = nil
                self.onLost?(slot)
            }
        }
        displays[slot] = display
        // Usable once WindowServer lists it with a real mode; straight away that reads 1 x 1.
        for _ in 0..<150 {
            if Displays.online().contains(display.displayID), let m = CGDisplayCopyDisplayMode(display.displayID), m.width >= 16 {
                ids[slot] = display.displayID
                return
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        displays[slot] = nil
        display.invalidate()
        throw SystemError("Monitor \(slot + 1) never appeared.")
    }

    /// The mode change a monitor needs, or nil when it already has it.
    public func modeChange(slot: Int, resolution: Resolution, sharp: Bool) throws -> CGDisplayMode? {
        guard let id = ids[slot] else { return nil }
        let (modes, offers) = Displays.offers(id)
        // A Mac that refuses the 2x size still gets the monitor, only less sharp.
        guard let i = ModeChoice.monitor(offers, resolution, sharp: sharp) ?? ModeChoice.monitor(offers, resolution, sharp: false) else {
            throw SystemError("Monitor \(slot + 1) does not offer \(resolution.pointsWide) × \(resolution.pointsHigh).")
        }
        let now = CGDisplayCopyDisplayMode(id)
        return now?.width == modes[i].width && now?.pixelWidth == modes[i].pixelWidth ? nil : modes[i]
    }

    /// What macOS really made, in pixels.
    public func pixels(slot: Int) -> (Int, Int)? { ids[slot].flatMap(CGDisplayCopyDisplayMode).map { ($0.pixelWidth, $0.pixelHeight) } }

    public func removeAll() async {
        let gone = Array(ids.values)
        let old = displays
        displays = [:]
        ids = [:]
        old.values.forEach { $0.invalidate() }
        for _ in 0..<60 where !Set(Displays.online()).isDisjoint(with: gone) { try? await Task.sleep(for: .milliseconds(30)) }
    }
}
