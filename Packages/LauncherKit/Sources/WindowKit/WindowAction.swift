import CoreGraphics

/// Everything AppLancelot can do to windows. The catalogue follows the Rectangle app, so that its users find their layouts.
public struct WindowAction: Hashable, Sendable {
    public enum Group: String, CaseIterable, Sendable {
        case halves, quarters, thirds, fourths, sixths, size, move, displays, arrange, tiling
    }
    public enum Edge: Sendable { case left, right, top, bottom }
    public enum Arrangement: Sendable { case grid, rows, columns, appGrid, cascade, appCascade, mirror }

    public enum Kind: Sendable {
        /// A part of the screen, from 0 to 1 with the origin at the top left. When `rotates`, a portrait screen swaps both axes.
        case place(CGRect, rotates: Bool)
        /// One cell of a grid; rows and columns are counted from 0.
        case cell(column: Int, columns: Int, row: Int, rows: Int, rotates: Bool)
        case fillHeight, center, centerProminently, restore, fullScreen
        /// -1, 0 or 1 step on each axis.
        case resize(width: Int, height: Int)
        /// Twice or half the size, on the given side.
        case double(Edge), halve(Edge)
        case move(Edge)
        /// 1 for the next display, -1 for the previous one.
        case displayStep(Int)
        /// Displays from left to right, counted from 1.
        case display(Int)
        case arrange(Arrangement)
        case toggleTiling, toggleFloating, toggleSplit
        /// In the tiling: give the focus to the next window, trade places with it, or go and settle beside it.
        case focus(Edge), swap(Edge), push(Edge)
    }

    /// Stable: it is saved in the usage history.
    public let id: String
    public let group: Group
    public let kind: Kind

    public static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// The part of a landscape screen this action covers, for its icon.
    public var unitFrame: CGRect? { unitFrame(portrait: false) }

    public var isCell: Bool { if case .cell = kind { true } else { false } }

    func unitFrame(portrait: Bool) -> CGRect? {
        let unit: CGRect, rotates: Bool
        switch kind {
        case .place(let r, let turns): (unit, rotates) = (r, turns)
        case .cell(let column, let columns, let row, let rows, let turns):
            let w = 1 / Double(columns), h = 1 / Double(rows)
            (unit, rotates) = (CGRect(x: Double(column) * w, y: Double(row) * h, width: w, height: h), turns)
        default: return nil
        }
        return portrait && rotates ? CGRect(x: unit.minY, y: unit.minX, width: unit.height, height: unit.width) : unit
    }

    // MARK: Catalogue

