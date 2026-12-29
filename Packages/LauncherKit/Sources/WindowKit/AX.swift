import ApplicationServices
import Foundation

public enum WindowAccess {
    /// Since macOS 27.3 access is given app by app, and can change at any time: ask again before each action.
    public static func isAllowed(bundleID: String?) -> Bool {
        guard #available(macOS 27.3, *), let bundleID else { return AXIsProcessTrusted() }
        return AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionTargetBundleIdentifier as String: bundleID] as CFDictionary)
    }
}

/// A window of another app. Accessibility elements can be used from any thread, and stay equal for the life of the window.
struct WindowRef: Hashable, @unchecked Sendable {
    let element: AXUIElement
    let pid: pid_t
    static func == (a: Self, b: Self) -> Bool { CFEqual(a.element, b.element) }
    func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
}

/// Thin layer over the Accessibility API. Every call waits for the other app to answer, or for the timeout.
enum AX {
    static let timeout: Float = 0.5

    static func app(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        return app
    }

    static func read(_ element: AXUIElement, _ attribute: String) -> (AXError, CFTypeRef?) {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return (error, value)
    }

    static func flag(_ element: AXUIElement, _ attribute: String) -> Bool { read(element, attribute).1 as? Bool ?? false }

    static func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
    }

    static func focusedWindow(_ pid: pid_t) -> (AXError, WindowRef?) {
        let app = app(pid)
        var (error, value) = read(app, kAXFocusedWindowAttribute)
        if error == .noValue || error == .attributeUnsupported { (error, value) = read(app, kAXMainWindowAttribute) }
        guard error == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return (error, nil) }
        let window = value as! AXUIElement
        AXUIElementSetMessagingTimeout(window, timeout)
        return (.success, WindowRef(element: window, pid: pid))
    }

    /// Ordinary windows: no dialogs, no minimized or full screen windows.
    static func windows(_ pid: pid_t) -> [WindowRef] {
        let list = read(app(pid), kAXWindowsAttribute).1 as? [AXUIElement] ?? []
        return list.compactMap { window in
            AXUIElementSetMessagingTimeout(window, timeout)
            guard read(window, kAXSubroleAttribute).1 as? String == kAXStandardWindowSubrole,
                  !flag(window, kAXMinimizedAttribute), !flag(window, "AXFullScreen") else { return nil }
            return WindowRef(element: window, pid: pid)
        }
    }

    static func frame(_ window: WindowRef) -> CGRect? {
        guard let p = read(window.element, kAXPositionAttribute).1, CFGetTypeID(p) == AXValueGetTypeID(),
              let s = read(window.element, kAXSizeAttribute).1, CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    /// Moves a window and returns the frame it really took.
    static func move(_ window: WindowRef, to target: CGRect, inside area: CGRect) -> (AXError, CGRect) {
        let resizable = isSettable(window.element, kAXSizeAttribute)
        // The size goes first and last: macOS limits it to the screen the window is on at that moment.
        if resizable { set(window, size: target.size) }
        let error = set(window, position: target.origin)
        guard error == .success else { return (error, target) }
        if resizable { set(window, size: target.size) }
        guard let after = frame(window) else { return (.success, target) }
        let origin = Geometry.settled(actual: after.size, target: target, area: area)
        if origin != after.origin { set(window, position: origin) }
        return (.success, CGRect(origin: origin, size: after.size))
    }

    static func hasTabs(_ window: WindowRef) -> Bool {
        let children = read(window.element, kAXChildrenAttribute).1 as? [AXUIElement] ?? []
        return children.contains { read($0, kAXRoleAttribute).1 as? String == kAXTabGroupRole }
    }

    static func focus(_ window: WindowRef) {
        AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(window.element, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(app(window.pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    /// Apps such as Chrome animate each change, and end up in the wrong place, while this attribute is on.
    static func withoutAnimations<T>(_ pid: pid_t, _ body: () -> T) -> T {
        let app = app(pid), key = "AXEnhancedUserInterface"
        guard flag(app, key) else { return body() }
        AXUIElementSetAttributeValue(app, key as CFString, kCFBooleanFalse)
        defer { AXUIElementSetAttributeValue(app, key as CFString, kCFBooleanTrue) }
        return body()
    }

    @discardableResult private static func set(_ window: WindowRef, position: CGPoint) -> AXError {
        var p = position
        return AXUIElementSetAttributeValue(window.element, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!)
    }
    @discardableResult private static func set(_ window: WindowRef, size: CGSize) -> AXError {
        var s = size
        return AXUIElementSetAttributeValue(window.element, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &s)!)
    }

    // MARK: What is on screen

    struct OnScreen { let id: CGWindowID, pid: pid_t, frame: CGRect }

    /// Windows of the current Spaces, front to back. This list needs no permission.
    static func onScreen() -> [OnScreen] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
        return list.compactMap { info in
            guard info[kCGWindowLayer] as? Int == 0, let id = info[kCGWindowNumber] as? CGWindowID, let pid = info[kCGWindowOwnerPID] as? pid_t,
                  let bounds = info[kCGWindowBounds] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return OnScreen(id: id, pid: pid, frame: frame)
        }
    }

    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    /// Private, but the only exact link between both lists; other window managers rely on it too. Without it, frames are compared.
    private static let getWindow: GetWindow? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow").map { unsafeBitCast($0, to: GetWindow.self) }

    static func windowID(_ window: WindowRef) -> CGWindowID? {
        var id: CGWindowID = 0
        guard let getWindow, getWindow(window.element, &id) == .success, id != 0 else { return nil }
        return id
    }
}

/// Windows on screen, whichever app they belong to. Reading them needs no permission.
public enum ScreenWindows {
    public struct Window: Sendable { public let id: UInt32, pid: pid_t, frame: CGRect }

    public static func window(at point: CGPoint) -> Window? {
        AX.onScreen().first { $0.frame.contains(point) }.map { Window(id: $0.id, pid: $0.pid, frame: $0.frame) }
    }

    public static func frame(of id: UInt32) -> CGRect? {
        let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[CFString: Any]]
        return (list?.first?[kCGWindowBounds] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
    }
}
