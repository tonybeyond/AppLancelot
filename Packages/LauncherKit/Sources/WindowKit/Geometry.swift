import CoreGraphics

/// Screens and windows in the Accessibility API's coordinates: origin at the top left of the main screen, y going down.
public enum Geometry {
    /// AppKit counts y upwards from the bottom of the main screen.
    public static func flipped(_ r: CGRect, mainScreenHeight h: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }

    /// The screen showing most of the window, or the nearest one when the window is out of sight.
    static func screenIndex(of window: CGRect, in screens: [CGRect]) -> Int? {
        func overlap(_ s: CGRect) -> CGFloat { let i = s.intersection(window); return i.isNull ? 0 : i.width * i.height }
        func distance(_ s: CGRect) -> CGFloat { hypot(s.midX - window.midX, s.midY - window.midY) }
        return screens.indices.max { a, b in
            let (oa, ob) = (overlap(screens[a]), overlap(screens[b]))
            return oa != ob ? oa < ob : distance(screens[a]) > distance(screens[b])
        }
    }

    /// Displays from left to right, whatever order macOS lists them in.
    private static func leftToRight(_ areas: [CGRect]) -> [CGRect] { areas.sorted { ($0.minX, $0.minY) < ($1.minX, $1.minY) } }

    static let resizeStep = 30.0
    /// A window this close to an edge of the screen counts as touching it.
    private static let touching = 5.0

    /// Where a single window should go, with the screen area it must stay in. `areas` are the visible areas, without menu bar and Dock.
    /// nil when there is nothing to do: no screen, no other display, or an action that is not about one window's frame.
    static func target(for action: WindowAction, window w: CGRect, areas: [CGRect]) -> (frame: CGRect, area: CGRect)? {
        guard let current = screenIndex(of: w, in: areas) else { return nil }
        let area = areas[current]
        if let unit = action.unitFrame(portrait: area.height > area.width) { return (place(unit, in: area), area) }

        // Too large for the screen, a window is first cut down to it.
        let size = CGSize(width: min(w.width, area.width), height: min(w.height, area.height))
        let centered = CGRect(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded(), width: size.width, height: size.height)
        var f = w
        switch action.kind {
        case .fillHeight:
            f = CGRect(x: w.minX, y: area.minY, width: w.width, height: area.height)
        case .center:
            f = centered
        case .centerProminently:
            f = centered
            f.origin.y = (area.minY + (area.height - size.height) / 4).rounded() // a quarter of the free space above, three below
        case .move(let edge):
            f = centered
            switch edge {
            case .left: f.origin.x = area.minX
            case .right: f.origin.x = area.maxX - size.width
            case .top: f.origin.y = area.minY
            case .bottom: f.origin.y = area.maxY - size.height
            }
        case .resize(let dw, let dh):
            f = resized(w, by: CGSize(width: Double(dw) * resizeStep, height: Double(dh) * resizeStep), in: area)
        case .double(let edge):
            switch edge {
            case .left: f = CGRect(x: w.minX - w.width, y: w.minY, width: 2 * w.width, height: w.height)
            case .right: f.size.width *= 2
            case .top: f = CGRect(x: w.minX, y: w.minY - w.height, width: w.width, height: 2 * w.height)
            case .bottom: f.size.height *= 2
            }
            f = f.intersection(area)
            if f.isNull { return nil }
        case .halve(let edge):
            let halfWidth = (w.width / 2).rounded(), halfHeight = (w.height / 2).rounded()
            switch edge {
            case .left: f.size.width = halfWidth
            case .right: f = CGRect(x: w.minX + halfWidth, y: w.minY, width: w.width - halfWidth, height: w.height)
            case .top: f.size.height = halfHeight
            case .bottom: f = CGRect(x: w.minX, y: w.minY + halfHeight, width: w.width, height: w.height - halfHeight)
            }
            if isTooSmall(f, in: area) { return nil }
        case .displayStep(let step):
            guard areas.count > 1 else { return nil }
            let order = leftToRight(areas)
            return sent(w, from: area, to: order[(order.firstIndex(of: area)! + step + order.count) % order.count])
        case .display(let number):
            guard number <= areas.count else { return nil }
            let destination = leftToRight(areas)[number - 1]
            return destination == area ? nil : sent(w, from: area, to: destination)
        case .place, .cell, .restore, .fullScreen, .arrange, .toggleTiling, .toggleFloating, .swap:
            return nil
        }
        return (kept(f, inside: area), area)
    }

