import AppKit
import WindowKit

/// Draws a line around the focused window. It follows events, never a clock, and looks once more after the last one:
/// a line left around a window that is gone would be worse than none.
final class FocusOutline {
    static let lineWidth = 3.0
    /// The apps to ignore return nil.
    private let front: @MainActor () -> ManagedApp?
    private let overlay = OutlineWindow()
    private var tracker: FocusTracker!
    private var observers: [any NSObjectProtocol] = []
    private var looking: Task<Void, Never>?
    private var lookingAgain: Task<Void, Never>?
    private var changed = false
    private var shown: FocusTracker.Focus?

    init(isAllowed: @escaping @Sendable (ManagedApp) -> Bool = { WindowAccess.isAllowed(bundleID: $0.bundleID) },
         front: @escaping @MainActor () -> ManagedApp? = FocusOutline.frontApp) {
        self.front = front
        tracker = FocusTracker(isAllowed: isAllowed) { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
    }

    static func frontApp() -> ManagedApp? {
        guard let app = NSWorkspace.shared.frontmostApplication, app != .current else { return nil }
        return ManagedApp(pid: app.processIdentifier, bundleID: app.bundleIdentifier)
    }

    #if DEBUG
    var window: NSWindow { overlay }
    #endif

    func start() {
        guard observers.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        observers = [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification].map { name in
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        }
        for name in [NSApplication.didChangeScreenParametersNotification, NSColor.systemColorsDidChangeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } })
        }
        refresh()
    }

    func stop() {
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        looking?.cancel()
        looking = nil
        lookingAgain?.cancel()
        show(nil)
        let tracker = tracker!
        Task { await tracker.stop() }
    }

    /// Events that arrive during a look ask for one more. `retries` counts those without an event.
    private func refresh(retries: Int = 0) {
        guard !observers.isEmpty else { return }
        lookingAgain?.cancel()
        changed = true
        guard looking == nil else { return }
        looking = Task {
            var isWatching = true
            while changed {
                changed = false
                isWatching = await look()
                if Task.isCancelled { return }
            }
            looking = nil
            // Once after the last event, for a window that closes with an animation. More for an app that is still starting.
            guard retries < (isWatching ? 1 : 5) else { return }
            lookingAgain = Task {
                try? await Task.sleep(for: .milliseconds(300 * (retries + 1)))
                if !Task.isCancelled { refresh(retries: retries + 1) }
            }
        }
    }

    /// Returns false when the app cannot be watched yet.
    private func look() async -> Bool {
        let (focus, isWatching) = await tracker.look(at: front())
        guard !Task.isCancelled else { return true }
        if let shown, let focus, focus.id == shown.id, focus.frame != shown.frame, NSEvent.pressedMouseButtons & 1 != 0 {
            // The line would run after a window dragged by hand: it comes back when the button is released.
            overlay.orderOut(nil)
            while NSEvent.pressedMouseButtons & 1 != 0, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(30)) }
            changed = true
            self.shown = nil
            return isWatching
        }
        show(focus)
        return isWatching
    }

    private func show(_ focus: FocusTracker.Focus?) {
        defer { shown = focus }
        guard let focus else { return overlay.orderOut(nil) }
        let height = NSScreen.screens.first?.frame.height ?? 0
        let frame = Geometry.flipped(focus.frame, mainScreenHeight: height)
        guard let screen = NSScreen.screens.max(by: { $0.frame.intersection(frame).area < $1.frame.intersection(frame).area }) else { return }
        overlay.surround(frame, on: screen)
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}

/// A line around a rectangle, which lets the mouse through. Drawn by its layer: the window needs no picture as large as itself.
private final class OutlineWindow: NSPanel {
    private let line = CALayer()

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .floating
        // Out of Mission Control, and of the Spaces of full screen apps.
        collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenNone]
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        let view = NSView()
        view.wantsLayer = true
        view.setAccessibilityElement(false)
        contentView = view
        line.borderWidth = FocusOutline.lineWidth
        line.cornerCurve = .continuous
        view.layer?.addSublayer(line)
    }

    /// Outside the window, but never outside the screen: along its edges the line covers the border of the window.
    func surround(_ window: NSRect, on screen: NSScreen) {
        let width = FocusOutline.lineWidth
        let around = window.insetBy(dx: -width, dy: -width).intersection(screen.frame)
        guard !around.isEmpty else { return orderOut(nil) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if around != frame { setFrame(around, display: false) }
        line.frame = NSRect(origin: .zero, size: around.size)
        line.cornerRadius = 16 + width
        effectiveAppearance.performAsCurrentDrawingAppearance { line.borderColor = NSColor.controlAccentColor.cgColor }
        CATransaction.commit()
        if !isVisible { orderFrontRegardless() }
    }
}
