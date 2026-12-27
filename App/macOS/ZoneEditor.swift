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
        let stack = NSStackView(views: [help, controls])
        stack.orientation = .vertical
        stack.spacing = 12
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
    private var history: [ZoneGrid] = []
    private var pointer: NSPoint? { didSet { needsDisplay = true } }
    private var isHorizontal = false { didSet { needsDisplay = true } }

    override var zoneOpacity: Double { 0.3 }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func apply(_ new: ZoneGrid) {
        guard new != grid else { return }
        remember(grid)
        grid = new
    }
    func undo() {
        guard let last = history.popLast() else { return NSSound.beep() }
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

    /// Where a click would split the zone: the pointer, drawn to the middle and the thirds.
    private func cut(at p: NSPoint) -> (zone: Int, position: Double)? {
        let u = unit(p)
        guard let i = grid.zone(at: u) else { return nil }
        let z = grid.zones[i]
        let start: Double = isHorizontal ? z.minY : z.minX
        let length: Double = isHorizontal ? z.height : z.width
        let value: Double = isHorizontal ? u.y : u.x
        let points: Double = isHorizontal ? bounds.height : bounds.width
        let marks: [Double] = [start + length / 2, start + length / 3, start + 2 * length / 3]
        let snapped = marks.first { abs($0 - value) * points < 12 }
        return (i, snapped ?? value)
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseExited(with event: NSEvent) { pointer = nil }
    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        isHorizontal = event.modifierFlags.contains(.shift)
        pointer = p
        switch divider(at: p)?.vertical {
        case true?: NSCursor.resizeLeftRight.set()
        case false?: NSCursor.resizeUpDown.set()
        case nil: NSCursor.arrow.set()
        }
    }
    override func flagsChanged(with event: NSEvent) { isHorizontal = event.modifierFlags.contains(.shift) }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        isHorizontal = event.modifierFlags.contains(.shift)
        if let d = divider(at: p) { gesture = .divider(d, start: grid) } else if let zone = grid.zone(at: unit(p)) { gesture = .press(zone: zone, at: p) }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil), u = unit(p)
        pointer = nil
        switch gesture {
        case .divider(let d, let start):
            var moved = start
            // Whole percents, so that both sides are easy to match on another screen.
            moved.move(d, to: ((d.vertical ? u.x : u.y) * 100).rounded() / 100)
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
            highlighted = []
            pointer = p
        }
        switch gesture {
        case .divider(_, let start): if grid != start { remember(start) }
        case .join: if highlighted.count > 1 { var joined = grid; joined.merge(highlighted); apply(joined) }
        case .press:
            guard let (zone, position) = cut(at: p) else { return }
            var split = grid
            if split.split(zone, vertical: !isHorizontal, at: position) { apply(split) } else { NSSound.beep() }
        case .none: break
        }
    }

    override func keyDown(with event: NSEvent) {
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

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard case .none = gesture, let pointer, divider(at: pointer) == nil, let (zone, position) = cut(at: pointer) else { return }
        let rect = frame(of: grid.zones[zone]).insetBy(dx: 8, dy: 8)
        let line = NSBezierPath()
        if isHorizontal {
            line.move(to: NSPoint(x: rect.minX, y: position * bounds.height))
            line.line(to: NSPoint(x: rect.maxX, y: position * bounds.height))
        } else {
            line.move(to: NSPoint(x: position * bounds.width, y: rect.minY))
            line.line(to: NSPoint(x: position * bounds.width, y: rect.maxY))
        }
        line.lineWidth = 3
        line.setLineDash([10, 6], count: 2, phase: 0)
        NSColor.white.setStroke()
        line.stroke()
    }

    override func drawLabel(_ i: Int, _ zone: CGRect, in rect: NSRect) {
        super.drawLabel(i, zone, in: rect)
        draw("\(Int((zone.width * 100).rounded())) × \(Int((zone.height * 100).rounded())) %", size: 14, at: NSPoint(x: rect.midX, y: rect.midY + min(56, rect.height / 3) * 0.6 + 14))
    }
}
