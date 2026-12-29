import Foundation

public enum Slots {
    public static let maximum = 4
    public static let aspect = 1.6
}

/// How much fits on a monitor. All 16:10, like the glasses, so only text size changes.
public enum Resolution: String, Codable, CaseIterable, Sendable {
    case large, comfortable, standard, spacious
    public var pointsWide: Int {
        switch self {
        case .large: 1440
        case .comfortable: 1680
        case .standard: 1920
        case .spacious: 2560
        }
    }
    public var pointsHigh: Int { pointsWide * 5 / 8 }
}

/// How wide a monitor is for its height. `Resolution` says how much fits on it, so text is as large on either.
public enum Shape: String, Codable, CaseIterable, Sendable {
    /// 16:10, like the glasses.
    case normal
    /// Two of those side by side without a gap: 3840 × 1200 at the standard size.
    case ultrawide
    public var aspect: Double { self == .ultrawide ? Slots.aspect * 2 : Slots.aspect }
}

/// Where one monitor stands around the wearer.
public struct Placement: Codable, Equatable, Identifiable, Sendable {
    /// 0...3. Also the virtual display's serial, so windows return to the same monitor.
    public var slot: Int
    public var yaw: Double
    public var pitch: Double
    /// Metres. The picture is mono, so distance and width together only set apparent size.
    public var distance: Double
    public var width: Double
    public var resolution: Resolution
    /// Setting it alone leaves the width; `reshape` keeps the monitor as high as it was.
    public var shape: Shape
    /// 0 is flat, 1 bent around the wearer: see `Curve`.
    public var curve: Double
    /// Degrees, 0 faces the wearer: see `Lean`.
    public var lean: Double
    public var id: Int { slot }

    /// Without a width: as wide as its shape is at the height of a standard monitor.
    public init(slot: Int, yaw: Double, pitch: Double, distance: Double = 1.6, width: Double? = nil, resolution: Resolution = .standard, shape: Shape = .normal, curve: Double = 0, lean: Double = 0) {
        self.slot = slot
        self.yaw = yaw
        self.pitch = pitch
        self.distance = distance
        self.width = width ?? 0.75 * shape.aspect
        self.resolution = resolution
        self.shape = shape
        self.curve = curve
        self.lean = lean
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slot = try c.decode(Int.self, forKey: .slot)
        yaw = try c.decode(Double.self, forKey: .yaw)
        pitch = try c.decode(Double.self, forKey: .pitch)
        distance = try c.decode(Double.self, forKey: .distance)
        width = try c.decode(Double.self, forKey: .width)
        // An unknown value from a later version must not lose the whole layout.
        resolution = (try? c.decode(Resolution.self, forKey: .resolution)) ?? .standard
        // Not in files from before there were ultrawide ones.
        shape = (try? c.decode(Shape.self, forKey: .shape)) ?? .normal
        // Nor in files from when one curve held for all monitors: see `LayoutStore.bendAll`.
        curve = (try? c.decode(Double.self, forKey: .curve)) ?? 0
        lean = (try? c.decode(Double.self, forKey: .lean)) ?? 0
    }

    public var height: Double { width / shape.aspect }
    public var pointsWide: Int { shape == .ultrawide ? resolution.pointsWide * 2 : resolution.pointsWide }
    public var pointsHigh: Int { resolution.pointsHigh }
    public var apparentWidthDegrees: Double { atan(width / 2 / distance) * 360 / .pi }
    public var apparentHeightDegrees: Double { atan(height / 2 / distance) * 360 / .pi }

    /// The other shape at the same height and text size.
    public mutating func reshape(_ new: Shape) {
        width *= new.aspect / shape.aspect
        shape = new
    }

    /// Glasses pixels per monitor point. Below 1, small text loses detail.
    public func pixelsPerPoint(_ optics: Optics) -> Double {
        width / optics.pixelExactWidth(distance: distance, pointsWide: pointsWide)
    }

    public func clamped() -> Placement {
        func fit(_ v: Double, _ r: ClosedRange<Double>, _ fallback: Double) -> Double {
            v.isFinite ? min(max(v, r.lowerBound), r.upperBound) : fallback
        }
        var p = self
        p.yaw = yaw.isFinite ? Angles.wrap(yaw) : 0
        p.pitch = fit(pitch, -60...60, 0)
        p.distance = fit(distance, 0.5...6, 1.6)
        p.width = fit(width, 0.3...6, 1.2)
        p.curve = fit(curve, 0...1, 0)
        p.lean = fit(lean, Lean.range, 0)
        return p
    }
}

