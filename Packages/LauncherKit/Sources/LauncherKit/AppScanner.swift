import Foundation

public enum AppScanner {
    public static var defaultRoots: [URL] {
        ["/Applications", "/System/Applications", "/System/Library/CoreServices/Applications", NSHomeDirectory() + "/Applications"]
            .map { URL(filePath: $0, directoryHint: .isDirectory) }
    }
    /// Apps outside the scanned folders that people still expect to find.
    public static let extraApps = [URL(filePath: "/System/Library/CoreServices/Finder.app")]

    /// Looks two folders deep (/Applications/Utilities, /Applications/Vendor/Suite) and never inside an app.
    public static func scan(roots: [URL] = defaultRoots, extras: [URL] = extraApps) -> [Entry] {
        var found: [Entry] = [], seen = Set<String>()
        func add(_ url: URL) {
            // Safari is a link into a system volume: the resolved path avoids listing an app twice.
            guard seen.insert(url.resolvingSymlinksInPath().path(percentEncoded: false)).inserted else { return }
            let file = url.deletingPathExtension().lastPathComponent
            var name = (try? url.resourceValues(forKeys: [.localizedNameKey]).localizedName) ?? file
            if name.hasSuffix(".app") { name.removeLast(4) }
            var path = url.path(percentEncoded: false)
            if path.hasSuffix("/") { path.removeLast() }
            found.append(Entry(name: name, target: .app(path: path), alias: file))
        }
        func walk(_ folder: URL, depth: Int) {
            // Not .skipsHiddenFiles: macOS flags the /Applications/Safari.app link as hidden.
            let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.localizedNameKey, .isDirectoryKey])) ?? []
            for item in items where !item.lastPathComponent.hasPrefix(".") {
                if item.pathExtension.lowercased() == "app" { add(item) }
                else if depth < 2, (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { walk(item, depth: depth + 1) }
            }
        }
        roots.forEach { walk($0, depth: 0) }
        extras.filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }.forEach(add)
        return found
    }
}
