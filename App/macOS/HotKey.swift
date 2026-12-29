import AppKit
import Carbon
import WindowKit

struct KeyCombo: Hashable {
    let key: Int
    let modifiers: Int

    /// The same shortcut, as a menu shows it: with the character printed on the key of the current keyboard.
    var menuKey: (key: String, modifiers: NSEvent.ModifierFlags)? {
        let special = Self.functionKeys.merging([kVK_LeftArrow: "\u{F702}", kVK_RightArrow: "\u{F703}", kVK_UpArrow: "\u{F700}", kVK_DownArrow: "\u{F701}", kVK_Return: "\r", kVK_Delete: "\u{8}"]) { a, _ in a }
        guard let character = special[key] ?? Self.character(of: key) else { return nil }
        var flags: NSEvent.ModifierFlags = []
        for (carbon, flag) in Self.flags where modifiers & carbon != 0 {
            flags.insert(flag)
        }
        return (character, flags)
    }

    private static let functionKeys: [Int: String] = {
        let keys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        return Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($1, String(UnicodeScalar(UInt16(NSF1FunctionKey + $0))!)) })
    }()

    /// ⌘ or ⇧ alone would take a shortcut, or a letter, away from every app.
    var canBeGlobal: Bool { modifiers & (controlKey | optionKey) != 0 || Self.functionKeys[key] != nil }

    init(key: Int, modifiers: Int) { (self.key, self.modifiers) = (key, modifiers) }

    init(_ event: NSEvent) {
        var modifiers = 0
        for (carbon, flag) in Self.flags where event.modifierFlags.contains(flag) { modifiers |= carbon }
        self.init(key: Int(event.keyCode), modifiers: modifiers)
    }

    /// As text: "⌃⌥S".
    var label: String {
        let names = [kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Return: "↩", kVK_Delete: "⌫", kVK_Tab: "⇥", kVK_Space: String(localized: "Space")]
        let key = names[key] ?? Self.functionKeys[key].map { "F\(Int($0.utf16.first!) - NSF1FunctionKey + 1)" } ?? Self.character(of: key)?.uppercased() ?? "?"
        return zip(["⌃", "⌥", "⇧", "⌘"], Self.flags).reduce("") { modifiers & $1.1.0 != 0 ? $0 + $1.0 : $0 } + key
    }

    private static let flags = [(controlKey, NSEvent.ModifierFlags.control), (optionKey, .option), (shiftKey, .shift), (cmdKey, .command)]

    private static func character(of key: Int) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var deadKeys: UInt32 = 0, length = 0, characters = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(layout, UInt16(key), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, characters.count, &length, &characters)
            return status == noErr && length > 0 ? String(utf16CodeUnits: characters, count: length) : nil
        }
    }
}

enum Shortcut: String, CaseIterable {
    case optionSpace, controlOptionSpace, commandSpace

    var title: String {
        switch self {
        case .optionSpace: String(localized: "⌥Space")
        case .controlOptionSpace: String(localized: "⌃⌥Space")
        case .commandSpace: String(localized: "⌘Space")
        }
    }
    var combo: KeyCombo {
        switch self {
        case .optionSpace: KeyCombo(key: kVK_Space, modifiers: optionKey)
        case .controlOptionSpace: KeyCombo(key: kVK_Space, modifiers: controlKey | optionKey)
        case .commandSpace: KeyCombo(key: kVK_Space, modifiers: cmdKey)
        }
    }

    static var saved: Shortcut {
        get { UserDefaults.standard.string(forKey: "shortcut").flatMap(Shortcut.init) ?? .optionSpace }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "shortcut") }
    }

    /// macOS only writes entry 64 (Show Spotlight search) once it has been changed: no entry means it is on.
    static var spotlightUsesCommandSpace: Bool {
        let all = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys")
        guard let entry = all?["64"] as? [String: Any], let enabled = entry["enabled"] as? NSNumber else { return true }
        return enabled.boolValue
    }
}

/// Global shortcuts. Carbon's hot keys need no permission, unlike event taps.
final class HotKeys {
    private var references: [UInt32: EventHotKeyRef] = [:]
    private var actions: [UInt32: () -> Void] = [:]
    private var combos: [UInt32: KeyCombo] = [:]
    /// While a shortcut is being recorded, those already in use come here instead of acting.
    var capture: ((KeyCombo) -> Void)?
    private var handler: EventHandlerRef?

    /// Replaces the shortcut already registered under this id. Returns false when macOS refuses the new one.
    @discardableResult func register(_ combo: KeyCombo, id: UInt32, action: @escaping () -> Void) -> Bool {
        installHandler()
        unregister(id: id)
        var reference: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: 0x4C4E_434C, id: id) // "LNCL"
        guard RegisterEventHotKey(UInt32(combo.key), UInt32(combo.modifiers), hotKeyID, GetApplicationEventTarget(), 0, &reference) == noErr else { return false }
        references[id] = reference
        actions[id] = action
        combos[id] = combo
        return true
    }

    func unregister(id: UInt32) {
        if let reference = references.removeValue(forKey: id) { UnregisterEventHotKey(reference) }
        actions[id] = nil
        combos[id] = nil
    }

    private func pressed(_ id: UInt32) {
        if let capture, let combo = combos[id] { capture(combo) } else { actions[id]?() }
    }

    private func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var pressed = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            let id = pressed.id
            let hotKeys = Unmanaged<HotKeys>.fromOpaque(context!).takeUnretainedValue()
            MainActor.assumeIsolated { hotKeys.pressed(id) }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
}
