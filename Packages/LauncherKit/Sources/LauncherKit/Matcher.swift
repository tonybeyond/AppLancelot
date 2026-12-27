/// How well a query matches a name, from weakest to strongest.
enum MatchTier: Int, Comparable {
    case scattered = 1, inside, wordStart, prefix, exact
    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

enum Matcher {
    /// `query` must already be folded and must not be empty.
    static func tier(_ query: [Character], in key: SearchKey) -> MatchTier? {
        let text = key.text
        guard query.count <= text.count else { return nil }
        var best: MatchTier?
        for start in 0...(text.count - query.count) where text[start] == query[0] {
            guard query.indices.allSatisfy({ text[start + $0] == query[$0] }) else { continue }
            if start == 0 { return query.count == text.count ? .exact : .prefix }
            best = max(best ?? .inside, key.isWordStart[start] ? .wordStart : .inside)
        }
        if let best { return best }
        if initials(query, in: key) { return .wordStart }
        return scattered(query, in: key) ? .scattered : nil
    }

    /// "vsc" finds "Visual Studio Code".
    private static func initials(_ query: [Character], in key: SearchKey) -> Bool {
        guard query.count > 1 else { return false }
        var next = 0
        for i in key.text.indices where key.isWordStart[i] {
            guard key.text[i] == query[next] else {
                if next == 0 { continue } else { return false }
            }
            next += 1
            if next == query.count { return true }
        }
        return false
    }

    /// Letters in order, starting at a word: "clndr" finds "Calendar", but "x" alone does not find "Firefox" this way.
    private static func scattered(_ query: [Character], in key: SearchKey) -> Bool {
        guard query.count > 1 else { return false }
        for start in key.text.indices where key.isWordStart[start] && key.text[start] == query[0] {
            var next = 1
            for i in (start + 1)..<max(start + 1, key.text.count) where next < query.count && key.text[i] == query[next] { next += 1 }
            if next == query.count { return true }
        }
        return false
    }
}
