import AppKit
import WindowKit

/// Runs window actions on the front app, keeps the tiling up to date, and explains how to allow an app the first time macOS says no.
final class WindowController {
    private static let firstHotKeyID: UInt32 = 100
    private let hotKeys: HotKeys
    private let engine = WindowEngine()
    let zones: ZoneSnapper
    private var editor: ZoneEditor?
    private lazy var outline = FocusOutline()
    private let defaults: UserDefaults
    private var isExplaining = false
    private var observers: [any NSObjectProtocol] = []
    private var pendingLayout: Task<Void, Never>?

    init(hotKeys: HotKeys, defaults: UserDefaults = .standard) {
        self.hotKeys = hotKeys
        self.defaults = defaults
        zones = ZoneSnapper(defaults: defaults)
        defaults.register(defaults: ["windowShortcuts": true])
    }

    func start() {
        updateShortcuts()
        if isTiling { startTiling() }
        if outlinesFocus { outline.start() }
        zones.onDrop = { [weak self] in self?.place($0) }
        zones.start()
    }

    // MARK: Settings

    var shortcutsEnabled: Bool {
        get { defaults.bool(forKey: "windowShortcuts") }
        set {
            defaults.set(newValue, forKey: "windowShortcuts")
            updateShortcuts()
        }
    }

    /// Off at first.
    var outlinesFocus: Bool {
        get { defaults.bool(forKey: "focusOutline") }
        set {
            defaults.set(newValue, forKey: "focusOutline")
            if newValue { outline.start() } else { outline.stop() }
        }
    }

    private(set) var isTiling: Bool {
        get { defaults.bool(forKey: "tiling") }
        set { defaults.set(newValue, forKey: "tiling") }
    }

    func gap(on screen: NSScreen) -> Int { zones.gaps[screen] }

    func setGap(_ gap: Int, on screen: NSScreen) {
        zones.gaps[screen] = gap
        scheduleLayout()
    }

    /// Bundle identifiers of the apps the user keeps out of the tiling.
    private var exceptions: Set<String> {
        get { Set(defaults.stringArray(forKey: "tilingExceptions") ?? []) }
        set { defaults.set(newValue.sorted(), forKey: "tilingExceptions") }
    }

    func tiles(_ app: NSRunningApplication) -> Bool {
        app.bundleIdentifier.map { !exceptions.contains($0) && WindowAccess.isAllowed(bundleID: $0) } ?? false
    }

    /// From the menu: an app macOS does not let us move yet gets the explanation instead.
    func toggleTiles(_ app: NSRunningApplication) {
        guard let id = app.bundleIdentifier else { return }
        guard WindowAccess.isAllowed(bundleID: id) else {
            exceptions.remove(id)
            return explainAccess(to: app)
        }
        exceptions.formSymmetricDifference([id])
        scheduleLayout()
    }

