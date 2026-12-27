import CoreGraphics

/// The tiling of one screen, as Hyprland's "dwindle" layout keeps it: a tree where each split shares its space between two sides.
///
/// Windows that no longer fit, because of their minimum sizes, are stacked in the place of another one rather than overlapping several.
struct TileTree<ID: Hashable> {
    typealias Edge = WindowAction.Edge
    enum Axis { case horizontal, vertical; var other: Axis { self == .horizontal ? .vertical : .horizontal } }

    indirect enum Node {
        /// One window, or several in the same place.
        case leaf([ID])
        /// `ratio` is the share of the first side: the left one, or the top one.
        case split(Axis, ratio: CGFloat, Node, Node)

        var leaves: [[ID]] {
            switch self {
            case .leaf(let ids): [ids]
            case .split(_, _, let a, let b): a.leaves + b.leaves
            }
        }

        func contains(_ id: ID) -> Bool {
            switch self {
            case .leaf(let ids): ids.contains(id)
            case .split(_, _, let a, let b): a.contains(id) || b.contains(id)
            }
        }

        /// Replaces the leaf that holds the window. nil removes it: its neighbour takes the space.
        func replacing(_ id: ID, _ change: ([ID]) -> Node?) -> Node? {
            switch self {
            case .leaf(let ids): return ids.contains(id) ? change(ids) : self
            case .split(let axis, let ratio, let a, let b):
                if a.contains(id) { return a.replacing(id, change).map { .split(axis, ratio: ratio, $0, b) } ?? b }
                if b.contains(id) { return b.replacing(id, change).map { .split(axis, ratio: ratio, a, $0) } ?? a }
                return self
            }
        }
    }

    /// What the layout has to respect. The area already excludes the outer gap.
    struct Space {
        let area: CGRect, gap: CGFloat, minimums: [ID: CGSize]

        init(_ screen: CGRect, gap: CGFloat, minimums: [ID: CGSize]) {
            area = screen.insetBy(dx: gap, dy: gap)
            self.gap = gap
            self.minimums = minimums
        }

        func minimum(_ node: Node) -> CGSize {
            switch node {
            case .leaf(let ids):
                return ids.reduce(CGSize(width: 40, height: 40)) { size, id in
                    let m = minimums[id] ?? .zero
                    return CGSize(width: max(size.width, m.width), height: max(size.height, m.height))
                }
            case .split(let axis, _, let a, let b):
                let (ma, mb) = (minimum(a), minimum(b))
                return axis == .horizontal ? CGSize(width: ma.width + gap + mb.width, height: max(ma.height, mb.height))
                    : CGSize(width: max(ma.width, mb.width), height: ma.height + gap + mb.height)
            }
        }

        func fits(_ node: Node) -> Bool {
            let m = minimum(node)
            return m.width <= area.width && m.height <= area.height
        }

        /// Both sides of a split. The ratio gives way to the minimum sizes.
        func sides(of rect: CGRect, _ axis: Axis, _ ratio: CGFloat, _ a: Node, _ b: Node) -> (CGRect, CGRect) {
            let (ma, mb) = (minimum(a), minimum(b))
            let free = (axis == .horizontal ? rect.width : rect.height) - gap
            let low = axis == .horizontal ? ma.width : ma.height, high = free - (axis == .horizontal ? mb.width : mb.height)
            let length = (low <= high ? min(max(free * ratio, low), high) : free * low / (low + free - high)).rounded()
            return axis == .horizontal
                ? (CGRect(x: rect.minX, y: rect.minY, width: length, height: rect.height), CGRect(x: rect.minX + length + gap, y: rect.minY, width: free - length, height: rect.height))
                : (CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: length), CGRect(x: rect.minX, y: rect.minY + length + gap, width: rect.width, height: free - length))
        }