    public static let all: [WindowAction] = {
        let third = 1.0 / 3
        var all: [WindowAction] = []
        func add(_ group: Group, _ id: String, _ kind: Kind) { all.append(WindowAction(id: id, group: group, kind: kind)) }
        func place(_ group: Group, _ id: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double, rotates: Bool = false) {
            add(group, id, .place(CGRect(x: x, y: y, width: w, height: h), rotates: rotates))
        }
        func grid(_ group: Group, _ columns: Int, _ rows: Int, rotates: Bool = false) {
            for row in 0..<rows {
                for column in 0..<columns {
                    add(group, "cell\(columns)x\(rows)-\(column + 1)-\(row + 1)", .cell(column: column, columns: columns, row: row, rows: rows, rotates: rotates))
                }
            }
        }
        place(.halves, "leftHalf", 0, 0, 0.5, 1)
        place(.halves, "rightHalf", 0.5, 0, 0.5, 1)
        place(.halves, "centerHalf", 0.25, 0, 0.5, 1, rotates: true)
        place(.halves, "topHalf", 0, 0, 1, 0.5)
        place(.halves, "bottomHalf", 0, 0.5, 1, 0.5)

        place(.quarters, "topLeft", 0, 0, 0.5, 0.5)
        place(.quarters, "topRight", 0.5, 0, 0.5, 0.5)
        place(.quarters, "bottomLeft", 0, 0.5, 0.5, 0.5)
        place(.quarters, "bottomRight", 0.5, 0.5, 0.5, 0.5)

        place(.thirds, "leftThird", 0, 0, third, 1, rotates: true)
        place(.thirds, "centerThird", third, 0, third, 1, rotates: true)
        place(.thirds, "rightThird", 2 * third, 0, third, 1, rotates: true)
        place(.thirds, "leftTwoThirds", 0, 0, 2 * third, 1, rotates: true)
        place(.thirds, "centerTwoThirds", third / 2, 0, 2 * third, 1, rotates: true)
        place(.thirds, "rightTwoThirds", third, 0, 2 * third, 1, rotates: true)
        place(.thirds, "topThird", 0, 0, 1, third)
        place(.thirds, "middleThird", 0, third, 1, third)
        place(.thirds, "bottomThird", 0, 2 * third, 1, third)
        place(.thirds, "topTwoThirds", 0, 0, 1, 2 * third)
        place(.thirds, "bottomTwoThirds", 0, third, 1, 2 * third)
        place(.thirds, "topLeftTwoThirds", 0, 0, 2 * third, 0.5, rotates: true)
        place(.thirds, "topRightTwoThirds", third, 0, 2 * third, 0.5, rotates: true)
        place(.thirds, "bottomLeftTwoThirds", 0, 0.5, 2 * third, 0.5, rotates: true)
        place(.thirds, "bottomRightTwoThirds", third, 0.5, 2 * third, 0.5, rotates: true)

        grid(.fourths, 4, 1, rotates: true)
        place(.fourths, "leftThreeFourths", 0, 0, 0.75, 1, rotates: true)
        place(.fourths, "centerThreeFourths", 0.125, 0, 0.75, 1, rotates: true)
        place(.fourths, "rightThreeFourths", 0.25, 0, 0.75, 1, rotates: true)

        grid(.sixths, 3, 2, rotates: true)
        grid(.sixths, 6, 1)

        place(.size, "fill", 0, 0, 1, 1)
        place(.size, "almostFill", 0.05, 0.05, 0.9, 0.9)
        add(.size, "fillHeight", .fillHeight)
        add(.size, "fullScreen", .fullScreen)
        add(.size, "larger", .resize(width: 1, height: 1))
        add(.size, "smaller", .resize(width: -1, height: -1))
        add(.size, "wider", .resize(width: 1, height: 0))
        add(.size, "narrower", .resize(width: -1, height: 0))
        add(.size, "taller", .resize(width: 0, height: 1))
        add(.size, "shorter", .resize(width: 0, height: -1))
        for (name, edge) in [("Left", Edge.left), ("Right", .right), ("Up", .top), ("Down", .bottom)] {
            add(.size, "double\(name)", .double(edge))
        }
        for (name, edge) in [("Left", Edge.left), ("Right", .right), ("Up", .top), ("Down", .bottom)] {
            add(.size, "halve\(name)", .halve(edge))
        }
        add(.size, "restore", .restore)

        add(.move, "center", .center)
        add(.move, "centerProminently", .centerProminently)
        add(.move, "moveLeft", .move(.left))
        add(.move, "moveRight", .move(.right))
        add(.move, "moveUp", .move(.top))
        add(.move, "moveDown", .move(.bottom))

        add(.displays, "nextDisplay", .displayStep(1))
        add(.displays, "previousDisplay", .displayStep(-1))
        for n in 1...9 { add(.displays, "display\(n)", .display(n)) }

        add(.arrange, "arrangeGrid", .arrange(.grid))
        add(.arrange, "arrangeRows", .arrange(.rows))
        add(.arrange, "arrangeColumns", .arrange(.columns))
        add(.arrange, "arrangeAppGrid", .arrange(.appGrid))
        add(.arrange, "cascade", .arrange(.cascade))
        add(.arrange, "cascadeApp", .arrange(.appCascade))
        add(.arrange, "mirror", .arrange(.mirror))

        add(.tiling, "toggleTiling", .toggleTiling)
        add(.tiling, "toggleFloating", .toggleFloating)
        add(.tiling, "toggleSplit", .toggleSplit)
        let edges = [("Left", Edge.left), ("Right", .right), ("Up", .top), ("Down", .bottom)]
        for (name, edge) in edges { add(.tiling, "focus\(name)", .focus(edge)) }
        for (name, edge) in edges { add(.tiling, "swap\(name)", .swap(edge)) }
        for (name, edge) in edges { add(.tiling, "push\(name)", .push(edge)) }
        return all
    }()

    private static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    public static func named(_ id: String) -> WindowAction? { byID[id] }
}
