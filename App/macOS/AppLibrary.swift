import AppKit
import CoreServices
import LauncherKit
import WindowKit

/// What the launcher can run, and how often it was used, kept in memory. The disk is only read at launch and when an app folder changes.
final class AppLibrary {
    private(set) var apps: [Entry] = []
    private var entries = WindowAction.entries
    var onChange: () -> Void = {}

    private var usage: UsageHistory
    private let usageURL: URL
    private var stream: FSEventStreamRef?
    private var scan: Task<Void, Never>?
    private let icons = NSCache<NSString, NSImage>()

    init(usageURL: URL = .applicationSupportDirectory.appending(path: "AppLancelot/usage.json")) {
        self.usageURL = usageURL
        usage = .load(from: usageURL)
        icons.countLimit = 64
    }

    func start() {
        refresh()
        watch()
    }

    func results(for query: String, limit: Int) -> [Entry] {
        EntrySearch.results(for: query, in: entries, usage: usage, limit: limit)
    }

    func recordLaunch(of entry: Entry) {
        usage.recordLaunch(of: entry.id)
        saveUsage()
    }

    func saveUsage() {
        do { try usage.save(to: usageURL) } catch { NSLog("AppLancelot: usage not saved: \(error)") }
    }

    /// Drawn once at the displayed size: the original icons hold much larger bitmaps.
    func icon(for entry: Entry) -> NSImage {
        if let icon = icons.object(forKey: entry.id as NSString) { return icon }
        let icon = switch entry.target {
        case .app(let path): appIcon(path)
        case .window(let action): action.icon
        }
        icons.setObject(icon, forKey: entry.id as NSString)
        return icon
    }

    private func appIcon(_ path: String) -> NSImage {
        // Resolved, or Safari (a link) would show an alias arrow.
        let source = NSWorkspace.shared.icon(forFile: URL(filePath: path).resolvingSymlinksInPath().path(percentEncoded: false))
        let side = LauncherLayout.iconSize, pixels = Int(side * 2)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return source }
        bitmap.size = NSSize(width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        source.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        let icon = NSImage(size: bitmap.size)
        icon.addRepresentation(bitmap)
        return icon
    }

    private func refresh() {
        scan?.cancel()
        scan = Task {
            let found = await Self.scanInBackground()
            guard !Task.isCancelled, found != apps else { return }
            apps = found
            entries = found + WindowAction.entries
            icons.removeAllObjects()
            onChange()
        }
    }

    @concurrent private static func scanInBackground() async -> [Entry] { AppScanner.scan() }

    /// Waits two seconds to group the many changes of one installation.
    private func watch() {
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let paths = AppScanner.defaultRoots.map { $0.path(percentEncoded: false) } as CFArray
        stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            let library = Unmanaged<AppLibrary>.fromOpaque(info!).takeUnretainedValue()
            MainActor.assumeIsolated { library.refresh() }
        }, &context, paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2, FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone))
        guard let stream else { return NSLog("AppLancelot: app folders are not watched") }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }
}
