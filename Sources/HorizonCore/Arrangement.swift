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
        func size(_ p: Placement) -> CGSize { CGSize(width: p.resolution.pointsWide, height: p.resolution.pointsHigh) }
        var origins: [Int: CGPoint] = [:]
        var rects: [CGRect] = []
        // Packed left to right without gaps: macOS closes any gap itself, and not always the same way.
        var levelStarts: [CGFloat] = []
        var x = left
        for p in base {
            levelStarts.append(x)
            let r = CGRect(origin: CGPoint(x: x, y: top), size: size(p))
            origins[p.slot] = r.origin
            rects.append(r)
            x += r.width
        }
        // Outwards from the level row, so each row meets the real edge of what is already there.
        for r in Array((0..<level).reversed()) + Array(rows.indices.dropFirst(level + 1)) {
            let row = rows[r]
            // Line up each other row with the monitor closest in yaw on the level row.
            var start = base.enumerated().min { abs($0.element.yaw - row[0].yaw) < abs($1.element.yaw - row[0].yaw) }?.offset ?? 0
            start = max(0, min(start, max(0, base.count - row.count)))
            var x = levelStarts.isEmpty ? left : levelStarts[start]
            let end = x + row.map { size($0).width }.reduce(0, +)
            let met = (existing + rects).filter { $0.minX < end && $0.maxX > x }
            let above = met.map(\.minY).min() ?? top, below = met.map(\.maxY).max() ?? top
            for p in row {
                let s = size(p)
                let y = r < level ? above - s.height : below
                origins[p.slot] = CGPoint(x: x, y: y)
                rects.append(CGRect(origin: origins[p.slot]!, size: s))
                x += s.width
            }
        }
        let all = existing + rects
        let parked = glasses.map { _ -> CGPoint in
            let bottom = all.map(\.maxY).max()!
            let corner = all.filter { $0.maxY == bottom }.max { $0.maxX < $1.maxX }!
            return CGPoint(x: corner.maxX, y: corner.maxY)
        }
        return Plan(origins: origins, glasses: parked)
    }
}
