import AppKit
import Carbon
import WindowKit

struct KeyCombo: Equatable {
    let key: Int
    let modifiers: Int

    /// The same shortcut, as a menu shows it: with the character printed on the key of the current keyboard.
    var menuKey: (key: String, modifiers: NSEvent.ModifierFlags)? {
        let special = [kVK_LeftArrow: "\u{F702}", kVK_RightArrow: "\u{F703}", kVK_UpArrow: "\u{F700}", kVK_DownArrow: "\u{F701}", kVK_Return: "\r", kVK_Delete: "\u{8}"]
        guard let character = special[key] ?? Self.character(of: key) else { return nil }
        var flags: NSEvent.ModifierFlags = []
        for (carbon, flag) in [(controlKey, NSEvent.ModifierFlags.control), (optionKey, .option), (shiftKey, .shift), (cmdKey, .command)] where modifiers & carbon != 0 {
            flags.insert(flag)
        }
        return (character, flags)
    }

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
        return true
    }

    func unregister(id: UInt32) {
        if let reference = references.removeValue(forKey: id) { UnregisterEventHotKey(reference) }
        actions[id] = nil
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
            MainActor.assumeIsolated { hotKeys.actions[id]?() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
}
