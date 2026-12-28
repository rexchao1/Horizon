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

public struct ModeOffer: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var pixelWidth: Int
    public var refreshRate: Double
    public init(width: Int, height: Int, pixelWidth: Int, refreshRate: Double) {
        self.width = width
        self.height = height
        self.pixelWidth = pixelWidth
        self.refreshRate = refreshRate
    }
}

public enum ModeChoice {
    /// Native 1920 × 1200 at the highest rate offered. Nil leaves the glasses as they are:
    /// Horizon never asks for a mode the glasses did not offer.
    public static func glasses(_ offers: [ModeOffer]) -> Int? {
        offers.indices.filter { offers[$0].width == 1920 && offers[$0].height == 1200 && offers[$0].pixelWidth == 1920 }
            .max { offers[$0].refreshRate < offers[$1].refreshRate }
    }

    public static func monitor(_ offers: [ModeOffer], _ r: Resolution, sharp: Bool) -> Int? {
        offers.indices.first { offers[$0].width == r.pointsWide && offers[$0].height == r.pointsHigh && offers[$0].pixelWidth == r.pointsWide * (sharp ? 2 : 1) }
    }
}
