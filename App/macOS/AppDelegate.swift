import AppKit
import LauncherKit
import ServiceManagement
import WindowKit

class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let library: AppLibrary
    private lazy var launcher = LauncherController(library: library, hotKeys: hotKeys, shortcuts: shortcuts)
    private let hotKeys = HotKeys()
    private lazy var shortcuts = AppShortcuts(hotKeys: hotKeys, defaults: shortcutDefaults)
    private var shortcutDefaults = UserDefaults.standard
    private lazy var windows = WindowController(hotKeys: hotKeys)
    private static let launcherHotKeyID: UInt32 = 1
    private(set) var statusItem: NSStatusItem?

    override init() {
        #if DEBUG
        // The self-check must not touch the real history.
        if CommandLine.arguments.contains("--selfcheck") {
            library = AppLibrary(usageURL: .temporaryDirectory.appending(path: "\(UUID())/usage.json"))
            super.init()
            shortcutDefaults = UserDefaults(suiteName: SelfCheck.settings)!
            return
        }
        #endif
        library = AppLibrary()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMainMenu()
        launcher.prepare()
        library.onChange = { [weak self] in self?.launcher.libraryChanged() }
        library.start()
        launcher.onWindowAction = { [weak self] in self?.windows.perform($0) }
        shortcuts.otherUse = { [weak self] combo in
            combo == Shortcut.saved.combo ? String(localized: "Search Apps and Actions") : self?.windows.action(for: combo)?.title
        }
        shortcuts.open = { [weak self] in self?.launcher.openApp($0.name, at: AppShortcuts.location(of: $0)) }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "magnifyingglass.circle", accessibilityDescription: "AppLancelot")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item

        #if DEBUG
        if let i = CommandLine.arguments.firstIndex(of: "--selfcheck"), CommandLine.arguments.count > i + 1 {
            return SelfCheck.run(launcher: launcher, library: library, shortcuts: shortcuts, folder: URL(filePath: CommandLine.arguments[i + 1]))
        }
        #endif
        if CommandLine.arguments.contains("--benchmark") {
            Benchmark.run(launcher: launcher, library: library)
        } else {
            windows.start()
            if !register(.saved) { shortcutRefused(.saved) }
            shortcuts.start()
        }
    }

    private func register(_ shortcut: Shortcut) -> Bool {
        hotKeys.register(shortcut.combo, id: Self.launcherHotKeyID) { [weak self] in self?.launcher.toggle() }
    }

    /// Opening the app again from the Finder is the way in when the shortcut is unavailable.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        launcher.show()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) { library.saveUsage() }

    // MARK: Menus

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: String(localized: "Search Apps and Actions"), action: #selector(showLauncher), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: String(localized: "Shortcut")))
        for shortcut in Shortcut.allCases {
            let item = menu.addItem(withTitle: shortcut.title, action: #selector(chooseShortcut), keyEquivalent: "")
            item.target = self
            item.representedObject = shortcut.rawValue
            item.state = shortcut == .saved ? .on : .off
        }
        let appsItem = menu.addItem(withTitle: String(localized: "App Shortcuts"), action: nil, keyEquivalent: "")
        appsItem.submenu = makeAppShortcutsMenu()
        menu.addItem(.separator())
        let windowsItem = menu.addItem(withTitle: String(localized: "Windows"), action: nil, keyEquivalent: "")
        windowsItem.submenu = makeWindowsMenu()
        let tilingItem = menu.addItem(withTitle: String(localized: "Tiling"), action: nil, keyEquivalent: "")
        tilingItem.submenu = makeTilingMenu()
        let gridItem = menu.addItem(withTitle: String(localized: "Custom Grid"), action: nil, keyEquivalent: "")
        gridItem.submenu = makeGridMenu()
        menu.addItem(.separator())
        let login = menu.addItem(withTitle: String(localized: "Open at Login"), action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = switch SMAppService.mainApp.status { case .enabled: .on; case .requiresApproval: .mixed; default: .off }
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Quit AppLancelot"), action: #selector(NSApplication.terminate), keyEquivalent: "q")
    }

    /// A click opens the app, as its shortcut does.
    private func makeAppShortcutsMenu() -> NSMenu {
        let menu = NSMenu()
        for shortcut in shortcuts.items {
            let item = menu.addItem(withTitle: shortcut.name, action: #selector(openShortcutApp), keyEquivalent: "")
            item.target = self
            item.representedObject = shortcut.path
            if let (key, modifiers) = shortcut.combo.menuKey {
                item.keyEquivalent = key
                item.keyEquivalentModifierMask = modifiers
            }
        }
        if !shortcuts.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: String(localized: "Add or Change…"), action: #selector(explainShortcuts), keyEquivalent: "").target = self
        return menu
    }

    private func makeWindowsMenu() -> NSMenu {
        let menu = NSMenu()
        for group in WindowAction.Group.allCases where group != .tiling {
            if [.size, .displays].contains(group) { menu.addItem(.separator()) }
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            for action in WindowAction.all where action.group == group {
                if case .display(let number) = action.kind, number > NSScreen.screens.count { continue }
                let item = addItem(for: action, to: submenu)
                // The tiling already arranges everything.
                if group == .arrange { item.isEnabled = !windows.isTiling }
            }
            menu.addItem(withTitle: group.title, action: nil, keyEquivalent: "").submenu = submenu
        }
        menu.addItem(.separator())
        let toggle = menu.addItem(withTitle: String(localized: "Use Keyboard Shortcuts"), action: #selector(toggleWindowShortcuts), keyEquivalent: "")
        toggle.target = self
        toggle.state = windows.shortcutsEnabled ? .on : .off
        let outline = menu.addItem(withTitle: String(localized: "Outline the Active Window"), action: #selector(toggleOutline), keyEquivalent: "")
        outline.target = self
        outline.state = windows.outlinesFocus ? .on : .off
        return menu
    }

    private func makeTilingMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for action in WindowAction.all where action.group == .tiling {
            if ["focusLeft", "swapLeft", "pushLeft"].contains(action.id) { menu.addItem(.separator()) }
            let item = addItem(for: action, to: menu)
            if case .toggleTiling = action.kind {
                item.title = String(localized: "Tile Windows Automatically")
                item.state = windows.isTiling ? .on : .off
            } else {
                item.isEnabled = windows.isTiling
            }
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Gaps"), action: nil, keyEquivalent: "").submenu = makeGapsMenu()
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: String(localized: "Tiled Apps")))
        let apps = WindowController.regularApps.sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
        for app in apps {
            let item = menu.addItem(withTitle: app.localizedName ?? "?", action: #selector(toggleTiledApp), keyEquivalent: "")
            item.target = self
            item.representedObject = app
            item.state = windows.tiles(app) ? .on : .off
            if !WindowAccess.isAllowed(bundleID: app.bundleIdentifier) { item.subtitle = String(localized: "Not allowed yet") }
        }
        return menu
    }

    /// One setting for the tiling and the custom grid.
    private func makeGapsMenu() -> NSMenu {
        let screens = NSScreen.screens
        if screens.count == 1 { return makeGapsMenu(for: screens[0]) }
        let menu = NSMenu()
        for screen in screens { menu.addItem(withTitle: screen.localizedName, action: nil, keyEquivalent: "").submenu = makeGapsMenu(for: screen) }
        return menu
    }

    private func makeGapsMenu(for screen: NSScreen) -> NSMenu {
        let gaps = NSMenu(), current = windows.gap(on: screen)
        for gap in GapStore.choices {
            let item = gaps.addItem(withTitle: gap == 0 ? String(localized: "None") : String(localized: "\(gap) points"), action: #selector(chooseGap), keyEquivalent: "")
            item.target = self
            item.tag = gap
            item.representedObject = screen
            item.state = gap == current ? .on : .off
        }
        return gaps
    }

    private func makeGridMenu() -> NSMenu {
        let menu = NSMenu()
        let toggle = menu.addItem(withTitle: String(localized: "Show Grid While Dragging a Window"), action: #selector(toggleGrid), keyEquivalent: "")
        toggle.target = self
        toggle.state = windows.zones.isEnabled ? .on : .off
        for screen in NSScreen.screens {
            let title = NSScreen.screens.count == 1 ? String(localized: "Edit Grid…") : String(localized: "Edit Grid of \(screen.localizedName)…")
            let item = menu.addItem(withTitle: title, action: #selector(editGrid), keyEquivalent: "")
            item.target = self
            item.representedObject = screen
        }
        menu.addItem(withTitle: String(localized: "Gaps"), action: nil, keyEquivalent: "").submenu = makeGapsMenu()
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: String(localized: "Key to Hold")))
        for key in ZoneSnapper.Key.allCases {
            let item = menu.addItem(withTitle: key.title, action: #selector(chooseGridKey), keyEquivalent: "")
            item.target = self
            item.representedObject = key.rawValue
            item.state = key == windows.zones.key ? .on : .off
        }
        return menu
    }

    @discardableResult private func addItem(for action: WindowAction, to menu: NSMenu) -> NSMenuItem {
        let item = menu.addItem(withTitle: action.title, action: #selector(runWindowAction), keyEquivalent: "")
        item.target = self
        item.representedObject = action.id
        if windows.shortcutsEnabled, let (key, modifiers) = action.combo(tiling: windows.isTiling)?.menuKey {
            item.keyEquivalent = key
            item.keyEquivalentModifierMask = modifiers
        }
        return item
    }

    /// Never displayed, but it is what makes ⌘C, ⌘V, ⌘A and ⌘Z work in the search field.
    private func makeMainMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
        let main = NSMenu(), item = NSMenuItem()
        item.submenu = edit
        main.addItem(item)
        return main
    }

    @objc private func showLauncher() { launcher.show() }

    @objc private func toggleWindowShortcuts() { windows.shortcutsEnabled.toggle() }

    @objc private func toggleOutline() { windows.outlinesFocus.toggle() }

    @objc private func runWindowAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let action = WindowAction.named(raw) else { return }
        windows.perform(action)
    }

    @objc private func toggleGrid() { windows.zones.isEnabled.toggle() }

    @objc private func editGrid(_ sender: NSMenuItem) {
        if let screen = sender.representedObject as? NSScreen { windows.editGrid(on: screen) }
    }

    @objc private func chooseGridKey(_ sender: NSMenuItem) {
        if let key = (sender.representedObject as? String).flatMap(ZoneSnapper.Key.init) { windows.zones.key = key }
    }

    @objc private func chooseGap(_ sender: NSMenuItem) {
        if let screen = sender.representedObject as? NSScreen { windows.setGap(sender.tag, on: screen) }
    }

    @objc private func explainShortcuts() { launcher.show(explaining: true) }

    @objc private func openShortcutApp(_ sender: NSMenuItem) {
        if let item = shortcuts.items.first(where: { $0.path == sender.representedObject as? String }) { shortcuts.open(item) }
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled: try service.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default: try service.register()
            }
        } catch {
            NSApp.activate()
            NSAlert(error: error).runModal()
        }
    }

    @objc private func toggleTiledApp(_ sender: NSMenuItem) {
        if let app = sender.representedObject as? NSRunningApplication { windows.toggleTiles(app) }
    }

    @objc private func chooseShortcut(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let shortcut = Shortcut(rawValue: raw) else { return }
        guard register(shortcut) else {
            _ = register(.saved)
            shortcutRefused(shortcut)
            return
        }
        Shortcut.saved = shortcut
        if shortcut == .commandSpace, Shortcut.spotlightUsesCommandSpace { explainSpotlight() }
    }

    private func shortcutRefused(_ shortcut: Shortcut) {
        let alert = NSAlert()
        alert.messageText = String(localized: "macOS refused the shortcut \(shortcut.title).")
        alert.informativeText = String(localized: "Choose another one in the AppLancelot menu, in the menu bar.")
        NSApp.activate()
        alert.runModal()
    }

    private func explainSpotlight() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Spotlight still uses ⌘Space")
        alert.informativeText = String(localized: "In System Settings, open Keyboard > Keyboard Shortcuts > Spotlight and turn off “Show Spotlight search”. AppLancelot will then answer to ⌘Space.")
        alert.addButton(withTitle: String(localized: "Open Keyboard Settings"))
        alert.addButton(withTitle: String(localized: "Later"))
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
        }
    }
}
