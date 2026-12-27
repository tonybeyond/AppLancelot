#if DEBUG
import AppKit
import Carbon
import LauncherKit
import WindowKit

/// `AppLancelot --selfcheck <folder>` (Debug builds): sends key events to the panel, checks the outcome and saves pictures.
/// The pictures lack the glass background, which only the window server draws.
enum SelfCheck {
    static func run(launcher: LauncherController, library: AppLibrary, folder: URL) {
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
            let combos = WindowAction.all.compactMap(\.combo)
            check("shortcuts are different", combos.count == 26 && Set(combos.map { [$0.key, $0.modifiers] }).count == combos.count, "\(combos.count)")
            print("     " + WindowAction.all.filter { $0.combo != nil }.map { "\($0.title)=\($0.combo?.menuKey?.key.debugDescription ?? "?")" }.joined(separator: " "))
            launcher.setQuery("ninth"); await pause()
            check("grid cells are found", launcher.resultNames.count == LauncherLayout.maxRows, launcher.resultNames.joined(separator: ", "))
            picture("7-grille")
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
