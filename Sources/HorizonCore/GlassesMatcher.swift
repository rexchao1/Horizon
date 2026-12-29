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
        /// The glasses' own Ultrawide, held still by their chip. Their 3D mode looks the same from here.
        case ultrawide
    }

    /// XREAL's, as the 1S gives it to macOS.
    public static func isGlasses(vendor: UInt32) -> Bool { vendor == 3647 }

    /// Only a name match counts. The 1S's exact name is not yet confirmed on hardware, so the
    /// app also lets the user choose; Horizon never guesses that an unknown monitor is the glasses.
    /// With HORIZON_GLASSES=simulated only the simulated ones do: real ones may be plugged in at the same time, and macOS lists them first.
    public static func find(in displays: [DisplayFacts], simulated: Bool = ProcessInfo.processInfo.environment["HORIZON_GLASSES"] == "simulated") -> DisplayFacts? {
        displays.first { d in
            guard !d.isBuiltIn, !d.isHorizon else { return false }
            let name = d.name.lowercased()
            if simulated, !name.contains("(simulated)") { return false }
            return name.contains("xreal") || name.contains("nreal")
        }
    }

    public static func signal(of d: DisplayFacts) -> Signal {
        if d.pixelsWide >= 3840, d.pixelsHigh <= 1200 { return .ultrawide }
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
    /// Ultrawide if offered, which the glasses do only once that is chosen in their menu; else native 1920 × 1200.
    /// Either at the highest rate offered, or with `calm` at the lowest from 60 up, which keeps the glasses cooler. Nil leaves the glasses as they are:
    /// Horizon never asks for a mode the glasses did not offer.
    public static func glasses(_ offers: [ModeOffer], calm: Bool = false) -> Int? {
        func best(_ wide: Int, _ high: ClosedRange<Int>) -> Int? {
            offers.indices.filter { offers[$0].width == wide && high.contains(offers[$0].height) && offers[$0].pixelWidth == wide }
                .filter { !calm || offers[$0].refreshRate > 59 }
                .max { (calm ? -offers[$0].refreshRate : offers[$0].refreshRate, offers[$0].height) < (calm ? -offers[$1].refreshRate : offers[$1].refreshRate, offers[$1].height) }
        }
        return best(3840, 1080...1200) ?? best(1920, 1200...1200)
    }

    public static func monitor(_ offers: [ModeOffer], wide: Int, high: Int, sharp: Bool) -> Int? {
        offers.indices.first { offers[$0].width == wide && offers[$0].height == high && offers[$0].pixelWidth == wide * (sharp ? 2 : 1) }
    }
}
