import AppKit
import WindowKit

/// Full-screen editor of the custom grid: click to split, drag a line to move it, drag across zones to join them.
final class ZoneEditor: NSObject, NSWindowDelegate {
    private final class EditorWindow: NSWindow { override var canBecomeKey: Bool { true } }

    let view = ZoneEditorView()
    let window: NSWindow
    private let screen: NSScreen
    private let store: ZoneStore
    private let onClose: () -> Void
    private let undoButton = NSButton()

    static let templates: [(title: String, grid: ZoneGrid)] = {
        let t = 1.0 / 3
        return [
            (String(localized: "Two Columns"), ZoneGrid(columns: [0.5, 0.5])),
            (String(localized: "Three Columns"), ZoneGrid(columns: [t, t, t])),
            (String(localized: "Wide Center"), ZoneStore.standard),
            (String(localized: "2 × 2 Grid"), ZoneGrid(columns: [0.5, 0.5], rows: [0.5, 0.5])),
            (String(localized: "3 × 2 Grid"), ZoneGrid(columns: [t, t, t], rows: [0.5, 0.5])),
            (String(localized: "Main and Side"), ZoneGrid(zones: [CGRect(x: 0, y: 0, width: 2 * t, height: 1), CGRect(x: 2 * t, y: 0, width: t, height: 0.5), CGRect(x: 2 * t, y: 0.5, width: t, height: 0.5)])!),
            (String(localized: "One Zone"), ZoneGrid(columns: [1])),
        ]
    }()

    init(screen: NSScreen, store: ZoneStore, gap: Double, onClose: @escaping () -> Void) {
        (self.screen, self.store, self.onClose) = (screen, store, onClose)
        window = EditorWindow(contentRect: screen.visibleFrame, styleMask: .borderless, backing: .buffered, defer: false)
        super.init()
        window.level = .modalPanel
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isOpaque = false
        window.backgroundColor = .black.withAlphaComponent(0.45)
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        window.animationBehavior = .none
        window.title = String(localized: "Custom Grid")
        view.grid = store.grid(for: screen)
        view.gap = gap
        view.onChange = { [weak self] in self?.undoButton.isEnabled = self?.view.canUndo ?? false }
        view.onCancel = { [weak self] in self?.close() }
        view.onSave = { [weak self] in self?.save() }
        window.contentView = view
        addToolbar()
    }

    func show() {
        window.setFrame(screen.visibleFrame, display: true)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
    }

    private func close() {
        window.orderOut(nil)
        onClose()
    }

    @objc private func save() {
        store.save(view.grid, for: screen)
        close()
    }
    @objc private func cancel() { close() }
    @objc private func undo() { view.undo() }
    @objc private func chooseTemplate(_ sender: NSPopUpButton) {
        let i = sender.indexOfSelectedItem - 1
        if Self.templates.indices.contains(i) { view.apply(Self.templates[i].grid) }
        window.makeFirstResponder(view)
    }

    private func addToolbar() {
        let help = NSTextField(labelWithString: String(localized: "Click to split. Hold ⇧ for a horizontal line. Drag a line to move it. Drag from one zone to another to join them."))
        help.textColor = .labelColor
        help.font = .systemFont(ofSize: 13)
        let fine = NSTextField(labelWithString: String(localized: "Arrow keys move the line under the pointer by 1 point, or by 10 with ⇧. Hold ⌥ to ignore the guides."))
        fine.textColor = .secondaryLabelColor
        fine.font = .systemFont(ofSize: 13)
        let templates = NSPopUpButton(frame: .zero, pullsDown: true)
        templates.addItem(withTitle: String(localized: "Templates"))
        templates.addItems(withTitles: Self.templates.map(\.title))
        templates.target = self
        templates.action = #selector(chooseTemplate)
        undoButton.title = String(localized: "Undo")
        undoButton.bezelStyle = .push
        undoButton.target = self
        undoButton.action = #selector(undo)
        undoButton.isEnabled = false
        let cancelButton = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancel))
        let saveButton = NSButton(title: String(localized: "Save"), target: self, action: #selector(save))
        saveButton.keyEquivalent = "\r"
        let controls = NSStackView(views: [templates, undoButton, cancelButton, saveButton])
        controls.spacing = 10
        let stack = NSStackView(views: [help, fine, controls])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.setCustomSpacing(4, after: help)
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 22, bottom: 16, right: 22)
        let glass = NSGlassEffectView()
        glass.cornerRadius = 20
        glass.contentView = stack
        glass.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(glass)
        NSLayoutConstraint.activate([
            glass.centerXAnchor.constraint(equalTo: view.centerXAnchor), glass.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -40),
            stack.leadingAnchor.constraint(equalTo: glass.leadingAnchor), stack.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            stack.topAnchor.constraint(equalTo: glass.topAnchor), stack.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
            help.leadingAnchor.constraint(greaterThanOrEqualTo: stack.leadingAnchor, constant: 22),
            help.trailingAnchor.constraint(lessThanOrEqualTo: stack.trailingAnchor, constant: -22),
        ])
    }
}