public struct MonitorLayout: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var placements: [Placement]

    public init(id: UUID = UUID(), name: String, placements: [Placement]) {
        self.id = id
        self.name = name
        self.placements = placements
    }

    /// Drops impossible slots and duplicates, so a hand-edited or damaged file cannot break a session.
    public func sanitized() -> MonitorLayout {
        var seen = Set<Int>()
        var copy = self
        copy.placements = placements
            .filter { (0..<Slots.maximum).contains($0.slot) && seen.insert($0.slot).inserted }
            .map { $0.clamped() }
            .sorted { $0.slot < $1.slot }
        return copy
    }

    /// Files of version 1 assumed a 52° view, so a monitor of the standard size was cut off at the sides.
    /// Only sizes and places still as they came are changed.
    func fittedToTrueView() -> MonitorLayout {
        var copy = self
        let turns: [Double: Double] = [47: 44, 23.5: 22, 70.5: 66]
        for (i, p) in placements.enumerated() where p.width == 1.3 && p.distance == 1.6 {
            copy.placements[i].width = 1.2
            if let yaw = turns[abs(p.yaw)] { copy.placements[i].yaw = p.yaw < 0 ? -yaw : yaw }
            if p.pitch == 31 { copy.placements[i].pitch = 29 }
        }
        return copy
    }

    /// Text at the size that tires eyes least (docs/comfort.md), whatever the placements say.
    private static func builtIn(_ n: Int, _ name: String, _ placements: [Placement], _ resolution: Resolution = .large) -> MonitorLayout {
        MonitorLayout(id: UUID(uuidString: "00000000-0000-4000-8000-00000000000\(n)")!, name: name,
                      placements: placements.map { var p = $0; p.resolution = resolution; return p })
    }

    public static let one = builtIn(1, "One", [Placement(slot: 0, yaw: 0, pitch: 0)])
    public static let two = builtIn(5, "Two", [Placement(slot: 0, yaw: -22, pitch: 0), Placement(slot: 1, yaw: 22, pitch: 0)])
    public static let oneAbove = builtIn(6, "Stacked", [Placement(slot: 0, yaw: 0, pitch: 0), Placement(slot: 1, yaw: 0, pitch: 29)])
    public static let three = builtIn(7, "Three", [Placement(slot: 0, yaw: 0, pitch: 0), Placement(slot: 1, yaw: -44, pitch: 0), Placement(slot: 2, yaw: 44, pitch: 0)])
    public static let threeAndTop = builtIn(2, "Three + top", [
        Placement(slot: 0, yaw: 0, pitch: 0), Placement(slot: 1, yaw: -44, pitch: 0), Placement(slot: 2, yaw: 44, pitch: 0), Placement(slot: 3, yaw: 0, pitch: 29),
    ])
    /// Half above and half below the horizon. With the upper two 29° up they would cover each other: see `Placement.footprint`.
    public static let four = builtIn(3, "Four", [
        Placement(slot: 0, yaw: -23.5, pitch: -14.5), Placement(slot: 1, yaw: 23.5, pitch: -14.5),
        Placement(slot: 2, yaw: -23.5, pitch: 14.5), Placement(slot: 3, yaw: 23.5, pitch: 14.5),
    ])
    /// The side monitors are smaller, to glance at.
    public static let mainAndSides = builtIn(8, "Main + two", [
        Placement(slot: 0, yaw: 0, pitch: 0),
        Placement(slot: 1, yaw: -39, pitch: 0, width: 0.9), Placement(slot: 2, yaw: 39, pitch: 0, width: 0.9),
    ])
    /// Wider than the view, so one turns to its ends.
    public static let ultrawide = builtIn(9, "Ultrawide", [Placement(slot: 0, yaw: 0, pitch: 0, shape: .ultrawide)])
    /// Offered by earlier versions. The furthest two are too far to turn to.
    static let fourInARow = builtIn(4, "Four in a row", [
        Placement(slot: 0, yaw: -22, pitch: 0), Placement(slot: 1, yaw: 22, pitch: 0), Placement(slot: 2, yaw: -66, pitch: 0), Placement(slot: 3, yaw: 66, pitch: 0),
    ], .standard)

    /// What the app offers, in this order.
    public static let gallery: [MonitorLayout] = [one, two, oneAbove, three, threeAndTop, four, mainAndSides, ultrawide]
    /// The one to start with: one straight ahead, and one to each side.
    public static let recommended = three
    /// For tests and measurements, which count on the first four.
    public static let presets: [MonitorLayout] = [one, threeAndTop, four, fourInARow, two, oneAbove, three, mainAndSides, ultrawide]

    /// The built-in layouts before there was a gallery, by the same ids.
    static let former: [MonitorLayout] = [
        builtIn(1, "Single", one.placements, .standard), builtIn(2, "Desk", threeAndTop.placements, .standard),
        builtIn(3, "Quad", [Placement(slot: 0, yaw: -22, pitch: 0), Placement(slot: 1, yaw: 22, pitch: 0), Placement(slot: 2, yaw: -22, pitch: 29), Placement(slot: 3, yaw: 22, pitch: 29)], .standard),
        builtIn(4, "Arc", fourInARow.placements, .standard),
    ]
}

/// Saved layouts in one JSON file. An unreadable file is set aside, never overwritten.
/// The built-in ones are always there. The file holds only those the user changed, and the user's own.
public final class LayoutStore {
    struct File: Codable {
        var version = 2
        var selected: UUID?
        var layouts: [MonitorLayout]
        /// Missing in files from before the gallery, where a built-in layout and the user's changes to it were the same thing.
        /// Not a new version, because earlier builds set aside versions they do not know.
        var gallery: Int?
    }

