import ApplicationServices
import Foundation

/// What the C callback of an observer can reach.
final class EventBox: Sendable {
    let onEvent: @Sendable () -> Void
    let onFocus: @Sendable (WindowRef) -> Void
    init(onEvent: @escaping @Sendable () -> Void, onFocus: @escaping @Sendable (WindowRef) -> Void = { _ in }) { (self.onEvent, self.onFocus) = (onEvent, onFocus) }
}

extension AX {
    /// Calls `box`, on the main thread, each time a window of the app is created, focused, moved, resized or minimized.
    /// Nil while the app is still starting. The box must outlive the observer.
    static func observe(_ pid: pid_t, _ box: EventBox) -> AXObserver? {
        var created: AXObserver?
        guard AXObserverCreate(pid, { _, element, notification, context in
            let box = Unmanaged<EventBox>.fromOpaque(context!).takeUnretainedValue()
            var pid: pid_t = 0
            if notification as String == kAXFocusedWindowChangedNotification, AXUIElementGetPid(element, &pid) == .success {
                box.onFocus(WindowRef(element: element, pid: pid))
            }
            box.onEvent()
        }, &created) == .success, let observer = created else { return nil }
        let app = app(pid), context = Unmanaged.passUnretained(box).toOpaque()
        var working = false
        for name in [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification,
                     kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification] {
            if AXObserverAddNotification(observer, app, name as CFString, context) == .success { working = true }
        }
        guard working else { return nil }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        return observer
    }

    /// Closing is the one event that must be asked for window by window.
    static func observeClosing(of window: WindowRef, _ observer: AXObserver, _ box: EventBox) -> Bool {
        AXObserverAddNotification(observer, window.element, kAXUIElementDestroyedNotification as CFString, Unmanaged.passUnretained(box).toOpaque()) == .success
    }

    static func stop(_ observer: AXObserver) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    /// Asks several apps at the same time, so that a slow one only delays itself.
    static func concurrently<In: Sendable, Out: Sendable>(_ items: [In], _ work: @Sendable (In) -> Out) -> [Out] {
        guard items.count > 1 else { return items.map(work) }
        let results = Results<Out>(count: items.count)
        DispatchQueue.concurrentPerform(iterations: items.count) { results.set(work(items[$0]), at: $0) }
        return results.values
    }
}

private final class Results<Value: Sendable>: @unchecked Sendable {
    private var storage: [Value?]
    private let lock = NSLock()
    init(count: Int) { storage = Array(repeating: nil, count: count) }
    func set(_ value: Value, at i: Int) { lock.withLock { storage[i] = value } }
    var values: [Value] { lock.withLock { storage.compactMap { $0 } } }
}
