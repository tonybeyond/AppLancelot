#if DEBUG
import AppKit
import Carbon
import LauncherKit
import WindowKit

/// `AppLancelot --selfcheck <folder>` (Debug builds): sends key events to the panel, checks the outcome and saves pictures.
/// The pictures lack the glass background, which only the window server draws.
enum SelfCheck {
    static let settings = "AppLancelotSelfCheckShortcuts"

    static func run(launcher: LauncherController, library: AppLibrary, shortcuts: AppShortcuts, folder: URL) {
        Task {
            while library.apps.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
            var failures = 0
            @MainActor func check(_ name: String, _ ok: Bool, _ detail: String = "") {
                print("\(ok ? "ok  " : "FAIL") \(name) \(detail)")
                if !ok { failures += 1 }
            }
            func pause(_ ms: Int = 120) async { try? await Task.sleep(for: .milliseconds(ms)) }
            @MainActor func picture(_ name: String) {
                guard let view = launcher.window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "\(name).png"))
            }
            await pause(1000) // the launch itself can briefly move the focus
            let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier

            launcher.show(); await pause()
            check("panel takes the keyboard", launcher.window.isKeyWindow)
            // NSApp.isActive is no use here: macOS reports it as true while a non-activating panel has the keyboard.
            check("front app keeps its place", NSWorkspace.shared.frontmostApplication?.bundleIdentifier == front,
                  "before \(front ?? "-"), after \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-")")
            check("empty at first", launcher.resultNames.isEmpty)
            picture("1-vide")

            for c in "saf" { key(String(c), 0, launcher) }
            await pause()
            check("typing filters", launcher.resultNames.first == "Safari", launcher.resultNames.joined(separator: ", "))
            print("     animations: \(animations(launcher.window.contentView?.layer))")
            picture("2-saf")

            let top = launcher.window.frame.maxY
            launcher.setQuery("a"); await pause()
            check("list is limited", launcher.resultNames.count == LauncherLayout.maxRows)
            check("top edge stays put", launcher.window.frame.maxY == top)
            key("\u{F701}", kVK_DownArrow, launcher); await pause()
            check("down selects the second", launcher.selectedIndex == 1)
            key("\u{F700}", kVK_UpArrow, launcher); key("\u{F700}", kVK_UpArrow, launcher); await pause()
            check("up wraps to the last", launcher.selectedIndex == LauncherLayout.maxRows - 1)
            picture("3-liste")

            launcher.setQuery("left"); await pause()
            check("window actions are found", launcher.resultNames.contains(WindowAction.named("leftHalf")!.title), launcher.resultNames.joined(separator: ", "))
            picture("6-actions")
            let untitled = WindowAction.all.filter { $0.title == $0.id }.map(\.id)
            check("every action has a title", untitled.isEmpty, untitled.joined(separator: ", "))
            let titles = Dictionary(grouping: WindowAction.all, by: \.title).filter { $1.count > 1 }.keys
            check("titles are different", titles.isEmpty, titles.joined(separator: ", "))
            let iconless = WindowAction.all.filter { $0.icon.representations.isEmpty }.map(\.id)
            check("every action has an icon", iconless.isEmpty, iconless.joined(separator: ", "))
            for (tiling, count) in [(false, 25), (true, 30)] {
                let combos = WindowAction.all.compactMap { $0.combo(tiling: tiling) }
                check("shortcuts are different, tiling \(tiling)", combos.count == count && Set(combos).count == count, "\(combos.count)")
            }
            await checkGrid(check, folder)
            launcher.show()
            launcher.setQuery("sixth"); await pause()
            check("grid cells are found", launcher.resultNames.count == LauncherLayout.maxRows, launcher.resultNames.joined(separator: ", "))
            picture("7-sixiemes")
            launcher.setQuery("left half"); await pause()
            check("exact name comes first", launcher.resultNames.first == WindowAction.named("leftHalf")!.title, launcher.resultNames.joined(separator: ", "))
            let menu = NSMenu()
            (NSApp.delegate as? AppDelegate)?.menuNeedsUpdate(menu)
            check("menu is built", menu.items.contains { $0.submenu?.items.contains { $0.submenu?.items.count == 5 } == true })
            func outline(_ menu: NSMenu, _ level: Int) {
                for item in menu.items where !item.isSeparatorItem {
                    print("     " + String(repeating: "  ", count: level) + item.title + (item.state == .on ? " ✓" : "") + (item.isEnabled ? "" : " (off)") + (item.keyEquivalent.isEmpty ? "" : " [\(item.keyEquivalentModifierMask.rawValue >> 16) \(item.keyEquivalent.debugDescription)]"))
                    if let submenu = item.submenu { outline(submenu, level + 1) }
                }
            }
            outline(menu, 0)
            var asked: WindowAction?
            let real = launcher.onWindowAction
            launcher.onWindowAction = { asked = $0 }
            key("\r", kVK_Return, launcher); await pause()
            check("return runs the action", asked?.id == "leftHalf" && !launcher.isVisible)
            launcher.onWindowAction = real
            launcher.show()

