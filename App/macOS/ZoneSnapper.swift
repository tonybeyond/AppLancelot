import AppKit
import WindowKit

/// The custom grid of each display, kept in the settings.
struct ZoneStore {
    var defaults = UserDefaults.standard
    static let standard = ZoneGrid(columns: [0.25, 0.5, 0.25])

    func grid(for screen: NSScreen) -> ZoneGrid {
        let all = defaults.dictionary(forKey: "zoneGrids") as? [String: [[Double]]]
        return all?[screen.settingsKey].flatMap(ZoneGrid.init(saved:)) ?? Self.standard
    }
    func save(_ grid: ZoneGrid, for screen: NSScreen) {
        var all = defaults.dictionary(forKey: "zoneGrids") ?? [:]
        all[screen.settingsKey] = grid.saved
        defaults.set(all, forKey: "zoneGrids")
    }
}

/// The gap between windows on each display, for the tiling and the grid. "tilingGap" is the one of displays without their own.
struct GapStore {
    static let choices = [0, 4, 8, 12, 16, 24]
    let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        defaults.register(defaults: ["tilingGap": 8])
    }

    subscript(screen: NSScreen) -> Int {
        get { defaults.dictionary(forKey: "tilingGaps")?[screen.settingsKey] as? Int ?? defaults.integer(forKey: "tilingGap") }
        nonmutating set {
            var all = defaults.dictionary(forKey: "tilingGaps") ?? [:]
            all[screen.settingsKey] = newValue
            defaults.set(all, forKey: "tilingGaps")
        }
    }
}

extension NSScreen {
    /// Stays the same when the display is unplugged and plugged in again.
    var settingsKey: String {
        guard let displayID, let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else { return "main" }
        return CFUUIDCreateString(nil, uuid) as String
    }
    var displayID: CGDirectDisplayID? { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }
    /// The visible area in Accessibility coordinates.
    var area: CGRect { Geometry.flipped(visibleFrame, mainScreenHeight: NSScreen.screens.first?.frame.height ?? 0) }
}

/// Shows the custom grid while a window is dragged with a key held down, and reports where it is dropped.
/// Watching the mouse needs no permission, unlike the keyboard: the key is read from the mouse events.
final class ZoneSnapper {
    enum Key: String, CaseIterable {
        case function, shift, control, option, command
        var flag: NSEvent.ModifierFlags {
            switch self {
            case .function: .function
            case .shift: .shift
            case .control: .control
            case .option: .option
            case .command: .command
            }
        }
        var title: String {
            switch self {
            case .function: String(localized: "fn (Globe)")
            case .shift: String(localized: "⇧ Shift")
            case .control: String(localized: "⌃ Control")
            case .option: String(localized: "⌥ Option")
            case .command: String(localized: "⌘ Command")
            }
        }
    }