final class ZoneEditorView: ZoneView {
    var onChange: () -> Void = {}
    var onCancel: () -> Void = {}
    var onSave: () -> Void = {}
    var canUndo: Bool { !history.isEmpty }

    private enum Gesture { case none, press(zone: Int, at: NSPoint), join(from: Int), divider(ZoneGrid.Divider, start: ZoneGrid) }
    private var gesture = Gesture.none
    /// Where the line being moved is, and where the pointer is along it.
    private var held: (position: Double, along: Double)?
    /// The line the arrow keys move: it stays theirs, wherever it goes, until the pointer moves away.
    private struct Selection { let vertical: Bool, along: Double; var position: Double, isRemembered = false; let pointer: NSPoint }
    private var selected: Selection? { didSet { needsDisplay = true } }
    private var history: [ZoneGrid] = []
    private var pointer: NSPoint? { didSet { needsDisplay = true } }
    private var flags: NSEvent.ModifierFlags = [] { didSet { needsDisplay = true } }
    private var isHorizontal: Bool { flags.contains(.shift) }

    override var zoneOpacity: Double { 0.3 }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func apply(_ new: ZoneGrid) {
        selected = nil
        guard new != grid else { return }
        remember(grid)
        grid = new
    }
    func undo() {
        guard let last = history.popLast() else { return NSSound.beep() }
        selected = nil
        grid = last
        onChange()
    }
    private func remember(_ old: ZoneGrid) {
        history.append(old)
        onChange()
    }

    // MARK: Mouse

    private func unit(_ p: NSPoint) -> CGPoint { CGPoint(x: min(max(p.x / bounds.width, 0), 0.9999), y: min(max(p.y / bounds.height, 0), 0.9999)) }

    private func divider(at p: NSPoint) -> ZoneGrid.Divider? {
        let u = unit(p)
        return grid.dividers.first { d in
            let (across, along, points) = d.vertical ? (u.x, u.y, bounds.width) : (u.y, u.x, bounds.height)
            let distance: Double = abs(d.position - across) * points
            return distance < 7 && d.range.contains(along)
        }
    }

    /// To the point, unless one of the marks is close. ⌥ ignores the marks.
    private func place(_ value: Double, vertical: Bool, marks: [Double]) -> Double {
        let points: Double = vertical ? bounds.width : bounds.height
        if !flags.contains(.option), let mark = marks.min(by: { abs($0 - value) < abs($1 - value) }), abs(mark - value) * points < 6 { return mark }
        return (value * points).rounded() / points
    }

    /// Lines in the same direction, to align with.
    private func lines(vertical: Bool, in grid: ZoneGrid, except d: ZoneGrid.Divider? = nil) -> [Double] {
        grid.dividers.filter { $0.vertical == vertical && $0 != d }.map(\.position)
    }