            launcher.setQuery("zzzzqq"); await pause()
            check("no result", launcher.resultNames.isEmpty)
            picture("4-aucune")
            key("\u{1B}", kVK_Escape, launcher); await pause()
            check("escape hides", !launcher.isVisible)

            launcher.show(); launcher.setQuery("calculat"); await pause()
            let name = launcher.resultNames.first
            key("\r", kVK_Return, launcher)
            for _ in 0..<30 where library.results(for: "", limit: 9).count < 2 { await pause(100) }
            check("return opens and counts", name != nil && library.results(for: "", limit: 9).contains { $0.name == name }, name ?? "-")
            check("return hides", !launcher.isVisible)
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.calculator").forEach { $0.terminate() }
            launcher.show(); await pause()
            check("used app comes first next time", launcher.resultNames.first == name)
            picture("5-usage")

            await checkShortcuts(launcher, shortcuts, check, picture)
            await checkOpenWindows(launcher, library, check, picture)

            let fake = URL(filePath: NSHomeDirectory() + "/Applications/LancelotSelfCheck.app")
            try? FileManager.default.createDirectory(at: fake, withIntermediateDirectories: true)
            await pause(4000)
            check("new app is found", library.apps.contains { $0.name == "LancelotSelfCheck" })
            try? FileManager.default.removeItem(at: fake)
            await pause(4000)
            check("removed app is forgotten", !library.apps.contains { $0.name == "LancelotSelfCheck" })
            print(failures == 0 ? "ALL OK" : "\(failures) FAILED")
            NSApp.terminate(nil)
        }
    }

    private static func checkShortcuts(_ launcher: LauncherController, _ shortcuts: AppShortcuts, _ check: @MainActor (String, Bool, String) -> Void, _ picture: @MainActor (String) -> Void) async {
        defer { UserDefaults.standard.removePersistentDomain(forName: settings) }
        func pause(_ ms: Int = 120) async { try? await Task.sleep(for: .milliseconds(ms)) }
        /// Through the application, as a real key press.
        func press(_ characters: String, _ code: Int, _ flags: NSEvent.ModifierFlags = []) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: launcher.window.windowNumber,
                                               context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(code)) else { return }
            NSApp.sendEvent(event)
        }
        /// What macOS sends for a global shortcut. The first one registered has the id 1000.
        func fire(_ number: UInt32) {
            var event: EventRef?, id = EventHotKeyID(signature: 0x4C4E_434C, id: number)
            CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &event)
            SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id)
            SendEventToEventTarget(event, GetApplicationEventTarget())
        }
        let all: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
        func calculatorGone() async {
            for _ in 0..<60 where !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.calculator").isEmpty { await pause(50) }
            await pause(500) // the focus goes back to the app before it
        }
        // Quit by the check before this one: the panel closes when the focus moves.
        launcher.hide(); await calculatorGone()
        launcher.show(explaining: true); launcher.setQuery("calculat"); await pause()
        press("k", kVK_ANSI_K, .command); await pause()
        check("command-K records", launcher.recordingText != nil, "\(launcher.recordingText ?? "-"), visible \(launcher.isVisible)")
        picture("10-raccourci")
        press("c", kVK_ANSI_C, .command); press("a", kVK_ANSI_A)
        check("command alone is refused", launcher.recordingText?.contains("⌃") == true && shortcuts.items.isEmpty, launcher.recordingText ?? "-")
        press("\u{F702}", kVK_LeftArrow, [.control, .option])
        check("a window shortcut is refused", launcher.recordingText?.contains(WindowAction.named("leftHalf")!.title) == true, launcher.recordingText ?? "-")
        press(" ", kVK_Space, .option)
        check("the launcher's shortcut is refused", launcher.recordingText?.contains(String(localized: "Search Apps and Actions")) == true, launcher.recordingText ?? "-")
        press("9", kVK_ANSI_9, all); await pause()
        check("a free shortcut is recorded", launcher.recordingText == nil && shortcuts.items.count == 1 && launcher.isVisible, "\(shortcuts.items.first?.combo.label ?? "-"), visible \(launcher.isVisible), key \(launcher.window.isKeyWindow), front \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-")")
        picture("11-raccourci-pris")
        launcher.setQuery("safari"); await pause()
        press("k", kVK_ANSI_K, .command); fire(1000); await pause()
        check("one app per shortcut, and nothing opens while recording", launcher.recordingText?.contains(shortcuts.items[0].name) == true && launcher.isVisible, launcher.recordingText ?? "-")
        press("\u{1B}", kVK_Escape); await pause()
        check("escape only stops the recording", launcher.recordingText == nil && launcher.isVisible, "")
        let menu = NSMenu()
        (NSApp.delegate as? AppDelegate)?.menuNeedsUpdate(menu)
        check("the menu lists it", menu.items.contains { $0.submenu?.items.first?.title == shortcuts.items[0].name }, "")
        launcher.hide()

        // Read again from the settings, as at the next launch.
        let again = AppShortcuts(hotKeys: shortcuts.hotKeys, defaults: UserDefaults(suiteName: settings)!)
        again.start()
        check("kept for next time", again.items == shortcuts.items, "")
        again.open = shortcuts.open
        launcher.show(); launcher.setQuery("safari"); launcher.hide()
        let started = ContinuousClock.now
        fire(1000)
        let calculator = "com.apple.calculator"
        for _ in 0..<50 where NSWorkspace.shared.frontmostApplication?.bundleIdentifier != calculator { await pause(50) }
        check("the shortcut brings the app to the front", NSWorkspace.shared.frontmostApplication?.bundleIdentifier == calculator, "\(ContinuousClock.now - started)")
        NSRunningApplication.runningApplications(withBundleIdentifier: calculator).forEach { $0.terminate() }
        await calculatorGone()
        launcher.show(); launcher.setQuery("calculat"); await pause()
        press("k", kVK_ANSI_K, .command); press("\u{8}", kVK_Delete); await pause()
        check("delete removes it", shortcuts.items.isEmpty && launcher.isVisible, "")
        launcher.hide()
    }

    /// On windows of its own, read and watched through the same code as those of other apps.
    private static func checkOpenWindows(_ launcher: LauncherController, _ library: AppLibrary, _ check: @MainActor (String, Bool, String) -> Void, _ picture: @MainActor (String) -> Void) async {
        func pause(_ ms: Int = 400) async { try? await Task.sleep(for: .milliseconds(ms)) }
        let area = NSScreen.main!.visibleFrame
        let windows = ["Zebra Report", "Zebra Notes"].enumerated().map { i, title in
            let window = NSWindow(contentRect: NSRect(x: area.minX + 80 + Double(i) * 460, y: area.midY - 100, width: 420, height: 260), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = title
            window.isReleasedWhenClosed = false
            return window
        }
        final class Front { var isAllowed = true }
        let front = Front()
        // The windows of this very process must be moved from the main thread. Those of other apps never are.
        launcher.onOpenWindow = { $0.focus() }
        let outline = FocusOutline(isAllowed: { _ in true }) { front.isAllowed ? ManagedApp(pid: getpid(), bundleID: nil) : nil }
        func isAround(_ window: NSWindow) -> Bool {
            outline.window.isVisible && outline.window.frame == window.frame.insetBy(dx: -FocusOutline.lineWidth, dy: -FocusOutline.lineWidth)
        }
        func state() -> String { "visible \(outline.window.isVisible), \(outline.window.frame), windows \(windows.map(\.frame))" }
        NSApp.activate()
        windows.forEach { $0.makeKeyAndOrderFront(nil) }
        outline.start(); await pause(700)
        check("the line surrounds the focused window", isAround(windows[1]), state())
        check("the line lets the mouse through, out of Mission Control", outline.window.ignoresMouseEvents && outline.window.collectionBehavior.contains(.transient), "")
        windows[0].makeKeyAndOrderFront(nil); await pause()
        check("it follows the focus", isAround(windows[0]), state())
        windows[0].setFrame(windows[0].frame.offsetBy(dx: 30, dy: 40).insetBy(dx: 10, dy: 20), display: true); await pause()
        check("it follows a move", isAround(windows[0]), state())
        windows[0].setFrameOrigin(NSPoint(x: area.minX, y: windows[0].frame.minY)); await pause()
        check("it stays on the screen", outline.window.isVisible && outline.window.frame.minX == NSScreen.main!.frame.minX, state())

        // Read with the launcher closed, then searched.
        await library.readOpenWindows(of: [.current], isAllowed: { _ in true })
        let found = library.results(for: "zebra", limit: 8)
        check("open windows are found by title", Set(found.map(\.name)) == Set(windows.map(\.title)), found.map(\.name).joined(separator: ", "))
        launcher.show(); await pause()
        await library.readOpenWindows(of: [.current], isAllowed: { _ in true })
        launcher.setQuery("zebra no"); await pause(120)
        check("the launcher lists them", launcher.resultNames == ["Zebra Notes"], launcher.resultNames.joined(separator: ", "))
        picture("12-fenetres")
        key("\r", kVK_Return, launcher); await pause()
        check("return goes to the window", windows[1].isKeyWindow && !launcher.isVisible, "")
        check("the line goes there too", isAround(windows[1]), state())
        check("closed launcher forgets them", library.openWindows.isEmpty && library.results(for: "zebra", limit: 8).isEmpty, "")

        windows[1].miniaturize(nil); await pause(1500)
        check("no line around a minimized window", !isAround(windows[1]), state())
        await library.readOpenWindows(of: [.current], isAllowed: { _ in true })
        let minimized = library.openWindows.first { $0.name == "Zebra Notes" }
        check("a minimized window is found", minimized != nil, library.openWindows.map(\.name).joined(separator: ", "))
        if case .open(let window, _, _) = minimized?.target { window.focus() }
        await pause(1500)
        check("and comes out of the Dock", !windows[1].isMiniaturized && windows[1].isKeyWindow, "")
        check("with its line", isAround(windows[1]), state())

        windows[1].close(); await pause(900)
        check("no line around a closed window", !isAround(windows[1]), state())
        windows[0].close(); await pause(900)
        check("no line without a window", !outline.window.isVisible, state())
        windows[0].makeKeyAndOrderFront(nil); await pause(700)
        check("it comes back", outline.window.isVisible, state())
        front.isAllowed = false
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil); await pause()
        check("no line for an app that is not allowed", !outline.window.isVisible, state())
        outline.stop()
        windows[0].close()
        library.forgetOpenWindows()
        NSApp.deactivate()
        await pause()
    }

    /// Works on its own settings: the user's grid is left alone.
    private static func checkGrid(_ check: @MainActor (String, Bool, String) -> Void, _ folder: URL) async {
        let name = "AppLancelotSelfCheck", defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let gaps = GapStore(defaults: defaults)
        let store = ZoneStore(defaults: defaults), screen = NSScreen.main!
        var closed = 0
        let editor = ZoneEditor(screen: screen, store: store, gap: 8) { closed += 1 }
        editor.show()
        try? await Task.sleep(for: .milliseconds(150))
        let view = editor.view
        func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double, _ flags: NSEvent.ModifierFlags = []) {
            let p = view.convert(NSPoint(x: x * view.bounds.width, y: y * view.bounds.height), to: nil)
            guard let event = NSEvent.mouseEvent(with: type, location: p, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: editor.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
            switch type {
            case .leftMouseDown: view.mouseDown(with: event)
            case .leftMouseDragged: view.mouseDragged(with: event)
            case .leftMouseUp: view.mouseUp(with: event)
            default: view.mouseMoved(with: event)
            }
        }
        func click(_ x: Double, _ y: Double, _ flags: NSEvent.ModifierFlags = []) { mouse(.leftMouseDown, x, y, flags); mouse(.leftMouseUp, x, y, flags) }
        func drag(_ from: (Double, Double), _ to: (Double, Double)) {
            mouse(.leftMouseDown, from.0, from.1); mouse(.leftMouseDragged, (from.0 + to.0) / 2, (from.1 + to.1) / 2)
            mouse(.leftMouseDragged, to.0, to.1); mouse(.leftMouseUp, to.0, to.1)
        }
        func save(_ view: NSView, _ name: String) {
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "\(name).png"))
        }
        check("editor opens on the saved grid", view.grid == ZoneStore.standard, "")
        click(0.505, 0.3, .shift)
        check("shift-click splits across", view.grid.zones.count == 4 && view.grid.zones[1].height < 0.4, "\(view.grid.zones)")
        click(0.1, 0.1)
        check("click splits downwards", view.grid.zones.count == 5, "\(view.grid.zones.count)")
        view.undo()
        check("undo", view.grid.zones.count == 4, "")
        drag((0.25, 0.5), (0.35, 0.5))
        check("a line is dragged", abs(view.grid.zones[0].width - 0.35) < 0.001, "\(view.grid.zones[0].width)")
        // The sizes written on the zones, for a click to come and for the lines already there.
        func n(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...1))) }
        func size(_ zone: CGRect) -> String { let s = ZoneGrid.frame(of: zone, in: view.bounds, gap: 8).size; return "\(Int(s.width.rounded())) × \(Int(s.height.rounded())) pt" }
        mouse(.mouseMoved, 0.9, 0.52)
        save(view, "8-editeur")
        let left = CGRect(x: 0.75, y: 0, width: 0.15, height: 1), right = CGRect(x: 0.9, y: 0, width: 0.1, height: 1)
        check("a cut tells both widths", [("↔ 15 %", left), ("↔ 10 %", right)].allSatisfy { view.texts.contains($0.0) && view.texts.contains(size($0.1)) } && !view.texts.contains("4"), view.texts.joined(separator: " | "))
        check("other zones tell their size", view.texts.contains("35 × 100 %") && view.texts.contains(size(view.grid.zones[0])), "")
        mouse(.mouseMoved, 0.9, 0.2, .shift)
        save(view, "8b-coupe-horizontale")
        check("a cut across tells both heights", view.texts.contains("↕ 20 %") && view.texts.contains("↕ 80 %"), view.texts.joined(separator: " | "))
        mouse(.mouseMoved, 0.15, 1.0 / 3 + 0.002, .shift)
        save(view, "8c-tiers")
        check("thirds have a decimal", view.texts.contains("↕ \(n(33.3)) %") && view.texts.contains("↕ \(n(66.7)) %"), view.texts.joined(separator: " | "))
        mouse(.mouseMoved, 0.77, 0.6)
        save(view, "8d-trop-petit")
        check("no size for a cut that is refused", !view.texts.contains { $0.hasPrefix("↔") } && view.texts.contains("4"), view.texts.joined(separator: " | "))
        mouse(.mouseMoved, 0.35, 0.6)
        save(view, "8e-ligne")
        check("a line tells both sides", view.texts.contains { $0.hasPrefix("← 35 %") } && view.texts.contains { $0.hasPrefix("40 %") && $0.hasSuffix("→") }, view.texts.joined(separator: " | "))
        let before = view.grid
        mouse(.leftMouseDown, 0.35, 0.6); mouse(.leftMouseDragged, 0.4, 0.6); mouse(.leftMouseDragged, 0.45, 0.6)
        save(view, "8f-ligne-deplacee")
        check("and while it moves", view.texts.contains { $0.hasPrefix("← 45 %") } && view.texts.contains { $0.hasPrefix("30 %") && $0.hasSuffix("→") }, view.texts.joined(separator: " | "))
        mouse(.leftMouseUp, 0.45, 0.6)
        view.undo()
        check("back to the same grid", view.grid == before, "")
        // To the point.
        let w = view.bounds.width, h = view.bounds.height
        func x() -> Double { view.grid.zones[0].width * w }
        func press(_ key: NSEvent.SpecialKey, _ flags: NSEvent.ModifierFlags = []) {
            let text = String(key.unicodeScalar)
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: editor.window.windowNumber, context: nil,
                                            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: 0) { view.keyDown(with: event) }
        }
        let from = (0.35 * w).rounded()
        mouse(.leftMouseDown, 0.35, 0.6); mouse(.leftMouseDragged, (from + 23) / w, 0.6); mouse(.leftMouseUp, (from + 23) / w, 0.6)
        check("a line stops at any point", abs(x() - from - 23) < 0.01, "\(x()) for \(from + 23)")
        for _ in 0..<3 { press(.rightArrow) }
        press(.leftArrow, .shift)
        save(view, "8g-fleches")
        check("arrows move it by 1 and 10", abs(x() - from - 16) < 0.01 && view.texts.contains { $0.hasPrefix("← ") }, "\(x()) for \(from + 16)")
        let still = view.grid
        press(.upArrow)
        check("across, nothing moves", view.grid == still, "")
        click((from + 200) / w, 0.6)
        check("a click lets go of the line", view.grid == still, "\(view.grid.zones.count)")
        view.undo()
        check("the arrows are undone together", abs(x() - from - 23) < 0.01, "\(x())")
        view.undo()
        mouse(.leftMouseDown, 0.35, 0.6); mouse(.leftMouseDragged, 0.5 + 4 / w, 0.6)
        let near = x()
        mouse(.leftMouseDragged, 0.5 + 4 / w, 0.6, .option)
        check("the middle attracts, except with option", abs(near - 0.5 * w) < 0.01 && abs(x() - (0.5 * w + 4).rounded()) < 0.01, "\(near), \(x())")
        mouse(.leftMouseUp, 0.5 + 4 / w, 0.6)
        view.undo()
        mouse(.mouseMoved, 0.6, view.grid.zones[1].maxY)
        let y = (view.grid.zones[1].height * h).rounded()
        press(.downArrow)
        check("a horizontal line too", abs(view.grid.zones[1].height * h - y - 1) < 0.01, "\(view.grid.zones[1].height * h) for \(y + 1)")
        view.undo()
        check("and back again", view.grid == before, "")
        mouse(.mouseMoved, 0.1, 0.1)
        drag((0.5, 0.1), (0.5, 0.8))
        check("dragging across joins", view.grid.zones.count == 3, "\(view.grid.zones.count)")
        let made = view.grid
        view.onSave()
        check("saved and closed", closed == 1 && store.grid(for: screen).zones.count == made.zones.count && !editor.window.isVisible, "")

        // Drags of a window that this check moves itself, through the same code as the real mouse.
        check("gap of a display without its own", gaps[screen] == 8, "\(gaps[screen])")
        gaps[screen] = 24
        check("gap kept for the display only", gaps[screen] == 24 && defaults.integer(forKey: "tilingGap") == 8, "")
        let snapper = ZoneSnapper(defaults: defaults)
        snapper.store = store
        var dropped: ZoneSnapper.Drop?
        snapper.onDrop = { dropped = $0 }
        let frame = screen.visibleFrame
        let window = NSWindow(contentRect: NSRect(x: frame.midX, y: frame.midY, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(200))
        let grab = NSPoint(x: window.frame.midX, y: window.frame.maxY - 10), far = NSPoint(x: frame.minX + 60, y: frame.midY)
        snapper.handle(isUp: false, keyDown: true, at: grab)
        snapper.handle(isUp: false, keyDown: true, at: far)
        check("no grid when nothing moves", !snapper.isShowing, "")
        window.setFrameOrigin(NSPoint(x: frame.minX + 20, y: frame.midY - 190))
        try? await Task.sleep(for: .milliseconds(200))
        snapper.handle(isUp: false, keyDown: true, at: far)
        check("grid shows for a moving window", snapper.isShowing, "")
        if let overlay = NSApp.windows.compactMap({ $0 as? ZoneOverlay }).first(where: \.isVisible) {
            check("zone under the pointer is lit", overlay.view.highlighted == [0], "\(overlay.view.highlighted)")
            save(overlay.view, "9-grille")
        } else { check("overlay is visible", false, "") }
        snapper.handle(isUp: false, keyDown: false, at: far)
        check("releasing the key hides it", !snapper.isShowing, "")
        snapper.handle(isUp: false, keyDown: true, at: far)
        snapper.handle(isUp: true, keyDown: true, at: far)
        let expected = ZoneGrid.frame(of: store.grid(for: screen).zones[0], in: screen.area, gap: 24)
        check("dropping gives the zone", dropped?.target == expected && dropped?.window.id == UInt32(window.windowNumber) && !snapper.isShowing, "\(String(describing: dropped?.target)) \(expected)")
        window.orderOut(nil)
    }

    private static func key(_ characters: String, _ code: Int, _ launcher: LauncherController) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: launcher.window.windowNumber, context: nil, characters: characters,
                                               charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(code)) else { continue }
            launcher.window.sendEvent(event)
        }
    }

    private static func animations(_ layer: CALayer?) -> [String] {
        guard let layer else { return [] }
        return (layer.animationKeys() ?? []).map { "\(type(of: layer)).\($0)" } + (layer.sublayers ?? []).flatMap(animations)
    }
}
#endif