    public let url: URL
    /// The built-in ones, as the user left them, then the user's own.
    public private(set) var layouts = MonitorLayout.gallery
    public private(set) var selectedID = MonitorLayout.recommended.id
    /// Set when an unreadable file was moved aside on load.
    public private(set) var recoveredFrom: URL?
    /// The file is there but could be neither read nor moved aside, so it must not be written over.
    public private(set) var isBlocked = false

    public init(directory: URL) {
        url = directory.appendingPathComponent("layouts.json")
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            isBlocked = (error as? CocoaError)?.code != .fileReadNoSuchFile
            return
        }
        if let file = try? JSONDecoder().decode(File.self, from: data), (1...2).contains(file.version) {
            var ids = Set<UUID>()
            let good = file.layouts.map { (file.version == 1 ? $0.fittedToTrueView() : $0).sanitized() }.filter { !$0.placements.isEmpty && ids.insert($0.id).inserted }
            var chosen = file.selected
            for l in good { take(l, isFormer: file.gallery == nil, selected: &chosen) }
            if let chosen, layouts.contains(where: { $0.id == chosen }) { selectedID = chosen } else if file.gallery == nil, let first = good.first { selectedID = first.id }
            if !layouts.contains(where: { $0.id == selectedID }) { selectedID = MonitorLayout.recommended.id }
        } else {
            let aside = directory.appendingPathComponent("layouts-unreadable-\(Int(Date().timeIntervalSince1970)).json")
            if (try? FileManager.default.moveItem(at: url, to: aside)) != nil { recoveredFrom = aside } else { isBlocked = true }
        }
    }

    private func take(_ l: MonitorLayout, isFormer: Bool, selected: inout UUID?) {
        if isFormer, let old = MonitorLayout.former.first(where: { $0.id == l.id }) {
            let isKept = l.placements != old.placements || (l.id == MonitorLayout.fourInARow.id && selected == l.id)
            guard isKept else { return }
            // What the user made of a built-in one becomes their own, and the built-in one is whole again.
            let isSame = l.placements == old.placements
            let mine = MonitorLayout(name: isSame ? MonitorLayout.fourInARow.name : l.name == old.name ? "My \(l.name.lowercased())" : l.name, placements: l.placements)
            layouts.append(mine)
            if selected == l.id { selected = mine.id }
        } else if let i = layouts.firstIndex(where: { $0.id == l.id }) { layouts[i].placements = l.placements } else { layouts.append(l) }
    }

    public static func isBuiltIn(_ id: UUID) -> Bool { MonitorLayout.gallery.contains { $0.id == id } }
    /// A built-in layout that no longer stands as it came.
    public static func isChanged(_ l: MonitorLayout) -> Bool { MonitorLayout.gallery.first { $0.id == l.id }.map { $0.placements != l.placements } ?? false }

    public var selected: MonitorLayout {
        get { layouts.first { $0.id == selectedID } ?? layouts[0] }
        set {
            let value = newValue.sanitized()
            if let i = layouts.firstIndex(where: { $0.id == value.id }) { layouts[i] = value } else { layouts.append(value) }
            selectedID = value.id
        }
    }

    public func select(_ id: UUID) { if layouts.contains(where: { $0.id == id }) { selectedID = id } }

    /// The user's changes to a built-in layout move into the copy, and the built-in one is as it came.
    @discardableResult
    public func duplicateSelected(name: String) -> MonitorLayout {
        let copy = MonitorLayout(name: name, placements: selected.placements)
        putBack()
        selected = copy
        return copy
    }

    /// A changed built-in layout as it came.
    public func putBack() {
        if let i = layouts.firstIndex(where: { $0.id == selectedID }), let original = MonitorLayout.gallery.first(where: { $0.id == selectedID }) { layouts[i] = original }
    }

    /// Files from when one curve held for all monitors know nothing of it; it goes over to every one of them.
    public func bendAll(_ curve: Double) { layouts = layouts.map { $0.bent(curve) } }

    public func rename(_ id: UUID, to name: String) {
        if !Self.isBuiltIn(id), !name.isEmpty, let i = layouts.firstIndex(where: { $0.id == id }) { layouts[i].name = name }
    }

    /// Only the user's own.
    public func delete(_ id: UUID) {
        guard !Self.isBuiltIn(id) else { return }
        layouts.removeAll { $0.id == id }
        if selectedID == id { selectedID = MonitorLayout.recommended.id }
    }

    public func save() throws {
        if isBlocked { throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "The existing layouts file cannot be read, so it was left alone."]) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let kept = layouts.filter { !Self.isBuiltIn($0.id) || Self.isChanged($0) }
        try encoder.encode(File(selected: selectedID, layouts: kept, gallery: 1)).write(to: url, options: .atomic)
    }
}
