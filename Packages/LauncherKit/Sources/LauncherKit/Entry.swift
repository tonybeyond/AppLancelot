import Foundation
import WindowKit

/// Something the launcher can run: an installed app, an open window or a window action, with its searchable names prepared once so that a query allocates almost nothing.
public struct Entry: Sendable, Equatable {
    public enum Target: Sendable, Equatable { case app(path: String), window(WindowAction), open(OpenWindow, app: String, path: String) }

    public let name: String
    public let target: Target
    let keys: [SearchKey]

    /// Key of the usage history, where open windows never go. For an app, its path as found on disk.
    public var id: String {
        switch target {
        case .app(let path): path
        case .window(let action): "window:\(action.id)"
        case .open(let window, _, _): "open:\(window.id)"
        }
    }

    /// `alias` is a second name to search: for an app its name on disk ("Calendar"), which can differ from the localized `name` ("Calendrier"); for an open window, the name of its app.
    public init(name: String, target: Target, alias: String? = nil) {
        self.name = name
        self.target = target
        var keys = [SearchKey(name)]
        if let alias {
            let key = SearchKey(alias)
            if key != keys[0] { keys.append(key) }
        }
        self.keys = keys
    }
}

/// Case- and accent-insensitive text, with the position of each word start.
struct SearchKey: Sendable, Equatable {
    let text: [Character]
    let isWordStart: [Bool]

    init(_ string: String) {
        var text: [Character] = [], starts: [Bool] = []
        var previous: Character?
        for original in string {
            let isStart = previous.map { p in
                !(p.isLetter || p.isNumber) || (original.isUppercase && p.isLowercase) || (original.isNumber && p.isLetter)
            } ?? true
            for (i, c) in SearchKey.fold(String(original)).enumerated() {
                text.append(c)
                starts.append(isStart && i == 0 && (c.isLetter || c.isNumber))
            }
            previous = original
        }
        self.text = text
        isWordStart = starts
    }

    static func fold(_ s: String) -> [Character] {
        Array(s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil))
    }
}
