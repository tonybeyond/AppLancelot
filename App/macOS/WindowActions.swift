import AppKit
import Carbon
import LauncherKit
import WindowKit

extension WindowAction.Group {
    var title: String {
        switch self {
        case .halves: String(localized: "Halves")
        case .quarters: String(localized: "Quarters")
        case .thirds: String(localized: "Thirds")
        case .fourths: String(localized: "Fourths")
        case .sixths: String(localized: "Sixths")
        case .size: String(localized: "Size")
        case .move: String(localized: "Move")
        case .displays: String(localized: "Displays")
        case .arrange: String(localized: "Arrange Windows")
        case .tiling: String(localized: "Tiling")
        }
    }
}

extension WindowAction {
    private static let titles: [String: String] = [
        "leftHalf": String(localized: "Left Half"), "rightHalf": String(localized: "Right Half"), "centerHalf": String(localized: "Center Half"),
        "topHalf": String(localized: "Top Half"), "bottomHalf": String(localized: "Bottom Half"),
        "topLeft": String(localized: "Top Left"), "topRight": String(localized: "Top Right"),
        "bottomLeft": String(localized: "Bottom Left"), "bottomRight": String(localized: "Bottom Right"),
        "leftThird": String(localized: "Left Third"), "centerThird": String(localized: "Center Third"), "rightThird": String(localized: "Right Third"),
        "leftTwoThirds": String(localized: "Left Two Thirds"), "centerTwoThirds": String(localized: "Center Two Thirds"),
        "rightTwoThirds": String(localized: "Right Two Thirds"),
        "topThird": String(localized: "Top Third"), "middleThird": String(localized: "Middle Third"), "bottomThird": String(localized: "Bottom Third"),
        "topTwoThirds": String(localized: "Top Two Thirds"), "bottomTwoThirds": String(localized: "Bottom Two Thirds"),
        "topLeftTwoThirds": String(localized: "Top Left Two Thirds"), "topRightTwoThirds": String(localized: "Top Right Two Thirds"),
        "bottomLeftTwoThirds": String(localized: "Bottom Left Two Thirds"), "bottomRightTwoThirds": String(localized: "Bottom Right Two Thirds"),
        "leftThreeFourths": String(localized: "Left Three Fourths"), "centerThreeFourths": String(localized: "Center Three Fourths"),
        "rightThreeFourths": String(localized: "Right Three Fourths"),
        "fill": String(localized: "Fill Screen"), "almostFill": String(localized: "Almost Fill Screen"), "fillHeight": String(localized: "Full Height"),
        "fullScreen": String(localized: "Full Screen"),
        "larger": String(localized: "Larger"), "smaller": String(localized: "Smaller"), "wider": String(localized: "Wider"),
        "narrower": String(localized: "Narrower"), "taller": String(localized: "Taller"), "shorter": String(localized: "Shorter"),
        "doubleLeft": String(localized: "Double Width to the Left"), "doubleRight": String(localized: "Double Width to the Right"),
        "doubleUp": String(localized: "Double Height Upwards"), "doubleDown": String(localized: "Double Height Downwards"),
        "halveLeft": String(localized: "Keep Left Half of Window"), "halveRight": String(localized: "Keep Right Half of Window"),
        "halveUp": String(localized: "Keep Top Half of Window"), "halveDown": String(localized: "Keep Bottom Half of Window"),
        "restore": String(localized: "Restore"),
        "center": String(localized: "Center"), "centerProminently": String(localized: "Center Above the Middle"),
        "moveLeft": String(localized: "Move to Left Edge"), "moveRight": String(localized: "Move to Right Edge"),
        "moveUp": String(localized: "Move to Top Edge"), "moveDown": String(localized: "Move to Bottom Edge"),
        "nextDisplay": String(localized: "Next Display"), "previousDisplay": String(localized: "Previous Display"),
        "arrangeGrid": String(localized: "Arrange All in a Grid"), "arrangeRows": String(localized: "Arrange All in Rows"),
        "arrangeColumns": String(localized: "Arrange All in Columns"), "arrangeAppGrid": String(localized: "Arrange This App in a Grid"),
        "cascade": String(localized: "Cascade All"), "cascadeApp": String(localized: "Cascade This App"), "mirror": String(localized: "Mirror All"),
        "toggleTiling": String(localized: "Turn Tiling On or Off"), "toggleFloating": String(localized: "Float or Tile Window"),
        "toggleSplit": String(localized: "Turn the Split"),
        "focusLeft": String(localized: "Focus Left"), "focusRight": String(localized: "Focus Right"),
        "focusUp": String(localized: "Focus Up"), "focusDown": String(localized: "Focus Down"),
        "swapLeft": String(localized: "Swap Left"), "swapRight": String(localized: "Swap Right"),
        "swapUp": String(localized: "Swap Up"), "swapDown": String(localized: "Swap Down"),
        "pushLeft": String(localized: "Send Left"), "pushRight": String(localized: "Send Right"),
        "pushUp": String(localized: "Send Up"), "pushDown": String(localized: "Send Down"),
    ]

