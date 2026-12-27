import ApplicationServices
import Foundation

/// A running app. `tiles` is false for the exceptions chosen by the user.
public struct ManagedApp: Sendable, Equatable {
    public let pid: pid_t
    public let bundleID: String?
    public let tiles: Bool
    public init(pid: pid_t, bundleID: String?, tiles: Bool = true) { (self.pid, self.bundleID, self.tiles) = (pid, bundleID, tiles) }
}

public enum WindowOutcome: Sendable, Equatable {
    case moved(CGRect)
    case done
    case notAllowed
    /// No window, a window that cannot move, no other display…
    case nothingToDo
    case failed(Int32)
}

/// Moves and tiles windows. Accessibility calls wait for the other apps, so all of it runs on its own queue, never on the main thread.
public actor WindowEngine {
    private let queue: DispatchSerialQueue
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Frame of each window before AppLancelot moved it, and the one it was given: a window moved by hand since then starts afresh.
    private var originals: [WindowRef: (before: CGRect, after: CGRect)] = [:]

    // Tiling
    private var order: [WindowRef] = []
    private var floating: Set<WindowRef> = []
    private var applied: [WindowRef: (target: CGRect, actual: CGRect)] = [:]
    private var minimums: [WindowRef: CGSize] = [:]
    private var corrections: [WindowRef: (count: Int, since: Date)] = [:]
    private var focusHistory: [WindowRef] = []
    private var observers: [pid_t: AXObserver] = [:]
    private var watched: Set<WindowRef> = []
    private var events: EventBox?

    /// Reading the windows of an app that is not allowed makes macOS warn the user: always check first.
    private let isAllowed: @Sendable (ManagedApp) -> Bool

    /// Only the test bench, which moves its own windows, replaces the check and the queue.
    public init(queue: DispatchSerialQueue = DispatchSerialQueue(label: "com.cardolabs.applancelot.windows", qos: .userInteractive),
                isAllowed: @escaping @Sendable (ManagedApp) -> Bool = { WindowAccess.isAllowed(bundleID: $0.bundleID) }) {
        self.queue = queue
        self.isAllowed = isAllowed
    }

    // MARK: One action

    /// `areas` are the visible areas of the screens, in Accessibility coordinates. `apps` are the running apps, for the actions on several windows.
    public func perform(_ action: WindowAction, pid: pid_t, apps: [ManagedApp], areas: [CGRect], tiling: Bool) -> WindowOutcome {
        let (error, window) = AX.focusedWindow(pid)
        guard let window else { return error == .noValue || error == .attributeUnsupported ? .nothingToDo : outcome(error) }
        let isFullScreen = AX.flag(window.element, "AXFullScreen")
        if case .fullScreen = action.kind {
            guard AX.isSettable(window.element, "AXFullScreen") else { return .nothingToDo }
            let result = AXUIElementSetAttributeValue(window.element, "AXFullScreen" as CFString, (!isFullScreen) as CFBoolean)
            return result == .success ? .done : outcome(result)
        }
        guard !isFullScreen, let before = AX.frame(window), AX.isSettable(window.element, kAXPositionAttribute) else { return .nothingToDo }

        switch action.kind {
        case .toggleTiling: return .nothingToDo // decided by the app, which owns the setting
        case .arrange(let arrangement): return tiling ? .nothingToDo : arrange(arrangement, around: before, pid: pid, apps: apps, areas: areas)
        case .swap(let step): return tiling ? swap(window, by: step, areas: areas) : .nothingToDo
        case .toggleFloating:
            guard tiling else { return .nothingToDo }
            if floating.remove(window) == nil { float(window) }
            return .done
        case .restore:
            guard let original = originals.removeValue(forKey: window), let i = Geometry.screenIndex(of: original.before, in: areas) else { return .nothingToDo }
            if order.contains(window) { float(window) }
            return place(window, at: original.before, inside: areas[i], from: nil)
        default:
            guard let (target, area) = Geometry.target(for: action, window: before, areas: areas) else { return .nothingToDo }
            // Placing a tiled window by hand takes it out of the tiling. Sent to another display, it joins the tiling there.
            let changesDisplay = if case .displayStep = action.kind { true } else if case .display = action.kind { true } else { false }
            if !changesDisplay, order.contains(window) { float(window) }
            return place(window, at: target, inside: area, from: before)
        }
    }

    private func place(_ window: WindowRef, at target: CGRect, inside area: CGRect, from before: CGRect?) -> WindowOutcome {
        let (error, actual) = AX.withoutAnimations(window.pid) { AX.move(window, to: target, inside: area) }
        guard error == .success else { return outcome(error) }
        if let before { remember(window, before: before, after: actual) }
        return .moved(actual)
    }

    private func remember(_ window: WindowRef, before: CGRect, after: CGRect) {
        if let known = originals[window], Geometry.same(known.after, before) {
            originals[window] = (known.before, after)
        } else {
            originals[window] = (before, after)
        }
    }

    private func outcome(_ error: AXError) -> WindowOutcome { error == .apiDisabled ? .notAllowed : .failed(error.rawValue) }

    // MARK: Several windows

    private struct Found: Sendable {
        let window: WindowRef, frame: CGRect
        /// Position from front to back.
        let depth: Int
        let resizable: Bool
    }

    /// Windows visible in the current Space, front to back. Apps are asked at the same time, so a slow one only delays itself.
    private func visibleWindows(of pids: [pid_t]) -> [Found] {
        let onScreen = AX.onScreen()
        let found = Self.concurrently(pids) { pid -> [Found] in
            AX.windows(pid).compactMap { window in
                guard let frame = AX.frame(window) else { return nil }
                let depth = if let id = AX.windowID(window) { onScreen.firstIndex { $0.id == id } }
                    else { onScreen.firstIndex { $0.pid == pid && Geometry.same($0.frame, frame) } }
                guard let depth else { return nil }
                return Found(window: window, frame: frame, depth: depth, resizable: AX.isSettable(window.element, kAXSizeAttribute))
            }
        }
        return found.flatMap { $0 }.sorted { $0.depth < $1.depth }
    }

    private static func concurrently<In: Sendable, Out: Sendable>(_ items: [In], _ work: @Sendable (In) -> Out) -> [Out] {
        guard items.count > 1 else { return items.map(work) }
        let results = Results<Out>(count: items.count)
        DispatchQueue.concurrentPerform(iterations: items.count) { results.set(work(items[$0]), at: $0) }
        return results.values
    }

    /// Moves windows, one task per app. Returns the frames they really took.
    private func move(_ moves: [(window: WindowRef, target: CGRect, area: CGRect)]) -> [WindowRef: CGRect] {
        struct Move: Sendable { let window: WindowRef, target: CGRect, area: CGRect }
        let byApp = Array(Dictionary(grouping: moves.map { Move(window: $0.window, target: $0.target, area: $0.area) }, by: \.window.pid).values)
        let frames = Self.concurrently(byApp) { moves in
            AX.withoutAnimations(moves[0].window.pid) { moves.map { ($0.window, AX.move($0.window, to: $0.target, inside: $0.area).1) } }
        }
        return Dictionary(frames.flatMap { $0 }, uniquingKeysWith: { $1 })
    }

    private func arrange(_ arrangement: WindowAction.Arrangement, around window: CGRect, pid: pid_t, apps: [ManagedApp], areas: [CGRect]) -> WindowOutcome {
        guard let screen = Geometry.screenIndex(of: window, in: areas) else { return .nothingToDo }
        let onlyApp = arrangement == .appGrid || arrangement == .appCascade
        let resizes = switch arrangement { case .grid, .appGrid, .rows, .columns: true; default: false }
        var windows = visibleWindows(of: onlyApp ? [pid] : apps.filter(isAllowed).map(\.pid)).filter { Geometry.screenIndex(of: $0.frame, in: areas) == screen && (!resizes || $0.resizable) }
        guard !windows.isEmpty else { return .nothingToDo }
        // Grids keep windows close to where they were; a cascade follows the stacking order.
        if resizes {
            windows.sort { arrangement == .rows ? ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) : ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
        }
        let targets = Geometry.arranged(windows.map(\.frame), as: arrangement, in: areas[screen])
        var actual = move(zip(windows, targets).map { ($0.window, $1, areas[screen]) })
        if arrangement == .rows || arrangement == .columns {
            let rows = arrangement == .rows
            let minimums = zip(windows, targets).map { found, target -> CGFloat in
                guard let got = actual[found.window]?.size else { return 0 }
                return rows ? (got.height > target.height + 2 ? got.height : 0) : (got.width > target.width + 2 ? got.width : 0)
            }
            if minimums.contains(where: { $0 > 0 }) {
                let better = Geometry.bands(minimums: minimums, rows: rows, in: areas[screen])
                actual = move(zip(windows, better).map { ($0.window, $1, areas[screen]) })
            }
        }
        for w in windows { remember(w.window, before: w.frame, after: actual[w.window] ?? w.frame) }
        return .done
    }

    // MARK: Tiling

    /// Called on the main thread each time a window is created, closed, moved, resized or focused.
    public func startTiling(onEvent: @escaping @Sendable () -> Void) {
        events = EventBox(onEvent: onEvent, onFocus: { [weak self] window in Task { await self?.noteFocus(window) } })
    }

    /// Windows stay where they are. "Restore" gives each one its original frame.
    public func stopTiling() {
        for (_, observer) in observers { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
        observers = [:]
        watched = []
        order = []
        floating = []
        applied = [:]
        minimums = [:]
        corrections = [:]
        focusHistory = []
        // The box outlives its observers a little: a callback may still be on its way.
        let last = events
        events = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { withExtendedLifetime(last) {} }
    }

    /// Puts every tiled window in its place, and touches nothing when they already are. Returns the number of tiled windows.
    @discardableResult public func layout(apps: [ManagedApp], areas: [CGRect], gap: CGFloat, frontPID: pid_t?) -> Int {
        guard events != nil else { return 0 }
        let tiled = apps.filter { $0.tiles && isAllowed($0) }
        watch(tiled.map(\.pid))
        if let frontPID, tiled.contains(where: { $0.pid == frontPID }), let window = AX.focusedWindow(frontPID).1 { noteFocus(window) }

        let found = visibleWindows(of: tiled.map(\.pid)).filter { $0.resizable && !floating.contains($0.window) }
        let frames = Dictionary(found.map { ($0.window, $0.frame) }, uniquingKeysWith: { $1 })
        reconcileOrder(with: found, tiledPIDs: Set(tiled.map(\.pid)))
        swapDropped(frames)
        watchDestruction(of: found.map(\.window))

        var current = frames
        // Further passes only when windows turned out to refuse the size of their place.
        for _ in 0..<4 {
            var moves: [(window: WindowRef, target: CGRect, area: CGRect)] = []
            for (screen, area) in areas.enumerated() {
                let windows = order.filter { w in frames[w].map { Geometry.screenIndex(of: $0, in: areas) == screen } ?? false }
                let slots = Geometry.dwindle(minimums: windows.map { minimums[$0] ?? .zero }, in: area, gap: gap)
                for (window, slot) in zip(windows, slots) where needsMove(window, from: current[window]!, to: slot) { moves.append((window, slot, area)) }
            }
            moves.removeAll { isFighting($0.window) }
            guard !moves.isEmpty else { break }
            let actual = move(moves)
            var learned = false
            for m in moves {
                guard let frame = actual[m.window] else { continue }
                remember(m.window, before: current[m.window]!, after: frame)
                current[m.window] = frame
                applied[m.window] = (m.target, frame)
                if learnMinimum(m.window, asked: m.target.size, got: frame.size) { learned = true }
            }
            guard learned else { break }
        }
        return found.count
    }

    private func needsMove(_ window: WindowRef, from frame: CGRect, to slot: CGRect) -> Bool {
        if Geometry.same(frame, slot) {
            applied[window] = (slot, frame)
            return false
        }
        // Already asked: the window did its best and has not moved since.
        if let last = applied[window], last.target == slot, Geometry.same(last.actual, frame) { return false }
        return true
    }

    private func learnMinimum(_ window: WindowRef, asked: CGSize, got: CGSize) -> Bool {
        var minimum = minimums[window] ?? .zero
        let old = minimum
        if got.width > asked.width + 2 { minimum.width = got.width } else if got.width < minimum.width - 2 { minimum.width = 0 }
        if got.height > asked.height + 2 { minimum.height = got.height } else if got.height < minimum.height - 2 { minimum.height = 0 }
        minimums[window] = minimum
        return minimum != old
    }

    /// An app that keeps putting its window back would make both move forever: after 8 corrections in 2 seconds the window floats.
    private func isFighting(_ window: WindowRef) -> Bool {
        var c = corrections[window] ?? (0, .now)
        if Date.now.timeIntervalSince(c.since) > 2 { c = (0, .now) }
        c.count += 1
        corrections[window] = c
        guard c.count > 8 else { return false }
        float(window)
        return true
    }

    private func reconcileOrder(with found: [Found], tiledPIDs: Set<pid_t>) {
        let visible = Set(found.map(\.window))
        // Windows of another Space, hidden or minimized keep their place in the order; closed ones do not.
        for window in order where !visible.contains(window) {
            if !tiledPIDs.contains(window.pid) || AX.read(window.element, kAXRoleAttribute).0 == .invalidUIElement { forget(window) }
        }
        floating = floating.filter { AX.read($0.element, kAXRoleAttribute).0 != .invalidUIElement }
        let known = Set(order)
        let new = found.filter { !known.contains($0.window) }.sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }.map(\.window)
        // Like Hyprland, a new window opens next to the one that had the focus.
        if let anchor = focusHistory.first(where: { known.contains($0) }), let i = order.firstIndex(of: anchor) {
            order.insert(contentsOf: new, at: i + 1)
        } else {
            order += new
        }
    }

    private func forget(_ window: WindowRef) {
        order.removeAll { $0 == window }
        applied[window] = nil
        minimums[window] = nil
        corrections[window] = nil
        originals[window] = nil
        watched.remove(window)
        focusHistory.removeAll { $0 == window }
    }

    private func float(_ window: WindowRef) {
        order.removeAll { $0 == window }
        applied[window] = nil
        floating.insert(window)
    }

    /// A window dragged onto the place of another one trades places with it.
    private func swapDropped(_ frames: [WindowRef: CGRect]) {
        for (window, frame) in frames {
            guard let last = applied[window], abs(last.actual.width - frame.width) <= 2, abs(last.actual.height - frame.height) <= 2,
                  hypot(frame.minX - last.actual.minX, frame.minY - last.actual.minY) > 20 else { continue }
            let center = CGPoint(x: frame.midX, y: frame.midY)
            guard let other = order.first(where: { $0 != window && frames[$0] != nil && applied[$0]?.target.contains(center) == true }),
                  let a = order.firstIndex(of: window), let b = order.firstIndex(of: other) else { continue }
            order.swapAt(a, b)
            return // one drag at a time
        }
    }

    private func swap(_ window: WindowRef, by step: Int, areas: [CGRect]) -> WindowOutcome {
        guard let slot = applied[window]?.target, let screen = Geometry.screenIndex(of: slot, in: areas) else { return .nothingToDo }
        let onScreen = Set(AX.onScreen().map(\.id))
        let neighbours = order.filter { w in
            applied[w].map { Geometry.screenIndex(of: $0.target, in: areas) == screen } == true && AX.windowID(w).map { onScreen.contains($0) } != false
        }
        guard neighbours.count > 1, let i = neighbours.firstIndex(of: window) else { return .nothingToDo }
        let other = neighbours[(i + step + neighbours.count) % neighbours.count]
        order.swapAt(order.firstIndex(of: window)!, order.firstIndex(of: other)!)
        return .done
    }

    // MARK: Watching

    private func noteFocus(_ window: WindowRef) {
        guard focusHistory.first != window else { return }
        focusHistory.removeAll { $0 == window }
        focusHistory.insert(window, at: 0)
        if focusHistory.count > 8 { focusHistory.removeLast() }
    }

    private func watch(_ pids: [pid_t]) {
        guard let events else { return }
        for (pid, observer) in observers where !pids.contains(pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            observers[pid] = nil
            watched = watched.filter { $0.pid != pid }
        }
        for pid in pids where observers[pid] == nil {
            var created: AXObserver?
            guard AXObserverCreate(pid, { _, element, notification, context in
                let box = Unmanaged<EventBox>.fromOpaque(context!).takeUnretainedValue()
                var pid: pid_t = 0
                if notification as String == kAXFocusedWindowChangedNotification, AXUIElementGetPid(element, &pid) == .success {
                    box.onFocus(WindowRef(element: element, pid: pid))
                }
                box.onEvent()
            }, &created) == .success, let observer = created else { continue }
            let app = AX.app(pid), context = Unmanaged.passUnretained(events).toOpaque()
            var working = false
            for name in [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification,
                         kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification] {
                if AXObserverAddNotification(observer, app, name as CFString, context) == .success { working = true }
            }
            guard working else { continue } // the app is still starting: the next layout tries again
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            observers[pid] = observer
        }
    }

    private func watchDestruction(of windows: [WindowRef]) {
        guard let events else { return }
        for window in windows where !watched.contains(window) {
            guard let observer = observers[window.pid] else { continue }
            if AXObserverAddNotification(observer, window.element, kAXUIElementDestroyedNotification as CFString, Unmanaged.passUnretained(events).toOpaque()) == .success {
                watched.insert(window)
            }
        }
    }
}

/// What the C callback of an observer can reach.
private final class EventBox: Sendable {
    let onEvent: @Sendable () -> Void
    let onFocus: @Sendable (WindowRef) -> Void
    init(onEvent: @escaping @Sendable () -> Void, onFocus: @escaping @Sendable (WindowRef) -> Void) { (self.onEvent, self.onFocus) = (onEvent, onFocus) }
}

private final class Results<Value: Sendable>: @unchecked Sendable {
    private var storage: [Value?]
    private let lock = NSLock()
    init(count: Int) { storage = Array(repeating: nil, count: count) }
    func set(_ value: Value, at i: Int) { lock.withLock { storage[i] = value } }
    var values: [Value] { lock.withLock { storage.compactMap { $0 } } }
}