    /// Where a click would split the zone: the pointer, drawn to the middle, the thirds and the other lines.
    private func cut(at p: NSPoint) -> (zone: Int, position: Double)? {
        let u = unit(p)
        guard let i = grid.zone(at: u) else { return nil }
        let z = grid.zones[i]
        let start: Double = isHorizontal ? z.minY : z.minX
        let length: Double = isHorizontal ? z.height : z.width
        let value: Double = isHorizontal ? u.y : u.x
        let marks: [Double] = [start + length / 2, start + length / 3, start + 2 * length / 3]
        return (i, place(value, vertical: !isHorizontal, marks: marks + lines(vertical: !isHorizontal, in: grid)))
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseExited(with event: NSEvent) { pointer = nil }
    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        flags = event.modifierFlags
        // A hand resting on the mouse does not take the line away from the arrow keys.
        if let selected, hypot(p.x - selected.pointer.x, p.y - selected.pointer.y) < 4 { return }
        selected = nil
        pointer = p
        switch divider(at: p)?.vertical {
        case true?: NSCursor.resizeLeftRight.set()
        case false?: NSCursor.resizeUpDown.set()
        case nil: NSCursor.arrow.set()
        }
    }
    override func flagsChanged(with event: NSEvent) { flags = event.modifierFlags }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        flags = event.modifierFlags
        let hadSelection = selected != nil
        selected = nil
        // With a line in hand no cut is shown, so a click makes none: it only lets go of the line.
        if let d = divider(at: p) { gesture = .divider(d, start: grid) } else if !hadSelection, let zone = grid.zone(at: unit(p)) { gesture = .press(zone: zone, at: p) }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil), u = unit(p)
        pointer = nil
        flags = event.modifierFlags
        switch gesture {
        case .divider(let d, let start):
            var moved = start
            let marks = [0.25, 1.0 / 3, 0.5, 2.0 / 3, 0.75] + lines(vertical: d.vertical, in: start, except: d)
            let position = moved.move(d, to: place(d.vertical ? u.x : u.y, vertical: d.vertical, marks: marks))
            held = (position, min(max(d.vertical ? u.y : u.x, d.range.lowerBound + 0.001), d.range.upperBound - 0.001))
            grid = moved
        case .press(let zone, let from) where hypot(p.x - from.x, p.y - from.y) > 8:
            gesture = .join(from: zone)
            fallthrough
        case .join:
            if case .join(let from) = gesture, let zone = grid.zone(at: u) { highlighted = grid.merged([from, zone]).indices }
        default: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        defer {
            gesture = .none
            held = nil
            highlighted = []
            pointer = p
        }
        switch gesture {
        case .divider(let d, let start):
            if grid != start { remember(start) }
            selected = Selection(vertical: d.vertical, along: held?.along ?? (d.vertical ? unit(p).y : unit(p).x), position: held?.position ?? d.position, pointer: p)
        case .join: if highlighted.count > 1 { var joined = grid; joined.merge(highlighted); apply(joined) }
        case .press:
            guard let (zone, position) = cut(at: p) else { return }
            var split = grid
            if split.split(zone, vertical: !isHorizontal, at: position) { apply(split) } else { NSSound.beep() }
        case .none: break
        }
    }

    /// Moves the line in hand, or the one under the pointer. Steps in a row are undone together.
    private func nudge(vertical: Bool, by points: Double) {
        if selected == nil, let pointer, let d = divider(at: pointer) {
            selected = Selection(vertical: d.vertical, along: d.vertical ? unit(pointer).y : unit(pointer).x, position: d.position, pointer: pointer)
        }
        guard var line = selected, line.vertical == vertical,
              let d = grid.dividers.first(where: { $0.vertical == vertical && abs($0.position - line.position) < 0.00005 && $0.range.contains(line.along) }) else { return NSSound.beep() }
        let length: Double = vertical ? bounds.width : bounds.height
        var moved = grid
        line.position = moved.move(d, to: ((d.position * length).rounded() + points) / length)
        guard moved != grid else { return NSSound.beep() }
        if !line.isRemembered { remember(grid) }
        line.isRemembered = true
        grid = moved
        selected = line
    }

    override func keyDown(with event: NSEvent) {
        let step = event.modifierFlags.contains(.shift) ? 10.0 : 1
        switch event.specialKey {
        case .leftArrow: return nudge(vertical: true, by: -step)
        case .rightArrow: return nudge(vertical: true, by: step)
        case .upArrow: return nudge(vertical: false, by: -step)
        case .downArrow: return nudge(vertical: false, by: step)
        default: break
        }
        switch event.charactersIgnoringModifiers {
        case "\u{1B}": onCancel()
        case "\r", "\u{3}": onSave()
        case "z" where event.modifierFlags.contains(.command): undo()
        default: super.keyDown(with: event)
        }
    }
    /// ⌘Z would otherwise go to the Edit menu.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "z" { undo(); return true }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: Drawing

    /// The zone a click would split, and the two it would become. No parts when they would be too small.
    private struct Cut { let zone: Int, position: Double, parts: [CGRect] }
    private var cut: Cut?

    private func findCut() -> Cut? {
        guard case .none = gesture, selected == nil, let pointer, divider(at: pointer) == nil, let (zone, position) = cut(at: pointer) else { return nil }
        var split = grid
        return Cut(zone: zone, position: position, parts: split.split(zone, vertical: !isHorizontal, at: position) ? Array(split.zones[zone...zone + 1]) : [])
    }

    override func draw(_ dirtyRect: NSRect) {
        cut = findCut()
        super.draw(dirtyRect)
        if let cut { drawCut(cut) }
        if let (vertical, position, along) = line { drawSides(vertical: vertical, position: position, along: along) }
    }

    private func drawCut(_ cut: Cut) {
        let rect = frame(of: grid.zones[cut.zone]).insetBy(dx: 8, dy: 8)
        let line = NSBezierPath()
        if isHorizontal {
            line.move(to: NSPoint(x: rect.minX, y: cut.position * bounds.height))
            line.line(to: NSPoint(x: rect.maxX, y: cut.position * bounds.height))
        } else {
            line.move(to: NSPoint(x: cut.position * bounds.width, y: rect.minY))
            line.line(to: NSPoint(x: cut.position * bounds.width, y: rect.maxY))
        }
        line.lineWidth = 3
        line.setLineDash([10, 6], count: 2, phase: 0)
        NSColor.white.withAlphaComponent(cut.parts.isEmpty ? 0.35 : 1).setStroke()
        line.stroke()
        for part in cut.parts {
            let share = isHorizontal ? "↕ \(percent(part.height)) %" : "↔ \(percent(part.width)) %"
            drawLabel(share, size: 36, part, in: frame(of: part))
        }
    }

    /// The line under the pointer, or the one being moved.
    private var line: (vertical: Bool, position: Double, along: Double)? {
        if case .divider(let d, _) = gesture, let held { return (d.vertical, held.position, held.along) }
        if let selected { return (selected.vertical, selected.position, selected.along) }
        guard case .none = gesture, let pointer, let d = divider(at: pointer) else { return nil }
        return (d.vertical, d.position, d.vertical ? unit(pointer).y : unit(pointer).x)
    }

    /// Beside a line, the size of the zone on each side of it.
    private func drawSides(vertical: Bool, position: Double, along: Double) {
        for side in [-1.0, 1] {
            let near = position + side * 0.001
            guard let i = grid.zone(at: vertical ? CGPoint(x: near, y: along) : CGPoint(x: along, y: near)) else { continue }
            let zone = grid.zones[i], window = frame(of: zone).size
            let size = "\(percent(vertical ? zone.width : zone.height)) % · \(Int((vertical ? window.width : window.height).rounded())) pt"
            let text = vertical ? (side < 0 ? "← \(size)" : "\(size) →") : (side < 0 ? "↑ \(size)" : "↓ \(size)")
            let box = NSSize(width: 150, height: 30)
            var center = vertical ? NSPoint(x: position * bounds.width + side * (box.width / 2 + 14), y: along * bounds.height)
                : NSPoint(x: along * bounds.width, y: position * bounds.height + side * (box.height / 2 + 14))
            center.x = min(max(center.x, box.width / 2 + 4), bounds.width - box.width / 2 - 4)
            center.y = min(max(center.y, box.height / 2 + 4), bounds.height - box.height / 2 - 4)
            NSColor.black.withAlphaComponent(0.8).setFill()
            NSBezierPath(roundedRect: NSRect(x: center.x - box.width / 2, y: center.y - box.height / 2, width: box.width, height: box.height), xRadius: 10, yRadius: 10).fill()
            draw(text, size: 14, at: center)
        }
    }

    override func drawLabel(_ i: Int, _ zone: CGRect, in rect: NSRect) {
        // The zones it would become have theirs instead.
        if let cut, cut.zone == i, !cut.parts.isEmpty { return }
        drawLabel("\(i + 1)", size: 56, zone, in: rect)
    }

    /// A title, then the share of the screen and the size a window will have, gaps left out.
    private func drawLabel(_ title: String, size: CGFloat, _ zone: CGRect, in rect: NSRect) {
        let window = frame(of: zone).size
        let small = min(15, rect.width / 8, rect.height / 6), big = min(size, rect.height / 3, rect.width / 4)
        draw(title, size: big, at: NSPoint(x: rect.midX, y: rect.midY - small * 1.4))
        let top = rect.midY - small * 1.4 + big * 0.6 + small
        draw("\(percent(zone.width)) × \(percent(zone.height)) %", size: small, at: NSPoint(x: rect.midX, y: top))
        draw("\(Int(window.width.rounded())) × \(Int(window.height.rounded())) pt", size: small, at: NSPoint(x: rect.midX, y: top + small * 1.4))
    }

    /// One decimal at most, for the thirds.
    private func percent(_ share: Double) -> String { (share * 100).formatted(.number.precision(.fractionLength(0...1))) }
}