    var title: String {
        switch kind {
        case .display(let number): return String(localized: "Display \(number)")
        case .cell(let column, let columns, let row, let rows, _):
            let part = columns * rows == 4 ? String(localized: "Fourth") : String(localized: "Sixth")
            return rows == 1 ? String(localized: "\(part): column \(column + 1)") : String(localized: "\(part): column \(column + 1), row \(row + 1)")
        default: return Self.titles[id] ?? id
        }
    }

    /// The English name, searchable whatever the language.
    var alias: String {
        guard case .cell(let column, let columns, let row, let rows, _) = kind else {
            return id.replacing(/[A-Z]/) { " " + $0.output.lowercased() }
        }
        // Rectangle's names where it has one: "first fourth", "top left sixth".
        let part = columns * rows == 4 ? "fourth" : "sixth"
        if rows == 1 { return "\(["first", "second", "third", "fourth", "fifth", "sixth"][column]) \(part)" }
        return "\(["top", "bottom"][row]) \(["left", "center", "right"][column]) \(part)"
    }

    /// Rectangle's recommended shortcuts. Keys are physical: in the same place on QWERTY, QWERTZ and AZERTY keyboards.
    private static let combos: [String: KeyCombo] = {
        let base = controlKey | optionKey
        let plain = [
            "leftHalf": kVK_LeftArrow, "rightHalf": kVK_RightArrow, "topHalf": kVK_UpArrow, "bottomHalf": kVK_DownArrow,
            "topLeft": kVK_ANSI_U, "topRight": kVK_ANSI_I, "bottomLeft": kVK_ANSI_J, "bottomRight": kVK_ANSI_K,
            "leftThird": kVK_ANSI_D, "centerThird": kVK_ANSI_F, "rightThird": kVK_ANSI_G,
            "leftTwoThirds": kVK_ANSI_E, "centerTwoThirds": kVK_ANSI_R, "rightTwoThirds": kVK_ANSI_T,
            "fill": kVK_Return, "center": kVK_ANSI_C, "restore": kVK_Delete, "larger": kVK_ANSI_Equal, "smaller": kVK_ANSI_Minus,
        ]
        let shifted = ["fillHeight": kVK_UpArrow, "toggleTiling": kVK_ANSI_T, "toggleFloating": kVK_ANSI_F, "toggleSplit": kVK_ANSI_S]
        let command = ["nextDisplay": kVK_RightArrow, "previousDisplay": kVK_LeftArrow]
        return plain.mapValues { KeyCombo(key: $0, modifiers: base) }
            .merging(shifted.mapValues { KeyCombo(key: $0, modifiers: base | shiftKey) }) { a, _ in a }
            .merging(command.mapValues { KeyCombo(key: $0, modifiers: base | cmdKey) }) { a, _ in a }
    }()

