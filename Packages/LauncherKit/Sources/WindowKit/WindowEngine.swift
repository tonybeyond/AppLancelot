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
    private typealias Tree = TileTree<WindowRef>
    /// One list per screen, with a tree for each Space seen so far: macOS does not name them, so their windows tell which is which.
    private var trees: [[Tree]] = []
    /// The tree in use on each screen.
    private var current: [Int] = []
    /// Place of each visible window in its tree, even while it is zoomed.
    private var slots: [WindowRef: CGRect] = [:]
    /// Windows that fill their screen above the others, for a moment.
    private var zoomed: Set<WindowRef> = []
    private var lastLayout: (areas: [CGRect], gaps: [CGFloat]) = ([], [])
    private var floating: Set<WindowRef> = []
    /// Frames of the floating windows seen by the last layout.
    private var floatingFrames: [WindowRef: CGRect] = [:]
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
    public init(queue: DispatchSerialQueue = DispatchSerialQueue(label: "AppLancelot.windows", qos: .userInteractive),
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
        case .focus(let edge): return tiling ? focus(from: window, before, toward: edge) : .nothingToDo
        case .swap, .push, .toggleSplit: return tiling ? rearrange(window, action.kind) : .nothingToDo
        case .toggleFloating:
            guard tiling else { return .nothingToDo }
            if floating.remove(window) == nil { float(window) }
            return .done
        case .resize, .place(CGRect(x: 0, y: 0, width: 1, height: 1), _):
            // On a tiled window these act on the tiling itself.
            if tiling, isTiled(window) { return rearrange(window, action.kind) }
            return placeAlone(window, action, before, areas)
        case .restore:
            guard let original = originals.removeValue(forKey: window), let i = Geometry.screenIndex(of: original.before, in: areas) else { return .nothingToDo }
            if isTiled(window) { float(window) }
            return place(window, at: original.before, inside: areas[i], from: nil)
        default: return placeAlone(window, action, before, areas)
        }
    }

    private func placeAlone(_ window: WindowRef, _ action: WindowAction, _ before: CGRect, _ areas: [CGRect]) -> WindowOutcome {
        guard let (target, area) = Geometry.target(for: action, window: before, areas: areas) else { return .nothingToDo }
        // Placing a tiled window by hand takes it out of the tiling. Sent to another display, it joins the tiling there.
        let changesDisplay = if case .displayStep = action.kind { true } else if case .display = action.kind { true } else { false }
        if isTiled(window) { changesDisplay ? untile(window) : float(window) }
        return place(window, at: target, inside: area, from: before)
    }

    /// Puts a window dropped on the custom grid in its zone, and takes it out of the tiling.
    public func place(windowID: UInt32, pid: pid_t, at target: CGRect, inside area: CGRect, original: CGRect) -> WindowOutcome {
        guard let window = AX.windows(pid).first(where: { AX.windowID($0) == windowID }) ?? AX.focusedWindow(pid).1 else { return .nothingToDo }
        if events != nil { float(window) }
        return place(window, at: target, inside: area, from: original)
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
        (trees, current, slots) = ([], [], [:])
        zoomed = []
        floating = []
        floatingFrames = [:]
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
    /// There is one gap for each area. `dragged` tells that the user has just moved or resized something with the mouse.
    @discardableResult public func layout(apps: [ManagedApp], areas: [CGRect], gaps: [CGFloat], frontPID: pid_t?, dragged: Bool = false) -> Int {
        guard events != nil, !areas.isEmpty, gaps.count == areas.count else { return 0 }
        let tiled = apps.filter { $0.tiles && isAllowed($0) }
        watch(tiled.map(\.pid))
        // Read before the new window is noted: it opens beside the one that had the focus until now.
        let anchor = focusHistory.first(where: isTiled)
        if let frontPID, tiled.contains(where: { $0.pid == frontPID }), let window = AX.focusedWindow(frontPID).1 { noteFocus(window) }

        let visible = visibleWindows(of: tiled.map(\.pid)).filter(\.resizable)
        followTabs(visible)
        let found = visible.filter { !floating.contains($0.window) }
        var frames = Dictionary(found.map { ($0.window, $0.frame) }, uniquingKeysWith: { $1 })
        watchDestruction(of: found.map(\.window))
        for (window, frame) in frames { forgetWrongMinimum(window, frame.size) }
        if areas.count != trees.count || (lastLayout.areas.count == areas.count && lastLayout.areas != areas) { followScreens(areas) }
        lastLayout = (areas, gaps)
        chooseTrees(frames, areas, tiledPIDs: Set(tiled.map(\.pid)))
        if dragged { followDrag(frames, areas) }
        for w in found.sorted(by: { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }).map(\.window) where !isTiled(w) {
            guard let screen = Geometry.screenIndex(of: frames[w]!, in: areas) else { continue }
            let last = trees[screen][current[screen]].ids.last
            if !trees[screen][current[screen]].insert(w, near: anchor.flatMap { trees[screen][current[screen]].contains($0) ? $0 : nil } ?? last, in: space(screen)) { float(w) }
        }

        // Further passes only when windows turned out to refuse the size of their place.
        for _ in 0..<5 {
            slots = [:]
            var moves: [(window: WindowRef, target: CGRect, area: CGRect)] = []
            for (screen, area) in areas.enumerated() {
                for w in trees[screen][current[screen]].settle(in: space(screen)) { float(w) }
                for (window, slot) in trees[screen][current[screen]].frames(in: space(screen)) {
                    slots[window] = slot
                    let target = zoomed.contains(window) ? area.insetBy(dx: gaps[screen], dy: gaps[screen]) : slot
                    if let frame = frames[window], needsMove(window, from: frame, to: target) { moves.append((window, target, area)) }
                }
            }
            // Only a window that left the place it was given counts, not one that is given another.
            moves.removeAll { applied[$0.window]?.target == $0.target && isFighting($0.window) }
            guard !moves.isEmpty else { break }
            let actual = move(moves)
            var learned = false
            for m in moves {
                guard let frame = actual[m.window] else { continue }
                remember(m.window, before: frames[m.window]!, after: frame)
                frames[m.window] = frame
                applied[m.window] = (m.target, frame)
                if learnMinimum(m.window, asked: m.target.size, got: frame.size) { learned = true }
            }
            guard learned else { break }
        }
        return trees.indices.reduce(0) { $0 + trees[$1][current[$1]].ids.count }
    }

    private func space(_ screen: Int) -> Tree.Space { Tree.Space(lastLayout.areas[screen], gap: lastLayout.gaps[screen], minimums: minimums) }

    /// The screen whose visible tree holds the window.
    private func screen(of window: WindowRef) -> Int? { trees.indices.first { trees[$0][current[$0]].contains(window) } }
    private func isTiled(_ window: WindowRef) -> Bool { screen(of: window) != nil }

    /// Screens came, went or changed size. The trees keep their shape; those of a missing screen are dropped and their windows placed again.
    private func followScreens(_ areas: [CGRect]) {
        applied = [:]
        minimums = [:]
        guard areas.count != trees.count else { return }
        trees = areas.indices.map { trees.indices.contains($0) ? trees[$0] : [Tree()] }
        current = areas.indices.map { current.indices.contains($0) ? current[$0] : 0 }
    }

    /// Finds the trees of the Spaces now on screen, and removes the windows that are gone.
    private func chooseTrees(_ frames: [WindowRef: CGRect], _ areas: [CGRect], tiledPIDs: Set<pid_t>) {
        for screen in trees.indices {
            func seen(_ tree: Tree) -> Int { tree.ids.count { frames[$0] != nil } }
            let active = trees[screen][current[screen]]
            if active.root != nil, seen(active) == 0 {
                // Another Space, or everything here is closed or hidden.
                let best = trees[screen].indices.max { seen(trees[screen][$0]) < seen(trees[screen][$1]) }!
                if seen(trees[screen][best]) > 0 {
                    current[screen] = best
                } else if let empty = trees[screen].firstIndex(where: { $0.root == nil }) {
                    current[screen] = empty
                } else {
                    trees[screen].append(Tree())
                    current[screen] = trees[screen].count - 1
                }
                // Trees of closed windows are not kept.
                for i in trees[screen].indices where i != current[screen] {
                    for w in trees[screen][i].ids where !tiledPIDs.contains(w.pid) || AX.read(w.element, kAXRoleAttribute).0 == .invalidUIElement { forget(w) }
                }
            } else {
                // Minimized, hidden or closed: the others take the space.
                for w in active.ids where frames[w] == nil {
                    trees[screen][current[screen]].remove(w)
                    applied[w] = nil
                    zoomed.remove(w)
                    if AX.read(w.element, kAXRoleAttribute).0 == .invalidUIElement { forget(w) }
                }
            }
        }
        // A window is in one tree only: the one of the Space where it is now.
        for w in frames.keys {
            let home = screen(of: w)
            for s in trees.indices { for i in trees[s].indices where !(s == home && i == current[s]) && trees[s][i].contains(w) { trees[s][i].remove(w) } }
        }
        floating = floating.filter { AX.read($0.element, kAXRoleAttribute).0 != .invalidUIElement }
    }

    /// macOS makes a window of each native tab, and only shows the selected one. The window that takes the frame of one that has just gone
    /// is another tab of the same window: it takes its place too, instead of a new one.
    private func followTabs(_ visible: [Found]) {
        let frames = Dictionary(visible.map { ($0.window, $0.frame) }, uniquingKeysWith: { $1 })
        defer { floatingFrames = frames.filter { floating.contains($0.key) } }
        var gone = floatingFrames.filter { frames[$0.key] == nil }
        for screen in trees.indices {
            let ids = trees[screen][current[screen]].ids, missing = ids.filter { frames[$0] == nil }
            // When several windows go at once, this is another Space.
            guard missing.count == 1 || missing.count < ids.count else { continue }
            for w in missing { gone[w] = applied[w]?.actual }
        }
        for (old, frame) in gone {
            guard let new = visible.first(where: { found in
                found.window.pid == old.pid && !floating.contains(found.window) && Self.isTab(found.frame, of: frame)
                    // Not a window that was already there, stacked in the same place.
                    && !(applied[found.window].map { isTiled(found.window) && Self.isTab($0.actual, of: frame) } ?? false)
            })?.window else { continue }
            // The last tab but one closes the tab bar: then the old window no longer exists.
            let isClosed = AX.read(old.element, kAXRoleAttribute).0 == .invalidUIElement
            guard isClosed || (AX.hasTabs(new) && !AX.flag(old.element, kAXMinimizedAttribute)) else { continue }
            handOver(from: old, to: new)
            if isClosed { forget(old) }
        }
    }

    /// The height can change a little when the tab bar comes or goes.
    private static func isTab(_ a: CGRect, of b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.width - b.width) <= 2 && abs(a.minY - b.minY) <= 40 && abs(a.maxY - b.maxY) <= 40
    }

    private func handOver(from old: WindowRef, to new: WindowRef) {
        if let home = screen(of: old) {
            untile(new)
            let stack = trees[home][current[home]].stack(of: old)
            trees[home][current[home]].replaceStack(of: old, with: stack.map { $0 == old ? new : $0 })
        }
        if floating.remove(old) != nil { float(new) }
        if zoomed.remove(old) != nil { zoomed.insert(new) }
        applied[new] = applied.removeValue(forKey: old)
        if let minimum = minimums[old] { minimums[new] = minimum }
        if let original = originals.removeValue(forKey: old) { originals[new] = original }
        if focusHistory.contains(new) { focusHistory.removeAll { $0 == old } } else if let i = focusHistory.firstIndex(of: old) { focusHistory[i] = new }
    }

    /// Dropped on another window, a window trades places with it. Resized, it moves the splits around it.
    private func followDrag(_ frames: [WindowRef: CGRect], _ areas: [CGRect]) {
        for (window, frame) in frames {
            guard let last = applied[window]?.actual, !Geometry.same(last, frame), let home = screen(of: window) else { continue }
            if abs(last.width - frame.width) <= 2, abs(last.height - frame.height) <= 2 {
                let center = CGPoint(x: frame.midX, y: frame.midY)
                if let other = slots.first(where: { $0.key != window && $0.value.contains(center) && $0.value != slots[window] })?.key {
                    exchange(window, other)
                } else if let there = Geometry.screenIndex(of: frame, in: areas), there != home {
                    untile(window)
                }
            } else {
                let s = space(home)
                for (edge, delta) in [(WindowAction.Edge.left, frame.minX - last.minX), (.right, frame.maxX - last.maxX), (.top, frame.minY - last.minY), (.bottom, frame.maxY - last.maxY)] where abs(delta) > 2 {
                    trees[home][current[home]].moveEdge(edge, of: window, by: delta, in: s)
                }
                applied[window] = nil
            }
        }
    }

    /// Trades the places of two windows, on the same screen or not.
    private func exchange(_ a: WindowRef, _ b: WindowRef) {
        guard let sa = screen(of: a), let sb = screen(of: b) else { return }
        if sa == sb { return trees[sa][current[sa]].swap(a, b) }
        let (atA, atB) = (trees[sa][current[sa]].stack(of: a), trees[sb][current[sb]].stack(of: b))
        trees[sa][current[sa]].replaceStack(of: a, with: atB)
        trees[sb][current[sb]].replaceStack(of: b, with: atA)
    }

    // MARK: From the keyboard

    private func focus(from window: WindowRef, _ frame: CGRect, toward edge: WindowAction.Edge) -> WindowOutcome {
        // From a floating window, its own frame is the starting point.
        guard let next = Tree.neighbour(of: window, toward: edge, in: slots.merging([window: slots[window] ?? frame]) { $1 }) else { return .nothingToDo }
        // Of several windows in the same place, the one used last.
        let stack = screen(of: next).map { trees[$0][current[$0]].stack(of: next) } ?? [next]
        let target = focusHistory.first(where: stack.contains) ?? next
        AX.focus(target)
        noteFocus(target)
        return .done
    }

    private func rearrange(_ window: WindowRef, _ kind: WindowAction.Kind) -> WindowOutcome {
        guard let home = screen(of: window) else { return .nothingToDo }
        let s = space(home), step = Geometry.resizeStep * 2
        var changed = false
        switch kind {
        case .place:
            if zoomed.remove(window) == nil { zoomed.insert(window) }
            return .done
        case .resize(let width, let height):
            changed = trees[home][current[home]].resize(window, width: Double(width) * step, height: Double(height) * step, in: s)
        case .toggleSplit:
            changed = trees[home][current[home]].toggleSplit(of: window, in: s)
        case .swap(let edge):
            if let other = Tree.neighbour(of: window, toward: edge, in: slots) {
                exchange(window, other)
                changed = true
            }
        case .push(let edge):
            changed = trees[home][current[home]].move(window, toward: edge, in: s) || pushToNextScreen(window, from: home, toward: edge)
        default: break
        }
        if changed { zoomed.remove(window) }
        return changed ? .done : .nothingToDo
    }

    private func pushToNextScreen(_ window: WindowRef, from home: Int, toward edge: WindowAction.Edge) -> Bool {
        let areas = Dictionary(uniqueKeysWithValues: lastLayout.areas.enumerated().map { ($0, $1) })
        guard let there = TileTree<Int>.neighbour(of: home, toward: edge, in: areas) else { return false }
        let beside = Tree.neighbour(of: window, toward: edge, in: slots).flatMap { trees[there][current[there]].contains($0) ? $0 : nil }
        guard trees[there][current[there]].insert(window, near: beside, in: space(there)) else { return false }
        trees[home][current[home]].remove(window)
        return true
    }

    // MARK: Bookkeeping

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

    /// An app that was slow to answer looked as if it refused the size.
    private func forgetWrongMinimum(_ window: WindowRef, _ size: CGSize) {
        guard var minimum = minimums[window] else { return }
        if size.width < minimum.width - 2 { minimum.width = 0 }
        if size.height < minimum.height - 2 { minimum.height = 0 }
        minimums[window] = minimum
    }

    private func untile(_ window: WindowRef) {
        for s in trees.indices { for i in trees[s].indices { trees[s][i].remove(window) } }
        applied[window] = nil
        slots[window] = nil
        zoomed.remove(window)
    }

    private func forget(_ window: WindowRef) {
        untile(window)
        minimums[window] = nil
        corrections[window] = nil
        originals[window] = nil
        watched.remove(window)
        focusHistory.removeAll { $0 == window }
    }

    private func float(_ window: WindowRef) {
        untile(window)
        floating.insert(window)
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
