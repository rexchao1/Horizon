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
    public var id: Int { slot }

    /// Without a width: as wide as its shape is at the height of a standard monitor.
    public init(slot: Int, yaw: Double, pitch: Double, distance: Double = 1.6, width: Double? = nil, resolution: Resolution = .standard, shape: Shape = .normal) {
        self.slot = slot
        self.yaw = yaw
        self.pitch = pitch
        self.distance = distance
        self.width = width ?? 0.75 * shape.aspect
        self.resolution = resolution
        self.shape = shape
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

    /// Where one more monitor goes: beside those there are, else above them. Nil when there are four.
    public var next: Placement? {
        guard let slot = (0..<Slots.maximum).first(where: { s in !placements.contains { $0.slot == s } }) else { return nil }
        guard let level = placements.min(by: { abs($0.pitch) < abs($1.pitch) }) else { return Placement(slot: slot, yaw: 0, pitch: 0) }
        let row = placements.filter { abs($0.pitch - level.pitch) < 14 }.sorted { $0.yaw < $1.yaw }
        func beside(_ p: Placement, _ side: Double) -> Placement {
            var q = p
            q.slot = slot
            q.reshape(.normal)
            q.yaw += side * ((p.apparentWidthDegrees + q.apparentWidthDegrees) / 2 + 1.5)
            return q
        }
        func above(_ p: Placement) -> Placement {
            var q = p
            q.slot = slot
            q.reshape(.normal)
            q.pitch += 29
            return q
        }
        func isFree(_ q: Placement) -> Bool {
            abs(q.yaw) < 100 && placements.allSatisfy { abs($0.pitch - q.pitch) > 20 || abs($0.yaw - q.yaw) >= ($0.apparentWidthDegrees + q.apparentWidthDegrees) / 2 }
        }
        // To the right unless that is much further to turn.
        let choices: [(Placement, Double)] = [(beside(row.last!, 1), 0.0), (beside(row[0], -1), 10.0)] + row.map { (above($0), 60.0) }
        return (choices.filter { isFree($0.0) }.min { abs($0.0.yaw) + $0.1 < abs($1.0.yaw) + $1.1 } ?? choices[0]).0.clamped()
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

    public static let presets: [MonitorLayout] = [
        MonitorLayout(id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!, name: "Single", placements: [
            Placement(slot: 0, yaw: 0, pitch: 0),
        ]),
        MonitorLayout(id: UUID(uuidString: "00000000-0000-4000-8000-000000000002")!, name: "Desk", placements: [
            Placement(slot: 0, yaw: 0, pitch: 0),
            Placement(slot: 1, yaw: -44, pitch: 0),
            Placement(slot: 2, yaw: 44, pitch: 0),
            Placement(slot: 3, yaw: 0, pitch: 29),
        ]),
        MonitorLayout(id: UUID(uuidString: "00000000-0000-4000-8000-000000000003")!, name: "Quad", placements: [
            Placement(slot: 0, yaw: -22, pitch: 0),
            Placement(slot: 1, yaw: 22, pitch: 0),
            Placement(slot: 2, yaw: -22, pitch: 29),
            Placement(slot: 3, yaw: 22, pitch: 29),
        ]),
        MonitorLayout(id: UUID(uuidString: "00000000-0000-4000-8000-000000000004")!, name: "Arc", placements: [
            Placement(slot: 0, yaw: -22, pitch: 0),
            Placement(slot: 1, yaw: 22, pitch: 0),
            Placement(slot: 2, yaw: -66, pitch: 0),
            Placement(slot: 3, yaw: 66, pitch: 0),
        ]),
    ]
}

/// Saved layouts in one JSON file. An unreadable file is set aside, never overwritten.
public final class LayoutStore {
    struct File: Codable {
        var version = 2
        var selected: UUID?
        var layouts: [MonitorLayout]
    }

    public let url: URL
    public private(set) var layouts: [MonitorLayout]
    public private(set) var selectedID: UUID
    /// Set when an unreadable file was moved aside on load.
    public private(set) var recoveredFrom: URL?
    /// The file is there but could be neither read nor moved aside, so it must not be written over.
    public private(set) var isBlocked = false

    public init(directory: URL) {
        url = directory.appendingPathComponent("layouts.json")
        layouts = MonitorLayout.presets
        selectedID = MonitorLayout.presets[0].id
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            isBlocked = (error as? CocoaError)?.code != .fileReadNoSuchFile
            return
        }
        if let file = try? JSONDecoder().decode(File.self, from: data), (1...2).contains(file.version) {
            var ids = Set<UUID>()
            let good = file.layouts.map { (file.version == 1 ? $0.fittedToTrueView() : $0).sanitized() }.filter { !$0.placements.isEmpty && ids.insert($0.id).inserted }
            if !good.isEmpty { layouts = good }
            selectedID = layouts.first { $0.id == file.selected }?.id ?? layouts[0].id
        } else {
            let aside = directory.appendingPathComponent("layouts-unreadable-\(Int(Date().timeIntervalSince1970)).json")
            if (try? FileManager.default.moveItem(at: url, to: aside)) != nil { recoveredFrom = aside } else { isBlocked = true }
        }
    }

    public var selected: MonitorLayout {
        get { layouts.first { $0.id == selectedID } ?? layouts[0] }
        set {
            let value = newValue.sanitized()
            if let i = layouts.firstIndex(where: { $0.id == value.id }) { layouts[i] = value } else { layouts.append(value) }
            selectedID = value.id
        }
    }

    public func select(_ id: UUID) { if layouts.contains(where: { $0.id == id }) { selectedID = id } }

    @discardableResult
    public func duplicateSelected(name: String) -> MonitorLayout {
        let copy = MonitorLayout(name: name, placements: selected.placements)
        selected = copy
        return copy
    }

    public func deleteSelected() {
        guard layouts.count > 1 else { return }
        layouts.removeAll { $0.id == selectedID }
        selectedID = layouts[0].id
    }

    public func save() throws {
        if isBlocked { throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "The existing layouts file cannot be read, so it was left alone."]) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(File(selected: selectedID, layouts: layouts)).write(to: url, options: .atomic)
    }
}