    /// While tiling, the arrows work by direction, as in Hyprland, and replace the actions that use them otherwise.
    private static let arrows: [String: KeyCombo] = {
        let base = controlKey | optionKey
        var combos: [String: KeyCombo] = [:]
        for (name, key) in [("Left", kVK_LeftArrow), ("Right", kVK_RightArrow), ("Up", kVK_UpArrow), ("Down", kVK_DownArrow)] {
            combos["focus\(name)"] = KeyCombo(key: key, modifiers: base)
            combos["swap\(name)"] = KeyCombo(key: key, modifiers: base | shiftKey)
            combos["push\(name)"] = KeyCombo(key: key, modifiers: base | cmdKey)
        }
        return combos
    }()

    func combo(tiling: Bool) -> KeyCombo? {
        guard tiling else { return Self.combos[id] }
        if let arrow = Self.arrows[id] { return arrow }
        return Self.combos[id].flatMap { Self.arrows.values.contains($0) ? nil : $0 }
    }

    /// A small screen with the part to cover filled in.
    var icon: NSImage {
        let side = LauncherLayout.iconSize
        guard let unit = unitFrame else {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 17, weight: .medium))
            return image ?? NSImage(size: NSSize(width: side, height: side))
        }
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { bounds in
            let screen = bounds.insetBy(dx: 3, dy: 7)
            let outline = NSBezierPath(roundedRect: screen, xRadius: 4, yRadius: 4)
            outline.lineWidth = 1.5
            outline.stroke()
            let inner = screen.insetBy(dx: 2.5, dy: 2.5)
            let part = NSRect(x: inner.minX + unit.minX * inner.width, y: inner.minY + unit.minY * inner.height,
                              width: unit.width * inner.width, height: unit.height * inner.height)
            let radius = min(2, part.width / 3, part.height / 3)
            NSBezierPath(roundedRect: part, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    private var symbol: String {
        switch kind {
        case .fillHeight: "arrow.up.and.down"
        case .center, .centerProminently: "rectangle.center.inset.filled"
        case .restore: "arrow.uturn.backward"
        case .resize(let width, let height): width + height > 0 ? "plus.magnifyingglass" : "minus.magnifyingglass"
        case .double(.left), .halve(.left): "rectangle.lefthalf.inset.filled"
        case .double(.right), .halve(.right): "rectangle.righthalf.inset.filled"
        case .double(.top), .halve(.top): "rectangle.tophalf.inset.filled"
        case .double(.bottom), .halve(.bottom): "rectangle.bottomhalf.inset.filled"
        case .focus(.left), .push(.left): "arrow.left"
        case .focus(.right), .push(.right): "arrow.right"
        case .focus(.top), .push(.top): "arrow.up"
        case .focus(.bottom), .push(.bottom): "arrow.down"
        case .toggleSplit: "rotate.right"
        case .swap(.top), .swap(.bottom): "arrow.up.arrow.down"
        case .move(.left), .displayStep(-1): "arrow.left.to.line"
        case .move(.right), .displayStep: "arrow.right.to.line"
        case .move(.top): "arrow.up.to.line"
        case .move(.bottom): "arrow.down.to.line"
        case .display: "display"
        case .arrange(.rows): "rectangle.split.1x2"
        case .arrange(.columns): "rectangle.split.2x1"
        case .arrange(.cascade), .arrange(.appCascade): "square.on.square"
        case .arrange(.mirror): "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .arrange, .toggleTiling: "rectangle.split.2x2"
        case .toggleFloating: "macwindow.on.rectangle"
        case .swap: "arrow.left.arrow.right"
        case .place, .cell, .fullScreen: "arrow.up.left.and.arrow.down.right"
        }
    }

    static let entries = all.map { Entry(name: $0.title, target: .window($0), alias: $0.alias) }
}
