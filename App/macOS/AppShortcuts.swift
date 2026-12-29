import AppKit
import Carbon
import WindowKit

/// Shortcuts that open an app, or bring it to the front, without the launcher. They are recorded in the launcher.
final class AppShortcuts {
    struct Item: Equatable {
        let path: String
        let bundleID: String?
        let combo: KeyCombo
        var name: String { FileManager.default.displayName(atPath: path).replacing(/\.app$/, with: "") }
    }

    private static let firstHotKeyID: UInt32 = 1000
    private(set) var items: [Item] = []
    /// Name of what already uses a shortcut, outside of this list.
    var otherUse: (KeyCombo) -> String? = { _ in nil }
    var open: (Item) -> Void = { _ in }
    let hotKeys: HotKeys
    private let defaults: UserDefaults
    private var ids: [String: UInt32] = [:]
    private var labels: [String: String] = [:]

    init(hotKeys: HotKeys, defaults: UserDefaults = .standard) {
        self.hotKeys = hotKeys
        self.defaults = defaults
    }

    func start() {
        for (path, value) in defaults.dictionary(forKey: "appShortcuts") as? [String: [String: Any]] ?? [:] {
            guard let key = value["key"] as? Int, let modifiers = value["modifiers"] as? Int else { continue }
            let item = Item(path: path, bundleID: value["bundle"] as? String, combo: KeyCombo(key: key, modifiers: modifiers))
            // Kept even when refused: another app may hold the shortcut today only.
            if !register(item) { NSLog("AppLancelot: shortcut refused for \(item.name)") }
            items.append(item)
        }
        changed()
    }

    func label(for path: String) -> String? { labels[path] }

    /// Returns why the shortcut cannot be used, or nil once it works.
    func set(_ combo: KeyCombo, for path: String) -> String? {
        guard combo.canBeGlobal else { return String(localized: "Add ⌃ or ⌥") }
        let old = items.first { $0.path == path }
        if old?.combo == combo { return nil }
        if let user = items.first(where: { $0.combo == combo })?.name ?? otherUse(combo) { return String(localized: "Already used: \(user)") }
        let item = Item(path: path, bundleID: Bundle(path: path)?.bundleIdentifier, combo: combo)
        guard register(item) else {
            if let old { _ = register(old) }
            return String(localized: "Refused by macOS")
        }
        items.removeAll { $0.path == path }
        items.append(item)
        save()
        return nil
    }

    func remove(_ path: String) {
        if let id = ids[path] { hotKeys.unregister(id: id) }
        items.removeAll { $0.path == path }
        save()
    }

    private func register(_ item: Item) -> Bool {
        let id = ids[item.path] ?? Self.firstHotKeyID + UInt32(ids.count)
        ids[item.path] = id
        return hotKeys.register(item.combo, id: id) { [weak self] in self?.open(item) }
    }

    private func save() {
        defaults.set(Dictionary(uniqueKeysWithValues: items.map { item -> (String, [String: Any]) in
            var value: [String: Any] = ["key": item.combo.key, "modifiers": item.combo.modifiers]
            value["bundle"] = item.bundleID
            return (item.path, value)
        }), forKey: "appShortcuts")
        changed()
    }

    private func changed() {
        items.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        labels = Dictionary(uniqueKeysWithValues: items.map { ($0.path, $0.combo.label) })
    }

    /// The app may have moved since the shortcut was recorded.
    static func location(of item: Item) -> URL {
        if !FileManager.default.fileExists(atPath: item.path), let id = item.bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return url }
        return URL(filePath: item.path)
    }
}
