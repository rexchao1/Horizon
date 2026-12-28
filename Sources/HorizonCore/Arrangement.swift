import CoreGraphics
import Foundation

/// Where macOS should think the monitors are, so moving the pointer matches turning the head.
/// Existing displays are obstacles and are never moved.
public enum Arrangement {
    public struct Plan: Equatable, Sendable {
        public var origins: [Int: CGPoint]
        /// Parked touching one corner only, so the pointer cannot wander into the glasses.
        public var glasses: CGPoint?
    }

    public static func plan(placements: [Placement], main: CGRect, others: [CGRect] = [], glasses: CGSize? = nil) -> Plan {
        let size = CGSize(width: Slots.pointsWide, height: Slots.pointsHigh)
        // Monitors within half a monitor's height of each other share a row; highest first.
        var rows: [[Placement]] = []
        for p in placements.sorted(by: { ($0.pitch, $1.yaw) > ($1.pitch, $0.yaw) }) {
            if let last = rows.last, let first = last.first, first.pitch - p.pitch < 14 {
                rows[rows.count - 1].append(p)
            } else {
                rows.append([p])
            }
        }
        rows = rows.map { $0.sorted { $0.yaw < $1.yaw } }
        // The row nearest eye level sits beside the Mac's own screen.
        let level = rows.enumerated().min { a, b in
            abs(a.element.map(\.pitch).reduce(0, +) / Double(a.element.count))
                < abs(b.element.map(\.pitch).reduce(0, +) / Double(b.element.count))
        }?.offset ?? 0

        let existing = [main] + others
        let left = existing.map(\.maxX).max()!
        // Touch whichever display reaches furthest right.
        let edge = existing.first { $0.maxX == left }!
        let top = edge.minY
        let base = rows.isEmpty ? [] : rows[level]
        var origins: [Int: CGPoint] = [:]
        for (r, row) in rows.enumerated() {
            let y = top + CGFloat(r - level) * size.height
            // Line up each shorter row with the monitor closest in yaw on the level row.
            var start = 0
            if r != level, let first = row.first {
                start = base.enumerated().min { abs($0.element.yaw - first.yaw) < abs($1.element.yaw - first.yaw) }!.offset
                start = max(0, min(start, max(0, base.count - row.count)))
            }
            for (i, p) in row.enumerated() {
                origins[p.slot] = CGPoint(x: left + CGFloat(start + i) * size.width, y: y)
            }
        }
        let all = existing + origins.values.map { CGRect(origin: $0, size: size) }
        let parked = glasses.map { _ -> CGPoint in
            let bottom = all.map(\.maxY).max()!
            let corner = all.filter { $0.maxY == bottom }.max { $0.maxX < $1.maxX }!
            return CGPoint(x: corner.maxX, y: corner.maxY)
        }
        return Plan(origins: origins, glasses: parked)
    }
}
