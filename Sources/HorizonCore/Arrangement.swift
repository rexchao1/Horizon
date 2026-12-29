import CoreGraphics
import Foundation

/// Where macOS should think the monitors are, so that moving the pointer matches turning the head: up from the Mac's
/// own screen onto the monitors, which hang above it, and from one to the next the way they are seen.
/// Existing displays are obstacles and are never moved.
public enum Arrangement {
    public struct Plan: Equatable, Sendable {
        public var origins: [Int: CGPoint]
        /// Parked touching one corner only, so the pointer cannot wander into the glasses.
        public var glasses: CGPoint?
    }

    /// How far everything moves so that the Mac's own screen is the main display again. The glasses may have become it when they were
    /// plugged in, or a monitor while the lid was closed. Another real screen the user chose stays the main one.
    public static func shift(anchor: CGRect?, main: UInt32, glassesAndMonitors: Set<UInt32>) -> CGPoint {
        anchor.map { glassesAndMonitors.contains(main) ? $0.origin : .zero } ?? .zero
    }

    /// Without `main` the Mac's lid is closed, and the monitor nearest to straight ahead becomes the main display.
    public static func plan(placements: [Placement], main: CGRect?, others: [CGRect] = [], glasses: CGSize? = nil) -> Plan {
        guard !placements.isEmpty else {
            // Also without any monitor: macOS would put the glasses above the Mac's screen, and the pointer and windows would go there unseen.
            let there = (main.map { [$0] } ?? []) + others
            return Plan(origins: [:], glasses: glasses.flatMap { _ in parked(there) })
        }
        // Monitors within half a monitor's height of each other share a row; lowest first.
        var rows: [[Placement]] = []
        for p in placements.sorted(by: { ($0.pitch, $0.yaw) < ($1.pitch, $1.yaw) }) {
            if let first = rows.last?.first, p.pitch - first.pitch < 14 { rows[rows.count - 1].append(p) } else { rows.append([p]) }
        }
        rows = rows.map { $0.sorted { $0.yaw < $1.yaw } }
        func size(_ p: Placement) -> CGSize { CGSize(width: p.pointsWide, height: p.pointsHigh) }
        let center = placements.min { hypot($0.yaw, $0.pitch) < hypot($1.yaw, $1.pitch) }!
        let pointsPerDegree = size(center).width / center.apparentWidthDegrees
        let middle = main?.midX ?? size(center).width / 2

        /// A row's monitors side by side without gaps, because macOS closes any gap itself and not always the same way,
        /// as near as that allows to where they are seen.
        func pack(_ row: [Placement]) -> [CGFloat] {
            var x = 0.0, starts: [CGFloat] = [], offset = 0.0
            for p in row {
                starts.append(x)
                offset += middle + p.yaw * pointsPerDegree - (x + size(p).width / 2)
                x += size(p).width
            }
            // The monitor ahead decides its own row, so it is exactly above the Mac's screen.
            if abs(center.yaw) < 5, let i = row.firstIndex(where: { $0.slot == center.slot }) { offset = middle - (starts[i] + size(center).width / 2) } else { offset /= Double(row.count) }
            return starts.map { ($0 + offset).rounded() }
        }

        let existing = (main.map { [$0] } ?? []) + others
        var origins: [Int: CGPoint] = [:], rects = existing
        for row in rows {
            var starts = pack(row)
            let width = row.map { size($0).width }.reduce(0, +)
            // Shares enough of an edge with what is below that the pointer finds the way.
            if !rects.isEmpty {
                let left = rects.map(\.minX).min()!, right = rects.map(\.maxX).max()!
                let shift = min(max(starts[0], left + 200 - width), right - 200) - starts[0]
                starts = starts.map { $0 + shift }
            }
            let under = rects.filter { $0.minX < starts[0] + width && $0.maxX > starts[0] }
            let floor = under.map(\.minY).min() ?? rects.map(\.minY).min() ?? size(center).height
            for (p, x) in zip(row, starts) {
                let r = CGRect(origin: CGPoint(x: x, y: floor - size(p).height), size: size(p))
                origins[p.slot] = r.origin
                rects.append(r)
            }
        }
        if main == nil, others.isEmpty, let o = origins[center.slot] {
            origins = origins.mapValues { CGPoint(x: $0.x - o.x, y: $0.y - o.y) }
            rects = placements.map { CGRect(origin: origins[$0.slot]!, size: size($0)) }
        }
        return Plan(origins: origins, glasses: glasses.flatMap { _ in parked(rects) })
    }

    private static func parked(_ rects: [CGRect]) -> CGPoint? {
        guard let bottom = rects.map(\.maxY).max(), let corner = rects.filter({ $0.maxY == bottom }).max(by: { $0.maxX < $1.maxX }) else { return nil }
        return CGPoint(x: corner.maxX, y: corner.maxY)
    }
}