    /// Same place and same share of the other screen.
    private static func sent(_ w: CGRect, from area: CGRect, to destination: CGRect) -> (frame: CGRect, area: CGRect) {
        let unit = CGRect(x: (w.minX - area.minX) / area.width, y: (w.minY - area.minY) / area.height,
                          width: min(1, w.width / area.width), height: min(1, w.height / area.height))
        return (kept(place(unit, in: destination), inside: destination), destination)
    }

    /// Grows or shrinks around the centre, except that an edge touching the side of the screen stays there.
    private static func resized(_ w: CGRect, by step: CGSize, in area: CGRect) -> CGRect {
        func axis(_ start: CGFloat, _ length: CGFloat, _ step: CGFloat, _ low: CGFloat, _ high: CGFloat) -> (CGFloat, CGFloat) {
            guard step != 0 else { return (start, length) }
            let new = min(length + step, high - low)
            let atLow = start - low <= touching, atHigh = high - (start + length) <= touching
            let origin = atLow == atHigh ? start + ((length - new) / 2).rounded() : atLow ? start : start + length - new
            return (origin, new)
        }
        let (x, width) = axis(w.minX, w.width, step.width, area.minX, area.maxX)
        let (y, height) = axis(w.minY, w.height, step.height, area.minY, area.maxY)
        let f = CGRect(x: x, y: y, width: width, height: height)
        let shrinks = step.width < 0 || step.height < 0
        return shrinks && isTooSmall(f, in: area) ? w : f
    }

    private static func isTooSmall(_ f: CGRect, in area: CGRect) -> Bool { f.width < area.width / 8 || f.height < area.height / 8 }

    /// Rounds the edges, not the sizes, so that neighbouring windows touch without a gap or an overlap.
    static func place(_ u: CGRect, in area: CGRect) -> CGRect {
        let x0 = (area.minX + u.minX * area.width).rounded(), x1 = (area.minX + u.maxX * area.width).rounded()
        let y0 = (area.minY + u.minY * area.height).rounded(), y1 = (area.minY + u.maxY * area.height).rounded()
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// Moves the frame back into the area. Too large to fit, it keeps its top left corner, where the title bar is, in sight.
    static func kept(_ f: CGRect, inside area: CGRect) -> CGRect {
        CGRect(x: max(area.minX, min(f.minX, area.maxX - f.width)), y: max(area.minY, min(f.minY, area.maxY - f.height)), width: f.width, height: f.height)
    }

    /// Many windows have a minimum size: a right half that comes out wider must grow to the left, not off the screen.
    static func settled(actual size: CGSize, target: CGRect, area: CGRect) -> CGPoint {
        kept(CGRect(origin: target.origin, size: size), inside: area).origin
    }

    /// macOS often gives a window one point more or less than asked.
    static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }

    // MARK: Several windows

    /// New frames for windows listed from front to back.
    static func arranged(_ windows: [CGRect], as arrangement: WindowAction.Arrangement, in area: CGRect) -> [CGRect] {
        guard !windows.isEmpty else { return [] }
        switch arrangement {
        case .rows: return grid(count: windows.count, columns: 1, in: area)
        case .columns: return grid(count: windows.count, columns: windows.count, in: area)
        case .grid, .appGrid: return grid(count: windows.count, columns: Int(Double(windows.count).squareRoot().rounded(.up)), in: area)
        case .mirror: return windows.map { CGRect(x: area.maxX - ($0.minX - area.minX) - $0.width, y: $0.minY, width: $0.width, height: $0.height) }
        case .cascade, .appCascade:
            // The back window goes to the top left corner, and the front one ends up the lowest, fully visible.
            return windows.enumerated().map { i, w in
                let offset = Double(windows.count - 1 - i) * resizeStep
                let size = CGSize(width: min(w.width, area.width), height: min(w.height, area.height))
                return kept(CGRect(origin: CGPoint(x: area.minX + offset, y: area.minY + offset), size: size), inside: area)
            }
        }
    }

