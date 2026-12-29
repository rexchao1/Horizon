import AppKit
import CoreVideo
import CVirtualDisplay
import HorizonCore
import QuartzCore

/// What macOS does with displays, for tests that must not touch the real ones: see docs/robot.md. Without a stand-in, which only tests set,
/// everything is macOS's own.
public protocol StandInMac: AnyObject {
    var online: [CGDirectDisplayID] { get }
    var main: CGDirectDisplayID { get }
    func facts(_ id: CGDirectDisplayID) -> StandInDisplay?
    /// What AppKit knows, which is later than the rest.
    func screen(_ id: CGDirectDisplayID) -> NSScreen?
    func apply(_ change: Displays.Change) throws
    func restoreSaved()
    /// Something that waits for macOS's display service.
    func work(_ act: @escaping () -> Void)
    func make(_ name: String, sizes: [NSSize], hiDPI: Bool, terminated: @escaping () -> Void) throws -> VirtualScreen
    var pointer: CGPoint { get }
    func warp(_ p: CGPoint)
    func freePointer()
    var isButtonDown: Bool { get }
    var mayRecord: Bool { get }
    func recordable() async throws -> Set<CGDirectDisplayID>
    func record(_ id: CGDirectDisplayID, pixels: @escaping () -> (Int, Int), onFrame: @escaping (CVPixelBuffer) -> Void, onEnd: @escaping () -> Void) async throws -> () -> Void
    /// The motion link was started or stopped.
    func motion(_ store: PoseStore, _ on: Bool)
}
public struct StandInDisplay {
    public var bounds: CGRect, mode: ModeOffer?, offers: [ModeOffer], mirrors: CGDirectDisplayID, isBuiltIn: Bool, vendor: UInt32, model: UInt32, name: String
    public init(bounds: CGRect, mode: ModeOffer?, offers: [ModeOffer], mirrors: CGDirectDisplayID, isBuiltIn: Bool, vendor: UInt32, model: UInt32, name: String) {
        (self.bounds, self.mode, self.offers, self.mirrors, self.isBuiltIn, self.vendor, self.model, self.name) = (bounds, mode, offers, mirrors, isBuiltIn, vendor, model, name)
    }
}

public protocol VirtualScreen: AnyObject {
    var displayID: CGDirectDisplayID { get }
    var createSeconds: Double { get }
    var applySeconds: Double { get }
    func invalidate()
}
extension HZVirtualDisplay: VirtualScreen {}

extension Displays {
    nonisolated(unsafe) public static var standIn: StandInMac?

    public static func bounds(_ id: CGDirectDisplayID) -> CGRect { standIn.map { $0.facts(id)?.bounds ?? .zero } ?? CoreGraphics.CGDisplayBounds(id) }
    public static func mirrors(_ id: CGDirectDisplayID) -> CGDirectDisplayID { standIn.map { $0.facts(id)?.mirrors ?? 0 } ?? CoreGraphics.CGDisplayMirrorsDisplay(id) }
    public static func isBuiltIn(_ id: CGDirectDisplayID) -> boolean_t { standIn.map { $0.facts(id)?.isBuiltIn == true ? 1 : 0 } ?? CoreGraphics.CGDisplayIsBuiltin(id) }
    public static var main: CGDirectDisplayID { standIn?.main ?? CoreGraphics.CGMainDisplayID() }
    public static var pointer: CGPoint? { standIn.map(\.pointer) ?? CGEvent(source: nil)?.location }
    public static func warpPointer(_ p: CGPoint) -> CGError { if let s = standIn { s.warp(p); return .success }; return CoreGraphics.CGWarpMouseCursorPosition(p) }
    public static func freePointer(_ on: boolean_t) -> CGError { if let s = standIn { s.freePointer(); return .success }; return CoreGraphics.CGAssociateMouseAndMouseCursorPosition(on) }
    public static var isButtonDown: Bool { standIn?.isButtonDown ?? (NSEvent.pressedMouseButtons != 0) }
    public static var screens: [NSScreen] { standIn.map { s in s.online.compactMap(s.screen) } ?? NSScreen.screens }
}

// Written as always, these names mean the ones above in this module. Horizon/StandIn.swift does the same for the app.
func CGDisplayBounds(_ id: CGDirectDisplayID) -> CGRect { Displays.bounds(id) }
func CGDisplayMirrorsDisplay(_ id: CGDirectDisplayID) -> CGDirectDisplayID { Displays.mirrors(id) }
func CGDisplayIsBuiltin(_ id: CGDirectDisplayID) -> boolean_t { Displays.isBuiltIn(id) }
func CGMainDisplayID() -> CGDirectDisplayID { Displays.main }
func CGDisplayVendorNumber(_ id: CGDirectDisplayID) -> UInt32 { Displays.standIn.map { $0.facts(id)?.vendor ?? 0 } ?? CoreGraphics.CGDisplayVendorNumber(id) }
func CGDisplayModelNumber(_ id: CGDirectDisplayID) -> UInt32 { Displays.standIn.map { $0.facts(id)?.model ?? 0 } ?? CoreGraphics.CGDisplayModelNumber(id) }
func CACurrentMediaTime() -> CFTimeInterval { Clock.standIn?.now ?? QuartzCore.CACurrentMediaTime() }
