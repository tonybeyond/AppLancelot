import CoreGraphics

/// A custom grid for one screen: zones that cover it without overlapping, from 0 to 1 with the origin at the top left.
public struct ZoneGrid: Equatable, Sendable {
    public private(set) var zones: [CGRect]
    static let smallest = 0.05
    /// Well under one point, even on the largest display: lines are placed to the point.
    private static let tolerance = 0.00005

    /// nil when the zones do not cover the screen exactly, as with damaged settings.
    public init?(zones: [CGRect]) {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1).insetBy(dx: -Self.tolerance, dy: -Self.tolerance)
        guard !zones.isEmpty, zones.count <= 64, zones.allSatisfy({ unit.contains($0) && $0.width > 0.01 && $0.height > 0.01 }),
              abs(zones.reduce(0) { $0 + $1.width * $1.height } - 1) < 0.01 else { return nil }
        for i in zones.indices { for j in zones.indices where j > i && Self.overlap(zones[i], zones[j]) { return nil } }
        self.zones = zones
    }

    public init(columns: [Double], rows: [Double] = [1]) {
        var zones: [CGRect] = [], y = 0.0
        for height in rows {
            var x = 0.0
            for width in columns {
                zones.append(CGRect(x: x, y: y, width: width, height: height))
                x += width
            }
            y += height
        }
        self.zones = zones
    }

    private static func overlap(_ a: CGRect, _ b: CGRect) -> Bool {
        let i = a.intersection(b)
        return !i.isNull && i.width > tolerance && i.height > tolerance
    }

    public func zone(at p: CGPoint) -> Int? { zones.firstIndex { $0.contains(p) } }

    /// The zones under the pointer: several when it is within `reach` of their common edge, which joins them for this window.
    public func target(at p: CGPoint, reach: CGSize) -> [Int] {
        zones.indices.filter { zones[$0].insetBy(dx: -reach.width, dy: -reach.height).contains(p) }
    }

    public func union(_ indices: [Int]) -> CGRect { indices.map { zones[$0] }.reduce(CGRect.null) { $0.union($1) } }

    /// Where a window goes in a zone, or in several joined ones: a whole gap along the sides of the screen, and half of one on each side of a line.
    public static func frame(of zone: CGRect, in area: CGRect, gap: CGFloat) -> CGRect {
        let r = Geometry.place(zone, in: area), before = (gap / 2).rounded(.down), after = gap - before
        let left = zone.minX < tolerance ? gap : after, top = zone.minY < tolerance ? gap : after
        let right = zone.maxX > 1 - tolerance ? gap : before, bottom = zone.maxY > 1 - tolerance ? gap : before
        return CGRect(x: r.minX + left, y: r.minY + top, width: r.width - left - right, height: r.height - top - bottom)
    }

    // MARK: Editing

    /// `vertical` cuts with a vertical line, at `position` on the screen.
    @discardableResult public mutating func split(_ index: Int, vertical: Bool, at position: Double) -> Bool {
        let z = zones[index]
        let (low, high) = vertical ? (z.minX, z.maxX) : (z.minY, z.maxY)
        guard position - low >= Self.smallest, high - position >= Self.smallest else { return false }
        zones[index] = vertical ? CGRect(x: z.minX, y: z.minY, width: position - z.minX, height: z.height) : CGRect(x: z.minX, y: z.minY, width: z.width, height: position - z.minY)
        zones.insert(vertical ? CGRect(x: position, y: z.minY, width: z.maxX - position, height: z.height) : CGRect(x: z.minX, y: position, width: z.width, height: z.maxY - position), at: index + 1)
        return true
    }

    /// Joins all the zones in the smallest rectangle around the given ones, growing it until it cuts through none.
    public func merged(_ indices: Set<Int>) -> (indices: Set<Int>, frame: CGRect) {
        var set = indices, frame = union(Array(indices))
        while true {
            let touched = Set(zones.indices.filter { Self.overlap(zones[$0], frame) }).union(set)
            if touched == set { return (set, frame) }
            set = touched
            frame = union(Array(set))
        }
    }

    public mutating func merge(_ indices: Set<Int>) {
        guard !indices.isEmpty else { return }
        let (set, frame) = merged(indices)
        zones = zones.enumerated().filter { !set.contains($0.offset) }.map(\.element)
        zones.insert(frame, at: min(set.min()!, zones.count))
    }

    /// A line between zones that can be moved: all the edges that touch each other at the same position.
    public struct Divider: Equatable, Sendable {
        public let vertical: Bool
        public let position: Double
        public let range: ClosedRange<Double>
        let before: Set<Int>, after: Set<Int>
    }

    public var dividers: [Divider] {
        var result: [Divider] = []
        for vertical in [true, false] {
            func span(_ z: CGRect) -> ClosedRange<Double> { vertical ? z.minY...z.maxY : z.minX...z.maxX }
            func start(_ z: CGRect) -> Double { vertical ? z.minX : z.minY }
            func end(_ z: CGRect) -> Double { vertical ? z.maxX : z.maxY }
            var positions: [Double] = []
            for p in zones.map(start).sorted() where p > Self.tolerance && !positions.contains(where: { abs($0 - p) < Self.tolerance }) { positions.append(p) }
            for p in positions {
                let edges = zones.indices.compactMap { i -> (Int, Bool)? in
                    abs(end(zones[i]) - p) < Self.tolerance ? (i, true) : abs(start(zones[i]) - p) < Self.tolerance ? (i, false) : nil
                }.sorted { span(zones[$0.0]).lowerBound < span(zones[$1.0]).lowerBound }
                // Edges in line but only touching at a corner move separately.
                var group: [(Int, Bool)] = [], reached = -1.0, from = 0.0
                func close() {
                    guard !group.isEmpty else { return }
                    result.append(Divider(vertical: vertical, position: p, range: from...reached, before: Set(group.filter(\.1).map(\.0)), after: Set(group.filter { !$0.1 }.map(\.0))))
                }
                for edge in edges {
                    let s = span(zones[edge.0])
                    if s.lowerBound > reached - Self.tolerance {
                        close()
                        (group, from) = ([], s.lowerBound)
                    }
                    group.append(edge)
                    reached = max(reached, s.upperBound)
                }
                close()
            }
        }
        return result
    }

    /// Returns the position really reached: zones keep a minimum size.
    @discardableResult public mutating func move(_ d: Divider, to position: Double) -> Double {
        let low = d.before.map { d.vertical ? zones[$0].minX : zones[$0].minY }.max() ?? 0
        let high = d.after.map { d.vertical ? zones[$0].maxX : zones[$0].maxY }.min() ?? 1
        guard high - low >= 2 * Self.smallest else { return d.position }
        let p = min(max(position, low + Self.smallest), high - Self.smallest)
        for i in d.before {
            if d.vertical { zones[i].size.width = p - zones[i].minX } else { zones[i].size.height = p - zones[i].minY }
        }
        for i in d.after {
            let z = zones[i]
            zones[i] = d.vertical ? CGRect(x: p, y: z.minY, width: z.maxX - p, height: z.height) : CGRect(x: z.minX, y: p, width: z.width, height: z.maxY - p)
        }
        return p
    }

    // MARK: Saving

    public var saved: [[Double]] { zones.map { [$0.minX, $0.minY, $0.width, $0.height] } }
    public init?(saved: [[Double]]) {
        guard saved.allSatisfy({ $0.count == 4 }) else { return nil }
        self.init(zones: saved.map { CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) })
    }
}
