import Foundation

public enum EntrySearch {
    /// Points between two match tiers. Usage adds at most `usageWeight`, so a favourite can climb one tier but not two.
    static let tierWeight = 100.0
    static let usageWeight = 150.0
    /// For an equal match an app comes before a window action, which is still ahead of any weaker match.
    static let actionPenalty = 50.0
    /// Open windows come and go: they must not take the place of an app or an action that matches as well.
    static let windowPenalty = 60.0
    /// The many cells of the grids come after everything else that matches as well.
    static let cellPenalty = 90.0

    /// With an empty query, returns the entries already used, most used first.
    public static func results(for query: String, in entries: [Entry], usage: UsageHistory, limit: Int, at date: Date = .now) -> [Entry] {
        let q = SearchKey.fold(query.trimmingCharacters(in: .whitespaces))
        var hits: [(entry: Entry, score: Double)] = []
        for entry in entries {
            let points = usage.points(for: entry.id, at: date)
            let bonus = usageWeight * points / (points + 5)
            let penalty = switch entry.target {
            case .app: 0.0
            case .window(let action): action.isCell ? cellPenalty : actionPenalty
            case .open: windowPenalty
            }
            if q.isEmpty {
                if points > 0 { hits.append((entry, bonus)) }
            } else if let tier = entry.keys.compactMap({ Matcher.tier(q, in: $0) }).max() {
                hits.append((entry, Double(tier.rawValue) * tierWeight + bonus - penalty))
            }
        }
        hits.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.entry.name.count != b.entry.name.count { return a.entry.name.count < b.entry.name.count }
            return a.entry.name.localizedStandardCompare(b.entry.name) == .orderedAscending
        }
        return hits.prefix(limit).map(\.entry)
    }
}
