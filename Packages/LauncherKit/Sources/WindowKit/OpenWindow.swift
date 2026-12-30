import ApplicationServices
import Foundation

/// A window the user can go back to, with its title.
public struct OpenWindow: Sendable, Equatable {
    let window: WindowRef
    public let title: String
    public var pid: pid_t { window.pid }
    /// Different for each window, for as long as it exists.
    public var id: String { "\(window.pid):\(CFHash(window.element))" }

    /// Windows of the current Space, and those minimized or hidden with their app. Waits for the apps: never call it on the main thread.
    /// Only the allowed apps are asked, or macOS would warn the user.
    public static func all(of apps: [ManagedApp], isAllowed: @Sendable (ManagedApp) -> Bool = { WindowAccess.isAllowed(bundleID: $0.bundleID) }) -> [OpenWindow] {
        let onScreen = Set(AX.onScreen().map(\.id))
        return AX.concurrently(apps) { app -> [OpenWindow] in
            guard isAllowed(app) else { return [] }
            let element = AX.app(app.pid), isHidden = AX.flag(element, kAXHiddenAttribute)
            let list = AX.read(element, kAXWindowsAttribute).1 as? [AXUIElement] ?? []
            return list.compactMap { window in
                AXUIElementSetMessagingTimeout(window, AX.timeout)
                let ref = WindowRef(element: window, pid: app.pid), subrole = AX.read(window, kAXSubroleAttribute).1 as? String
                // Out of sight, ordinary windows can call themselves dialogs.
                let outOfSight = isHidden || AX.flag(window, kAXMinimizedAttribute)
                guard subrole == kAXStandardWindowSubrole || (outOfSight && subrole == kAXDialogSubrole) else { return nil }
                // The tabs behind the selected one are neither on screen nor minimized.
                if !outOfSight, let id = AX.windowID(ref), !onScreen.contains(id) { return nil }
                return OpenWindow(window: ref, title: AX.read(window, kAXTitleAttribute).1 as? String ?? "")
            }
        }.flatMap { $0 }
    }

    /// Brings the window to the front, out of the Dock if needed. Waits for the app: never call it on the main thread.
    public func focus() {
        if AX.flag(window.element, kAXMinimizedAttribute) { AXUIElementSetAttributeValue(window.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
        AX.focus(window)
    }
}
