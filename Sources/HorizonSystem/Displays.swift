import AppKit
import CoreGraphics
import CVirtualDisplay
import HorizonCore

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
            return DisplayFacts(id: id, name: screen(for: id)?.localizedName ?? "Display \(id)", vendor: CGDisplayVendorNumber(id),
                                pixelsWide: mode?.pixelWidth ?? 0, pixelsHigh: mode?.pixelHeight ?? 0,
                                refreshRate: mode?.refreshRate ?? 0, isBuiltIn: CGDisplayIsBuiltin(id) != 0,
                                isHorizon: CGDisplayVendorNumber(id) == horizonVendor)
        }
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

    /// Moves only the given displays, for this app's lifetime only: `.forAppOnly` is undone
    /// by WindowServer when the process ends, including after a crash.
    public static func arrange(_ origins: [CGDirectDisplayID: CGPoint]) throws {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { throw SystemError("macOS would not start arranging displays.") }
        for (id, origin) in origins {
            let result = CGConfigureDisplayOrigin(config, id, Int32(origin.x), Int32(origin.y))
            guard result == .success else {
                CGCancelDisplayConfiguration(config)
                throw SystemError("macOS refused to place display \(id) (error \(result.rawValue)).")
            }
        }
        let result = CGCompleteDisplayConfiguration(config, .forAppOnly)
        guard result == .success else { throw SystemError("macOS refused the display arrangement (error \(result.rawValue)).") }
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

    public func create(slot: Int, hiDPI: Bool) async throws {
        guard displays[slot] == nil else { return }
        let display = try HZVirtualDisplay(name: "Horizon \(slot + 1)", serial: UInt32(slot + 1), width: UInt32(Slots.pointsWide),
                                           height: UInt32(Slots.pointsHigh), hiDPI: hiDPI, refreshRate: 60) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.displays[slot] != nil else { return }
                self.displays[slot] = nil
                self.ids[slot] = nil
                self.onLost?(slot)
            }
        }
        displays[slot] = display
        // The display is usable once WindowServer lists it with its real size.
        for _ in 0..<100 {
            if Displays.online().contains(display.displayID), Int(CGDisplayBounds(display.displayID).width) == Slots.pointsWide {
                ids[slot] = display.displayID
                return
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        displays[slot] = nil
        display.invalidate()
        throw SystemError("Monitor \(slot + 1) never appeared at 1920 × 1200.")
    }

    public func removeAll() async {
        let gone = Array(ids.values)
        let old = displays
        displays = [:]
        ids = [:]
        old.values.forEach { $0.invalidate() }
        for _ in 0..<60 where !Set(Displays.online()).isDisjoint(with: gone) { try? await Task.sleep(for: .milliseconds(30)) }
    }
}
