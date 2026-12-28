import Foundation

public struct DisplayFacts: Equatable, Sendable {
    public var id: UInt32
    public var name: String
    public var vendor: UInt32
    public var pixelsWide: Int
    public var pixelsHigh: Int
    public var refreshRate: Double
    public var isBuiltIn: Bool
    public var isHorizon: Bool

    public init(id: UInt32, name: String, vendor: UInt32, pixelsWide: Int, pixelsHigh: Int, refreshRate: Double, isBuiltIn: Bool, isHorizon: Bool) {
        self.id = id
        self.name = name
        self.vendor = vendor
        self.pixelsWide = pixelsWide
        self.pixelsHigh = pixelsHigh
        self.refreshRate = refreshRate
        self.isBuiltIn = isBuiltIn
        self.isHorizon = isHorizon
    }
}

public enum GlassesMatcher {
    public enum Signal: Equatable, Sendable {
        case native1610
        case other(String)
        /// 3840 wide means the glasses are in their own Wide or 3D mode and will track too.
        case onboardSpatialMode
    }

    /// Only a name match counts. The 1S's exact name is not yet confirmed on hardware, so the
    /// app also lets the user choose; Horizon never guesses that an unknown monitor is the glasses.
    public static func find(in displays: [DisplayFacts]) -> DisplayFacts? {
        displays.first { d in
            guard !d.isBuiltIn, !d.isHorizon else { return false }
            let name = d.name.lowercased()
            return name.contains("xreal") || name.contains("nreal")
        }
    }

    public static func signal(of d: DisplayFacts) -> Signal {
        if d.pixelsWide >= 3840, d.pixelsHigh <= 1200 { return .onboardSpatialMode }
        if d.pixelsWide == 1920, d.pixelsHigh == 1200 { return .native1610 }
        return .other("\(d.pixelsWide) × \(d.pixelsHigh)")
    }
}