    static var regularApps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated && $0 != .current }
    }

    private func managedApps() -> [ManagedApp] {
        let exceptions = exceptions
        return Self.regularApps.map { ManagedApp(pid: $0.processIdentifier, bundleID: $0.bundleIdentifier, tiles: !exceptions.contains($0.bundleIdentifier ?? "")) }
    }

    private static var areas: [CGRect] {
        NSScreen.screens.map(\.area)
    }

    // MARK: Actions

    private func updateShortcuts() {
        // All released first: the arrows change hands with the tiling.
        for i in WindowAction.all.indices { hotKeys.unregister(id: Self.firstHotKeyID + UInt32(i)) }
        for (i, action) in WindowAction.all.enumerated() {
            let id = Self.firstHotKeyID + UInt32(i)
            guard shortcutsEnabled, let combo = action.combo(tiling: isTiling) else { continue }
            if !hotKeys.register(combo, id: id, action: { [weak self] in self?.perform(action) }) {
                NSLog("AppLancelot: shortcut refused for \(action.id)")
            }
        }
    }

    /// The action that answers to a shortcut, with or without the tiling.
    func action(for combo: KeyCombo) -> WindowAction? {
        guard shortcutsEnabled else { return nil }
        return WindowAction.all.first { $0.combo(tiling: isTiling) == combo } ?? WindowAction.all.first { $0.combo(tiling: !isTiling) == combo }
    }

    func perform(_ action: WindowAction) {
        if case .toggleTiling = action.kind { return toggleTiling() }
        guard let app = NSWorkspace.shared.frontmostApplication, app != .current else { return NSSound.beep() }
        guard WindowAccess.isAllowed(bundleID: app.bundleIdentifier) else { return explainAccess(to: app) }
        let pid = app.processIdentifier, apps = managedApps(), areas = Self.areas, tiling = isTiling
        Task {
            switch await engine.perform(action, pid: pid, apps: apps, areas: areas, tiling: tiling) {
            case .moved, .done: scheduleLayout()
            case .notAllowed: explainAccess(to: app)
            case .nothingToDo: NSSound.beep()
            case .failed(let code):
                NSLog("AppLancelot: \(action.id) failed for \(app.bundleIdentifier ?? "?"): \(code)")
                NSSound.beep()
            }
        }
    }

    // MARK: Custom grid

    private func place(_ drop: ZoneSnapper.Drop) {
        guard let app = NSRunningApplication(processIdentifier: drop.window.pid) else { return }
        guard WindowAccess.isAllowed(bundleID: app.bundleIdentifier) else { return explainAccess(to: app) }
        let window = drop.window
        Task {
            for _ in 0..<2 {
                let outcome = await engine.place(windowID: window.id, pid: window.pid, at: drop.target, inside: drop.area, original: window.frame)
                guard case .moved(let frame) = outcome else {
                    if outcome == .notAllowed { explainAccess(to: app) } else { NSSound.beep() }
                    return
                }
                // The end of the drag can still move the window once.
                try? await Task.sleep(for: .milliseconds(150))
                if let now = ScreenWindows.frame(of: window.id), abs(now.minX - frame.minX) <= 2, abs(now.minY - frame.minY) <= 2 { break }
            }
            scheduleLayout()
        }
    }

    func editGrid(on screen: NSScreen) {
        guard editor == nil else { return }
        editor = ZoneEditor(screen: screen, store: zones.store, gap: Double(zones.gaps[screen])) { [weak self] in self?.editor = nil }
        editor?.show()
    }

    // MARK: Tiling

    func toggleTiling() {
        if isTiling {
            isTiling = false
            stopTiling()
            updateShortcuts()
        } else {
            // Without a single app to move, turning it on would do nothing and say nothing.
            if !Self.regularApps.contains(where: tiles), let app = NSWorkspace.shared.frontmostApplication, app != .current { return explainAccess(to: app) }
            isTiling = true
            startTiling()
            updateShortcuts()
        }
    }

    private func startTiling() {
        guard observers.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        let changes = [NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
                       NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification]
        observers = changes.map { name in
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.scheduleLayout() } }
        }
        // A starting app cannot be watched at once: look again until its first window is there.
        observers.append(workspace.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                for delay in [300, 1000, 2500] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    self?.scheduleLayout()
                }
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleLayout() }
        })
        let engine = engine
        Task { [weak self] in
            await engine.startTiling { MainActor.assumeIsolated { self?.scheduleLayout() } }
            self?.scheduleLayout()
        }
    }

    private func stopTiling() {
        pendingLayout?.cancel()
        pendingLayout = nil
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        Task { await engine.stopTiling() }
    }

    /// Groups the events of one change, and waits for the end of a drag. Nothing runs between two changes.
    private func scheduleLayout() {
        guard isTiling, pendingLayout == nil else { return }
        pendingLayout = Task {
            try? await Task.sleep(for: .milliseconds(20))
            var dragged = false, onGrid = false
            while NSEvent.pressedMouseButtons & 1 != 0, !Task.isCancelled {
                (dragged, onGrid) = (true, zones.isShowing)
                try? await Task.sleep(for: .milliseconds(30))
            }
            guard !Task.isCancelled else { return }
            // Cleared first: an event that arrives during the layout must ask for another one.
            pendingLayout = nil
            let screens = NSScreen.screens
            await engine.layout(apps: managedApps(), areas: screens.map(\.area), gaps: screens.map { CGFloat(zones.gaps[$0]) }, frontPID: NSWorkspace.shared.frontmostApplication?.processIdentifier, dragged: dragged && !onGrid)
        }
    }

    // MARK: Access

    private func explainAccess(to app: NSRunningApplication) {
        guard !isExplaining else { return }
        isExplaining = true
        defer { isExplaining = false }
        let name = app.localizedName ?? "?"
        let alert = NSAlert()
        alert.messageText = String(localized: "Allow AppLancelot to move the windows of \(name)")
        if #available(macOS 27.3, *) {
            alert.informativeText = String(localized: "In System & App Protection Override:\n\n1. Click + and choose AppLancelot. If it is already in the list, click ⓘ next to it, then +.\n2. Choose “Choose Apps”, then \(name).\n3. Set \(name) to “Always”.\n\nYou don’t need to give access to the whole Mac. The access works at once.")
        } else {
            alert.informativeText = String(localized: "In Privacy & Security, allow AppLancelot to control your Mac. It only reads and changes the position and size of windows.")
        }
        alert.addButton(withTitle: String(localized: "Open System Settings"))
        alert.addButton(withTitle: String(localized: "Later"))
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        }
    }
}