    /// Fills the rows from the top; the windows of an incomplete last row share its whole width.
    private static func grid(count: Int, columns: Int, in area: CGRect) -> [CGRect] {
        let rows = (count + columns - 1) / columns
        return (0..<count).map { i in
            let row = i / columns, inRow = row == rows - 1 ? count - row * columns : columns
            return place(CGRect(x: Double(i % columns) / Double(inRow), y: Double(row) / Double(rows), width: 1 / Double(inRow), height: 1 / Double(rows)), in: area)
        }
    }

    /// Rows or columns again, once some windows have refused to be as small as asked: they keep their size and the others share the rest.
    static func bands(minimums: [CGFloat], rows: Bool, in area: CGRect) -> [CGRect] {
        let total = rows ? area.height : area.width
        var lengths = minimums.map { _ in total / Double(minimums.count) }
        if minimums.reduce(0, +) <= total {
            var fixed = Set<Int>()
            while true {
                let share = (total - fixed.map { minimums[$0] }.reduce(0, +)) / Double(max(1, minimums.count - fixed.count))
                let larger = minimums.indices.filter { !fixed.contains($0) && minimums[$0] > share }
                if larger.isEmpty {
                    lengths = minimums.indices.map { fixed.contains($0) ? minimums[$0] : share }
                    break
                }
                fixed.formUnion(larger)
            }
        }
        var start = 0.0
        return lengths.map { length in
            defer { start += length / total }
            return place(rows ? CGRect(x: 0, y: start, width: 1, height: length / total) : CGRect(x: start, y: 0, width: length / total, height: 1), in: area)
        }
    }

    /// Hyprland's "dwindle": each window takes half of the space left, cut along its longer side.
    /// The other side is cut instead when only that one respects the minimums.
    /// `minimums` are the sizes the windows are known to refuse to go below.
    static func dwindle(minimums: [CGSize], in area: CGRect, gap: CGFloat) -> [CGRect] {
        var rest = area.insetBy(dx: gap, dy: gap), frames: [CGRect] = []
        for (i, minimum) in minimums.enumerated() {
            let others = minimums[(i + 1)...]
            guard !others.isEmpty else { frames.append(rest); break }
            func share(_ total: CGFloat, _ own: CGFloat, _ next: CGFloat) -> CGFloat {
                let free = total - gap
                // A minimum is honoured as long as the other side keeps its own.
                return max(min(max((free / 2).rounded(), own), free - next), min(own, (free / 2).rounded()))
            }
            let other = CGSize(width: others.map(\.width).max()!, height: others.map(\.height).max()!)
            let sideBySide = minimum.width + gap + other.width <= rest.width && max(minimum.height, other.height) <= rest.height
            let stacked = minimum.height + gap + other.height <= rest.height && max(minimum.width, other.width) <= rest.width
            if sideBySide == stacked ? rest.width >= rest.height : sideBySide {
                let w = share(rest.width, minimum.width, other.width)
                frames.append(CGRect(x: rest.minX, y: rest.minY, width: w, height: rest.height))
                rest = CGRect(x: rest.minX + w + gap, y: rest.minY, width: rest.width - w - gap, height: rest.height)
            } else {
                let h = share(rest.height, minimum.height, other.height)
                frames.append(CGRect(x: rest.minX, y: rest.minY, width: rest.width, height: h))
                rest = CGRect(x: rest.minX, y: rest.minY + h + gap, width: rest.width, height: rest.height - h - gap)
            }
        }
        return frames
    }
}