        func frames(_ node: Node) -> [ID: CGRect] {
            var frames: [ID: CGRect] = [:]
            func visit(_ node: Node, _ rect: CGRect) {
                switch node {
                case .leaf(let ids): for id in ids { frames[id] = rect }
                case .split(let axis, let ratio, let a, let b):
                    let (ra, rb) = sides(of: rect, axis, ratio, a, b)
                    visit(a, ra)
                    visit(b, rb)
                }
            }
            visit(node, area)
            return frames
        }
    }

    private(set) var root: Node?

    var leaves: [[ID]] { root?.leaves ?? [] }
    var ids: [ID] { leaves.flatMap { $0 } }
    func contains(_ id: ID) -> Bool { root?.contains(id) ?? false }
    func frames(in space: Space) -> [ID: CGRect] { root.map(space.frames) ?? [:] }

    // MARK: Adding and removing

    /// Splits the place of `neighbour`, along its longer side, or failing that the largest place where the window fits.
    /// Returns false when it fits nowhere.
    private mutating func split(for id: ID, near neighbour: ID?, in space: Space) -> Bool {
        guard let root else {
            self.root = .leaf([id])
            return true
        }
        let frames = space.frames(root)
        var places = root.leaves.compactMap(\.first).sorted { a, b in frames[a]!.width * frames[a]!.height > frames[b]!.width * frames[b]!.height }
        if let neighbour, contains(neighbour) { places.insert(neighbour, at: 0) }
        for place in places {
            let axis: Axis = frames[place]!.width >= frames[place]!.height ? .horizontal : .vertical
            for axis in [axis, axis.other] {
                let trial = root.replacing(place) { .split(axis, ratio: 0.5, .leaf($0), .leaf([id])) }!
                if space.fits(trial) {
                    self.root = trial
                    return true
                }
            }
        }
        return false
    }

    /// Returns false when the window cannot even share a place: it needs more room than the screen leaves it.
    @discardableResult mutating func insert(_ id: ID, near neighbour: ID?, in space: Space) -> Bool {
        if contains(id) || split(for: id, near: neighbour, in: space) { return true }
        guard let root else { return false }
        let frames = space.frames(root)
        let places = root.leaves.compactMap(\.first).sorted { a, b in frames[a]!.width * frames[a]!.height > frames[b]!.width * frames[b]!.height }
        for place in places {
            let trial = root.replacing(place) { .leaf($0 + [id]) }!
            if space.fits(trial) {
                self.root = trial
                return true
            }
        }
        return false
    }

    mutating func remove(_ id: ID) {
        root = root?.replacing(id) { ids in
            let rest = ids.filter { $0 != id }
            return rest.isEmpty ? nil : .leaf(rest)
        }
    }

    /// Makes the tree possible again after a change of screen, gap or minimum size, and gives stacked windows their own place as soon as there is room.
    /// Returns the windows that no longer fit at all.
    mutating func settle(in space: Space) -> [ID] {
        guard let root else { return [] }
        if !space.fits(root) {
            var rebuilt = TileTree(), refused: [ID] = [], last: ID?
            for id in ids {
                if rebuilt.insert(id, near: last, in: space) { last = id } else { refused.append(id) }
            }
            self = rebuilt
            return refused
        }
        for stack in leaves where stack.count > 1 {
            for id in stack.dropFirst() {
                var trial = self
                trial.remove(id)
                if trial.split(for: id, near: stack[0], in: space) { self = trial }
            }
        }
        return []
    }

    // MARK: Directions

    /// The closest place in that direction, and among those the one most in line.
    static func neighbour(of id: ID, toward edge: Edge, in frames: [ID: CGRect]) -> ID? {
        guard let from = frames[id] else { return nil }
        func measure(_ r: CGRect) -> (distance: CGFloat, overlap: CGFloat) {
            switch edge {
            case .left: (from.minX - r.maxX, min(from.maxY, r.maxY) - max(from.minY, r.minY))
            case .right: (r.minX - from.maxX, min(from.maxY, r.maxY) - max(from.minY, r.minY))
            case .top: (from.minY - r.maxY, min(from.maxX, r.maxX) - max(from.minX, r.minX))
            case .bottom: (r.minY - from.maxY, min(from.maxX, r.maxX) - max(from.minX, r.minX))
            }
        }
        return frames.filter { other, r in other != id && r != from && measure(r).distance >= -1 && measure(r).overlap > 1 }
            .min { a, b in
                let (ma, mb) = (measure(a.value), measure(b.value))
                if abs(ma.distance - mb.distance) > 1 { return ma.distance < mb.distance }
                if abs(ma.overlap - mb.overlap) > 1 { return ma.overlap > mb.overlap }
                return (a.value.minY, a.value.minX) < (b.value.minY, b.value.minX)
            }?.key
    }

    /// Everything at the place of `a` goes to the place of `b`, and the other way round.
    mutating func swap(_ a: ID, _ b: ID) {
        func exchanged(_ node: Node, _ atA: [ID], _ atB: [ID]) -> Node {
            switch node {
            case .leaf(let ids): .leaf(ids.contains(a) ? atB : ids.contains(b) ? atA : ids)
            case .split(let axis, let ratio, let first, let second): .split(axis, ratio: ratio, exchanged(first, atA, atB), exchanged(second, atA, atB))
            }
        }
        guard let root, let atA = leaves.first(where: { $0.contains(a) }), let atB = leaves.first(where: { $0.contains(b) }), atA != atB else { return }
        self.root = exchanged(root, atA, atB)
    }

    func stack(of id: ID) -> [ID] { leaves.first { $0.contains(id) } ?? [] }
    /// For an exchange with another screen.
    mutating func replaceStack(of id: ID, with ids: [ID]) { root = root?.replacing(id) { _ in .leaf(ids) } }

    /// Takes the window out and puts it back on the far side of its neighbour. Returns false when there is none, or no room.
    mutating func move(_ id: ID, toward edge: Edge, in space: Space) -> Bool {
        guard let neighbour = Self.neighbour(of: id, toward: edge, in: frames(in: space)) else { return false }
        var trial = self
        trial.remove(id)
        let axis: Axis = edge == .left || edge == .right ? .horizontal : .vertical
        let before = edge == .left || edge == .top
        trial.root = trial.root?.replacing(neighbour) { before ? .split(axis, ratio: 0.5, .leaf([id]), .leaf($0)) : .split(axis, ratio: 0.5, .leaf($0), .leaf([id])) }
        guard let root = trial.root, space.fits(root) else {
            swap(id, neighbour)
            return true
        }
        self = trial
        return true
    }

    /// Side by side becomes one above the other, and back.
    mutating func toggleSplit(of id: ID, in space: Space) -> Bool {
        func toggled(_ node: Node) -> Node {
            guard case .split(let axis, let ratio, let a, let b) = node else { return node }
            if case .leaf(let ids) = a, ids.contains(id) { return .split(axis.other, ratio: ratio, a, b) }
            if case .leaf(let ids) = b, ids.contains(id) { return .split(axis.other, ratio: ratio, a, b) }
            return .split(axis, ratio: ratio, a.contains(id) ? toggled(a) : a, b.contains(id) ? toggled(b) : b)
        }
        guard let root, leaves.count > 1 else { return false }
        let trial = toggled(root)
        guard space.fits(trial) else { return false }
        self.root = trial
        return true
    }

    // MARK: Sizes

    /// Moves one edge of a window, which moves the split it lies on. Positive is right or down. Returns false on the side of the screen.
    @discardableResult mutating func moveEdge(_ edge: Edge, of id: ID, by delta: CGFloat, in space: Space) -> Bool {
        let wanted: Axis = edge == .left || edge == .right ? .horizontal : .vertical
        let isFirst = edge == .right || edge == .bottom
        /// The deepest split wins: it is the one the edge touches.
        func shifted(_ node: Node, _ rect: CGRect) -> Node? {
            guard case .split(let axis, let ratio, let a, let b) = node else { return nil }
            let (ra, rb) = space.sides(of: rect, axis, ratio, a, b)
            let inA = a.contains(id)
            if let deeper = inA ? shifted(a, ra) : shifted(b, rb) { return inA ? .split(axis, ratio: ratio, deeper, b) : .split(axis, ratio: ratio, a, deeper) }
            guard axis == wanted, inA == isFirst else { return nil }
            let free = (axis == .horizontal ? rect.width : rect.height) - space.gap
            let length = axis == .horizontal ? ra.width : ra.height // what is on screen, which a minimum size may have moved
            return .split(axis, ratio: min(max((length + delta) / free, 0.05), 0.95), a, b)
        }
        guard let root, contains(id), let changed = shifted(root, space.area) else { return false }
        self.root = changed
        return true
    }

    /// Larger or smaller, whichever side the window can grow on.
    mutating func resize(_ id: ID, width: CGFloat, height: CGFloat, in space: Space) -> Bool {
        var changed = false
        if width != 0 { changed = moveEdge(.right, of: id, by: width, in: space) || moveEdge(.left, of: id, by: -width, in: space) }
        if height != 0 { changed = moveEdge(.bottom, of: id, by: height, in: space) || moveEdge(.top, of: id, by: -height, in: space) || changed }
        return changed
    }
}
