import ApplicationServices
import Foundation

/// Tells where the focused window of the front app is, and when to look again. Nothing runs between two events.
public actor FocusTracker {
    public struct Focus: Sendable, Equatable {
        public let id: UInt32
        /// In Accessibility coordinates.
        public let frame: CGRect
    }

    private let queue = DispatchSerialQueue(label: "AppLancelot.focus", qos: .userInteractive)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private let box: EventBox
    private let isAllowed: @Sendable (ManagedApp) -> Bool
    private var observed: (pid: pid_t, observer: AXObserver)?
    private var closing: WindowRef?

    /// `onEvent` is called on the main thread. The tracker must live as long as the app: an event may always be on its way.
    public init(isAllowed: @escaping @Sendable (ManagedApp) -> Bool = { WindowAccess.isAllowed(bundleID: $0.bundleID) }, onEvent: @escaping @Sendable () -> Void) {
        self.isAllowed = isAllowed
        box = EventBox(onEvent: onEvent)
    }

    /// `focus` is nil when there is nothing to outline: no window, a full screen or minimized one, or an app that is not allowed.
    /// `isWatching` is false while a starting app cannot be watched yet.
    public func look(at app: ManagedApp?) -> (focus: Focus?, isWatching: Bool) {
        if let observed, observed.pid != app?.pid { stop() }
        guard let app, isAllowed(app) else {
            stop()
            return (nil, true)
        }
        if observed == nil { observed = AX.observe(app.pid, box).map { (app.pid, $0) } }
        guard let window = AX.focusedWindow(app.pid).1 else { return (nil, observed != nil) }
        if let observed, closing != window, AX.observeClosing(of: window, observed.observer, box) { closing = window }
        guard !AX.flag(window.element, kAXMinimizedAttribute), !AX.flag(window.element, "AXFullScreen") else { return (nil, observed != nil) }
        // What is really on screen has the last word: an app can still name a window that is gone.
        let onScreen = AX.onScreen().filter { $0.pid == app.pid }
        let match = if let id = AX.windowID(window) { onScreen.first { $0.id == id } }
            else { AX.frame(window).flatMap { frame in onScreen.first { Geometry.same($0.frame, frame) } } }
        return (match.map { Focus(id: $0.id, frame: $0.frame) }, observed != nil)
    }

    public func stop() {
        if let observed { AX.stop(observed.observer) }
        observed = nil
        closing = nil
    }
}
