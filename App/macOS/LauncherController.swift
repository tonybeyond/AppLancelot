import AppKit
import LauncherKit
import WindowKit

enum LauncherLayout {
    static let width = 640.0, fieldHeight = 60.0, rowHeight = 44.0, padding = 8.0, radius = 22.0, iconSize = 32.0
    static let maxRows = 8
    static func height(rows: Int) -> Double { fieldHeight + (rows == 0 ? 0 : Double(rows) * rowHeight + padding) }
}

/// Floats above other apps, full screen ones included, and takes the keyboard without activating AppLancelot.
private final class LauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class LauncherController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    var onWindowAction: (WindowAction) -> Void = { _ in }
    private let library: AppLibrary
    private let panel: LauncherPanel
    private let field = NSTextField()
    private let emptyLabel = NSTextField(labelWithString: String(localized: "No result"))
    private var rows: [ResultRow] = []
    private var results: [Entry] = []
    private var selection = 0
    /// Top edge and centre of the panel, which stay put while the list grows.
    private var anchor = NSPoint.zero

    var isVisible: Bool { panel.isVisible }
    #if DEBUG
    var window: NSWindow { panel }
    var resultNames: [String] { results.map(\.name) }
    var selectedIndex: Int { selection }
    #endif

    init(library: AppLibrary) {
        self.library = library
        panel = LauncherPanel(contentRect: NSRect(x: 0, y: 0, width: LauncherLayout.width, height: LauncherLayout.fieldHeight),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        build()
    }

    // MARK: Showing

    /// Builds and draws everything once, hidden, so that the first opening is as fast as the next ones.
    func prepare() {
        place()
        update()
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
    }

    func toggle() { panel.isVisible ? hide() : show() }

    func show() {
        field.stringValue = ""
        place()
        update()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    func hide() { panel.orderOut(nil) }

    func drawNow() {
        panel.displayIfNeeded()
        CATransaction.flush()
    }

    func windowDidResignKey(_ notification: Notification) { hide() }

    func libraryChanged() {
        update()
        // The favourites are what an opening shows first.
        library.results(for: "", limit: LauncherLayout.maxRows).forEach { _ = library.icon(for: $0) }
    }

    // MARK: Results

    func setQuery(_ query: String) {
        field.stringValue = query
        update()
    }

    private func update() {
        // Results must appear at once, without Core Animation's default 0.25 s transitions.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        results = library.results(for: field.stringValue, limit: LauncherLayout.maxRows)
        selection = 0
        for (i, row) in rows.enumerated() {
            row.isHidden = i >= results.count
            if i < results.count { row.show(results[i].name, icon: library.icon(for: results[i])) }
        }
        let searching = !field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
        emptyLabel.isHidden = !(searching && results.isEmpty)
        highlight()
        resize(rows: emptyLabel.isHidden ? results.count : 1)
    }

    private func highlight() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (i, row) in rows.enumerated() { row.isSelected = i == selection && i < results.count }
    }

    private func move(_ step: Int) {
        guard !results.isEmpty else { return }
        selection = (selection + step + results.count) % results.count
        highlight()
        // The keyboard stays in the field: without this, VoiceOver would not read the selected app.
        NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [
            .announcement: results[selection].name, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    private func open(_ index: Int) {
        guard results.indices.contains(index) else { return NSSound.beep() }
        let entry = results[index]
        hide()
        switch entry.target {
        case .app(let path): openApp(entry, at: path)
        case .window(let action):
            library.recordLaunch(of: entry)
            onWindowAction(action)
        }
    }

    private func openApp(_ app: Entry, at path: String) {
        NSWorkspace.shared.openApplication(at: URL(filePath: path), configuration: .init()) { [library] _, error in
            let message = error?.localizedDescription
            Task { @MainActor in
                guard let message else { return library.recordLaunch(of: app) }
                let alert = NSAlert()
                alert.messageText = String(localized: "\(app.name) could not be opened.")
                alert.informativeText = message
                NSApp.activate()
                alert.runModal()
            }
        }
    }

    // MARK: Keyboard

    func controlTextDidChange(_ notification: Notification) { update() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.moveDown), #selector(NSResponder.insertTab): move(1)
        case #selector(NSResponder.moveUp), #selector(NSResponder.insertBacktab): move(-1)
        case #selector(NSResponder.insertNewline): open(selection)
        case #selector(NSResponder.cancelOperation): hide()
        default: return false
        }
        return true
    }

    // MARK: Layout

    private func place() {
        let mouse = NSEvent.mouseLocation
        guard let area = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? .main)?.visibleFrame else { return }
        anchor = NSPoint(x: area.midX, y: area.maxY - area.height * 0.2)
    }

    private func resize(rows count: Int) {
        let height = LauncherLayout.height(rows: count)
        let frame = NSRect(x: (anchor.x - LauncherLayout.width / 2).rounded(), y: (anchor.y - height).rounded(), width: LauncherLayout.width, height: height)
        guard frame != panel.frame else { return }
        panel.setFrame(frame, display: false)
    }

    private func build() {
        panel.delegate = self
        panel.level = .modalPanel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.title = "AppLancelot"

        let content = FlippedView()
        let glass = NSGlassEffectView()
        glass.cornerRadius = LauncherLayout.radius
        glass.contentView = content
        panel.contentView = glass

        let lens = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!)
        lens.symbolConfiguration = .init(pointSize: 20, weight: .regular)
        lens.contentTintColor = .secondaryLabelColor
        lens.frame = NSRect(x: 18, y: 16, width: 28, height: 28)
        content.addSubview(lens)

        field.placeholderString = String(localized: "Search Apps and Actions")
        field.setAccessibilityLabel(String(localized: "Search Apps and Actions"))
        field.font = .systemFont(ofSize: 24, weight: .regular)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = self
        field.frame = NSRect(x: 56, y: 14, width: LauncherLayout.width - 76, height: 32)
        content.addSubview(field)

        for i in 0..<LauncherLayout.maxRows {
            let row = ResultRow(frame: rowFrame(i))
            row.onClick = { [weak self] in self?.open(i) }
            rows.append(row)
            content.addSubview(row)
        }
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.frame = rowFrame(0).insetBy(dx: 12, dy: 11)
        content.addSubview(emptyLabel)
    }

    private func rowFrame(_ i: Int) -> NSRect {
        NSRect(x: LauncherLayout.padding, y: LauncherLayout.fieldHeight + Double(i) * LauncherLayout.rowHeight,
               width: LauncherLayout.width - 2 * LauncherLayout.padding, height: LauncherLayout.rowHeight)
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
