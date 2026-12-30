import AppKit
import Carbon
import LauncherKit
import WindowKit

enum LauncherLayout {
    static let width = 640.0, fieldHeight = 60.0, rowHeight = 44.0, padding = 8.0, radius = 22.0, iconSize = 32.0
    static let maxRows = 8
    static func height(rows: Int) -> Double { fieldHeight + (rows == 0 ? 0 : Double(rows) * rowHeight + padding) }
}

/// Floats above other apps, full screen ones included, and takes the keyboard without activating AppLancelot.
private final class LauncherPanel: NSPanel {
    /// Sees the keys first, and returns true to keep them.
    var onKey: (NSEvent) -> Bool = { _ in false }
    override var canBecomeKey: Bool { true }
    override func sendEvent(_ event: NSEvent) {
        if event.type != .keyDown || !onKey(event) { super.sendEvent(event) }
    }
    /// Keys held with ⌘ or ⌃ come here before `sendEvent`.
    override func performKeyEquivalent(with event: NSEvent) -> Bool { onKey(event) || super.performKeyEquivalent(with: event) }
}

final class LauncherController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    var onWindowAction: (WindowAction) -> Void = { _ in }
    var onOpenWindow: (OpenWindow) -> Void = { window in Task { await AppLibrary.focus(window) } }
    private let library: AppLibrary
    private let hotKeys: HotKeys
    private let shortcuts: AppShortcuts
    /// What the selected row says while its shortcut is being recorded.
    private var recording: String?
    private let panel: LauncherPanel
    private let field = NSTextField()
    private let emptyLabel = NSTextField(labelWithString: String(localized: "No result"))
    private var rows: [ResultRow] = []
    private var results: [Entry] = []
    private var selection = 0
    private var windowReading: Task<Void, Never>?
    /// Top edge and centre of the panel, which stay put while the list grows.
    private var anchor = NSPoint.zero

    var isVisible: Bool { panel.isVisible }
    #if DEBUG
    var window: NSWindow { panel }
    var resultNames: [String] { results.map(\.name) }
    var selectedIndex: Int { selection }
    var recordingText: String? { recording }
    #endif

    init(library: AppLibrary, hotKeys: HotKeys, shortcuts: AppShortcuts) {
        self.library = library
        self.hotKeys = hotKeys
        self.shortcuts = shortcuts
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

    /// `explaining` tells how to give an app its shortcut.
    func show(explaining: Bool = false) {
        let prompt = explaining ? String(localized: "Choose an App, Then Press ⌘K") : String(localized: "Search Apps and Actions")
        if field.placeholderString != prompt { field.placeholderString = prompt }
        stopRecording()
        field.stringValue = ""
        place()
        update()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        windowReading?.cancel()
        windowReading = Task {
            await library.readOpenWindows(of: WindowController.regularApps)
            // Usually there before the first key. If not, a choice already made with the arrows stays as it is.
            if !Task.isCancelled, !library.openWindows.isEmpty, !field.stringValue.isEmpty, selection == 0, recording == nil { update() }
        }
    }

    func hide() {
        stopRecording()
        panel.orderOut(nil)
        windowReading?.cancel()
        library.forgetOpenWindows()
    }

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
        stopRecording()
        results = library.results(for: field.stringValue, limit: LauncherLayout.maxRows)
        selection = 0
        for (i, row) in rows.enumerated() {
            row.isHidden = i >= results.count
            if i < results.count { fill(row, i) }
        }
        let searching = !field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
        emptyLabel.isHidden = !(searching && results.isEmpty)
        highlight()
        resize(rows: emptyLabel.isHidden ? results.count : 1)
    }

    private func fill(_ row: ResultRow, _ i: Int) {
        let detail: String? = switch results[i].target {
        case .app(let path): (i == selection ? recording : nil) ?? shortcuts.label(for: path)
        case .open(_, let app, _): app
        case .window: nil
        }
        row.show(results[i].name, icon: library.icon(for: results[i]), detail: detail ?? "")
    }

    private func highlight() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (i, row) in rows.enumerated() { row.isSelected = i == selection && i < results.count }
    }

    private func move(_ step: Int) {
        guard !results.isEmpty else { return }
        stopRecording()
        selection = (selection + step + results.count) % results.count
        highlight()
        // The keyboard stays in the field: without this, VoiceOver would not read the selected app.
        announce(results[selection].name)
    }

    private func announce(_ text: String) {
        NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    private func open(_ index: Int) {
        guard results.indices.contains(index) else { return NSSound.beep() }
        let entry = results[index]
        hide()
        switch entry.target {
        case .app(let path): openApp(entry.name, at: URL(filePath: path)) { [library] in library.recordLaunch(of: entry) }
        case .window(let action):
            library.recordLaunch(of: entry)
            onWindowAction(action)
        case .open(let window, _, _): onOpenWindow(window)
        }
    }

    func openApp(_ name: String, at url: URL, then done: @escaping @MainActor () -> Void = {}) {
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
            let message = error?.localizedDescription
            Task { @MainActor in
                guard let message else { return done() }
                let alert = NSAlert()
                alert.messageText = String(localized: "\(name) could not be opened.")
                alert.informativeText = message
                NSApp.activate()
                alert.runModal()
            }
        }
    }

    // MARK: Recording a shortcut

    private var selectedPath: String? {
        guard results.indices.contains(selection), case .app(let path) = results[selection].target else { return nil }
        return path
    }

    /// ⌘K on an app, then the shortcut itself.
    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard recording != nil else {
            guard flags == .command, event.charactersIgnoringModifiers?.lowercased() == "k" else { return false }
            guard selectedPath != nil else { NSSound.beep(); return true }
            hotKeys.capture = { [weak self] in self?.record($0) }
            say(String(localized: "Type a shortcut, or ⌫ for none"))
            return true
        }
        switch Int(event.keyCode) {
        case kVK_Escape where flags.isEmpty: stopRecording()
        case kVK_Delete where flags.isEmpty:
            if let selectedPath { shortcuts.remove(selectedPath) }
            stopRecording()
        default: record(KeyCombo(event))
        }
        return true
    }

    private func record(_ combo: KeyCombo) {
        guard let selectedPath else { return stopRecording() }
        if let problem = shortcuts.set(combo, for: selectedPath) { return say(problem) }
        stopRecording()
        announce(combo.label)
    }

    private func say(_ text: String) {
        recording = text
        fill(rows[selection], selection)
        announce(text)
    }

    private func stopRecording() {
        hotKeys.capture = nil
        guard recording != nil else { return }
        recording = nil
        if results.indices.contains(selection) { fill(rows[selection], selection) }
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
        panel.onKey = { [weak self] in self?.handle($0) ?? false }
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
