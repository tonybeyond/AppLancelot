import Foundation

/// How often and how recently each app was launched. A launch is worth 1 point and loses half its value every two weeks.
public struct UsageHistory: Codable, Sendable, Equatable {
    struct Record: Codable, Equatable { var points: Double; var date: Date }
    static let halfLife: TimeInterval = 14 * 86_400
    private var records: [String: Record] = [:]

    public init() {}

    public mutating func recordLaunch(of path: String, at date: Date = .now) {
        records[path] = Record(points: points(for: path, at: date) + 1, date: date)
    }

    public func points(for path: String, at date: Date = .now) -> Double {
        guard let r = records[path] else { return 0 }
        return r.points * pow(0.5, max(0, date.timeIntervalSince(r.date)) / Self.halfLife)
    }

    /// An unreadable or missing file gives an empty history: it only affects the ranking.
    public static func load(from url: URL) -> UsageHistory {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? UsageHistory()
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