    struct Drop { let window: ScreenWindows.Window, target: CGRect, area: CGRect }
    var onDrop: (Drop) -> Void = { _ in }
    var store = ZoneStore()
    let gaps: GapStore
    private let defaults: UserDefaults
    private var monitor: Any?
    /// The window under the pointer when the key was first seen, which is being dragged if it moves.
    private var candidate: ScreenWindows.Window?
    private var overlays: [CGDirectDisplayID: ZoneOverlay] = [:]
    private var selection: (screen: NSScreen, zones: [Int])?
    private(set) var isShowing = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        gaps = GapStore(defaults: defaults)
        defaults.register(defaults: ["zones": true])
    }

    var isEnabled: Bool {
        get { defaults.bool(forKey: "zones") }
        set {
            defaults.set(newValue, forKey: "zones")
            start()
        }
    }
    var key: Key {
        get { defaults.string(forKey: "zoneKey").flatMap(Key.init) ?? .function }
        set { defaults.set(newValue.rawValue, forKey: "zoneKey") }
    }

    func start() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard isEnabled else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self else { return }
            handle(isUp: event.type == .leftMouseUp, keyDown: event.modifierFlags.contains(key.flag), at: NSEvent.mouseLocation)
        }
    }

    func handle(isUp: Bool, keyDown: Bool, at mouse: NSPoint) {
        let point = CGPoint(x: mouse.x, y: (NSScreen.screens.first?.frame.height ?? 0) - mouse.y)
        if isUp {
            if isShowing, keyDown, let candidate, let selection, !selection.zones.isEmpty {
                let area = selection.screen.area
                onDrop(Drop(window: candidate, target: ZoneGrid.frame(of: store.grid(for: selection.screen).union(selection.zones), in: area, gap: Double(gaps[selection.screen])), area: area))
            }
            hide()
            candidate = nil
            return
        }
        guard keyDown else { return hide() }
        guard let candidate else {
            candidate = ScreenWindows.window(at: point)
            return
        }
        if !isShowing {
            // Text selections and scroll bars are drags too: only a window that moves without changing size counts.
            guard let now = ScreenWindows.frame(of: candidate.id), now.size == candidate.frame.size, now.origin != candidate.frame.origin else { return }
            show()
        }
        highlight(at: point, mouse)
    }

    private func show() {
        isShowing = true
        for screen in NSScreen.screens {
            guard let id = screen.displayID else { continue }
            let overlay = overlays[id] ?? ZoneOverlay()
            overlays[id] = overlay
            overlay.show(store.grid(for: screen), gap: Double(gaps[screen]), on: screen)
        }
    }

    private func hide() {
        guard isShowing else { return }
        isShowing = false
        selection = nil
        for overlay in overlays.values { overlay.orderOut(nil) }
    }

    private func highlight(at point: CGPoint, _ mouse: NSPoint) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) else { return }
        let area = screen.area
        let unit = CGPoint(x: min(max((point.x - area.minX) / area.width, 0), 0.9999), y: min(max((point.y - area.minY) / area.height, 0), 0.9999))
        let zones = store.grid(for: screen).target(at: unit, reach: CGSize(width: 24 / area.width, height: 24 / area.height))
        if let selection, selection.screen == screen, selection.zones == zones { return }
        selection = (screen, zones)
        for (id, overlay) in overlays { overlay.view.highlighted = id == screen.displayID ? Set(zones) : [] }
    }
}

/// A transparent window over one screen, which lets the mouse through.
final class ZoneOverlay: NSPanel {
    let view = ZoneView()

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        contentView = view
    }

    func show(_ grid: ZoneGrid, gap: Double, on screen: NSScreen) {
        setFrame(screen.visibleFrame, display: false)
        view.grid = grid
        view.gap = gap
        view.highlighted = []
        orderFrontRegardless()
    }
}

/// Draws the zones of a grid. The editor adds the mouse to it.
class ZoneView: NSView {
    var grid = ZoneStore.standard { didSet { needsDisplay = true } }
    var gap = 8.0 { didSet { if gap != oldValue { needsDisplay = true } } }
    var highlighted: Set<Int> = [] { didSet { if highlighted != oldValue { needsDisplay = true } } }
    var zoneOpacity: Double { 0.18 }
    override var isFlipped: Bool { true }

    /// Exactly the place the window will take.
    func frame(of zone: CGRect) -> NSRect { ZoneGrid.frame(of: zone, in: bounds, gap: gap) }

    override func draw(_ dirtyRect: NSRect) {
        #if DEBUG
        texts = []
        #endif
        for (i, zone) in grid.zones.enumerated() {
            let rect = frame(of: zone).insetBy(dx: 2, dy: 2) // the outline stays inside
            let path = NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12)
            let isOn = highlighted.contains(i)
            (isOn ? NSColor.controlAccentColor.withAlphaComponent(0.5) : NSColor.black.withAlphaComponent(zoneOpacity * 1.6)).setFill()
            path.fill()
            NSColor.controlAccentColor.withAlphaComponent(isOn ? 1 : 0.75).setStroke()
            path.lineWidth = isOn ? 4 : 2
            path.stroke()
            drawLabel(i, zone, in: rect)
        }
    }

    func drawLabel(_ i: Int, _ zone: CGRect, in rect: NSRect) {
        draw("\(i + 1)", size: min(56, rect.height / 3), at: NSPoint(x: rect.midX, y: rect.midY))
    }

    #if DEBUG
    private(set) var texts: [String] = []
    #endif

    func draw(_ text: String, size: CGFloat, at center: NSPoint) {
        #if DEBUG
        texts.append(text)
        #endif
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 6
        shadow.shadowColor = .black.withAlphaComponent(0.6)
        let string = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: NSColor.white, .shadow: shadow])
        let box = string.size()
        string.draw(at: NSPoint(x: center.x - box.width / 2, y: center.y - box.height / 2))
    }
}
