import ApplicationServices
import Foundation
import Testing
@testable import WindowKit
@testable import LauncherKit

private func app(_ name: String, file: String? = nil) -> Entry { Entry(name: name, target: .app(path: "/Applications/\(file ?? name).app"), alias: file) }
private let day: TimeInterval = 86_400
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func names(_ query: String, _ apps: [Entry], _ usage: UsageHistory = .init(), limit: Int = 8) -> [String] {
    EntrySearch.results(for: query, in: apps, usage: usage, limit: limit, at: t0).map(\.name)
}

@Suite struct MatchingTests {
    @Test(arguments: [
        ("safari", MatchTier.exact), ("saf", .prefix), ("SAF", .prefix),
    ]) func tiers(query: String, expected: MatchTier) {
        #expect(Matcher.tier(SearchKey.fold(query), in: SearchKey("Safari")) == expected)
    }
    @Test func wordStartAndInside() {
        #expect(Matcher.tier(Array("chrome"), in: SearchKey("Google Chrome")) == .wordStart)
        #expect(Matcher.tier(Array("code"), in: SearchKey("Xcode")) == .inside)
        #expect(Matcher.tier(Array("edit"), in: SearchKey("TextEdit")) == .wordStart)
    }
    @Test func laterWordStartBeatsEarlierInside() {
        #expect(Matcher.tier(Array("app"), in: SearchKey("Snapp App")) == .wordStart)
    }
    @Test func initials() {
        #expect(Matcher.tier(Array("vsc"), in: SearchKey("Visual Studio Code")) == .wordStart)
        #expect(Matcher.tier(Array("sc"), in: SearchKey("Visual Studio Code")) == .wordStart)
    }
    @Test func scattered() {
        #expect(Matcher.tier(Array("clndr"), in: SearchKey("Calendar")) == .scattered)
        #expect(Matcher.tier(Array("xz"), in: SearchKey("Firefox")) == nil)
        #expect(Matcher.tier(Array("lndr"), in: SearchKey("Calendar")) == nil)
    }
    @Test func queryLongerThanName() { #expect(Matcher.tier(Array("mailbox"), in: SearchKey("Mail")) == nil) }
    @Test func accentsAndCase() { #expect(names("reglages", [app("Réglages Système")]) == ["Réglages Système"]) }
    @Test func accentInQuery() { #expect(names("é", [app("Echo")]) == ["Echo"]) }
    @Test func findsEnglishFileName() { #expect(names("calen", [app("Calendrier", file: "Calendar")]) == ["Calendrier"]) 
        #expect(names("calendar", [app("Calendrier", file: "Calendar")]) == ["Calendrier"]) }
    @Test func emptyNameDoesNotCrash() { #expect(names("a", [app("")]) == []) }
}

@Suite struct RankingTests {
    let apps = [app("Safe Exam Browser"), app("Safari"), app("Xcode"), app("Codex"), app("Mail")]
    @Test func shorterNameWinsTies() { #expect(names("saf", apps) == ["Safari", "Safe Exam Browser"]) }
    @Test func usageReordersEqualMatches() {
        var u = UsageHistory(); u.recordLaunch(of: "/Applications/Safe Exam Browser.app", at: t0)
        #expect(names("saf", apps, u).first == "Safe Exam Browser")
    }
    @Test func favouriteClimbsOneTierButNotTwo() {
        var u = UsageHistory(); for _ in 0..<100 { u.recordLaunch(of: "/Applications/Heavy.app", at: t0) }
        func top(_ q: String, _ heavy: String, _ other: String) -> String? {
            names(q, [Entry(name: heavy, target: .app(path: "/Applications/Heavy.app")), app(other)], u).first
        }
        #expect(top("code", "My Code", "Codex") == "My Code")   // word start beats prefix thanks to usage
        #expect(top("code", "Xcode", "Codex") == "Codex")       // two tiers apart: the better match stays first
    }
    @Test func emptyQueryShowsOnlyUsedApps() {
        var u = UsageHistory()
        #expect(names("", apps, u) == [])
        u.recordLaunch(of: "/Applications/Mail.app", at: t0)
        for _ in 0..<2 { u.recordLaunch(of: "/Applications/Xcode.app", at: t0) }
        #expect(names("  ", apps, u) == ["Xcode", "Mail"])
    }
    @Test func appsComeBeforeActionsForAnEqualMatch() {
        let action = Entry(name: "Left Half", target: .window(.named("leftHalf")!))
        #expect(names("left", [action, app("Leftovers Manager")]) == ["Leftovers Manager", "Left Half"])
        #expect(names("left", [action, app("Go Left")]) == ["Left Half", "Go Left"])
        var u = UsageHistory(); u.recordLaunch(of: action.id, at: t0)
        #expect(names("", [action], u) == ["Left Half"])
    }
    @Test func openWindowsComeAfterAppsAndActions() {
        func window(_ title: String, of app: String, _ pid: pid_t) -> Entry {
            Entry(name: title, target: .open(OpenWindow(window: WindowRef(element: AXUIElementCreateApplication(pid), pid: pid), title: title), app: app, path: "/Applications/\(app).app"), alias: app)
        }
        let mail = window("Invoice from March", of: "Mail", 1), web = window("Left or right?", of: "Safari", 2)
        let all = apps + [mail, web, Entry(name: "Left Half", target: .window(.named("leftHalf")!))]
        #expect(names("invoice", all) == ["Invoice from March"])
        #expect(names("march", all) == ["Invoice from March"])
        #expect(names("mail", all) == ["Mail", "Invoice from March"])
        #expect(names("left", all) == ["Left Half", "Left or right?"])
        #expect(names("", all) == [])
        #expect(mail.id != web.id)
    }
    @Test func limit() { #expect(names("a", (0..<20).map { app("App \($0)") }, limit: 8).count == 8) }
}

@Suite struct UsageTests {
    @Test func halfLife() {
        var u = UsageHistory(); u.recordLaunch(of: "a", at: t0)
        #expect(abs(u.points(for: "a", at: t0 + 14 * day) - 0.5) < 1e-9)
        u.recordLaunch(of: "a", at: t0 + 14 * day)
        #expect(abs(u.points(for: "a", at: t0 + 14 * day) - 1.5) < 1e-9)
    }
    @Test func clockGoingBackDoesNotInflate() {
        var u = UsageHistory(); u.recordLaunch(of: "a", at: t0)
        #expect(u.points(for: "a", at: t0 - 100 * day) == 1)
    }
    @Test func savesAndReloads() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID())/usage.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(UsageHistory.load(from: url) == UsageHistory())
        var u = UsageHistory(); u.recordLaunch(of: "a", at: t0); try u.save(to: url)
        #expect(UsageHistory.load(from: url) == u)
        try Data("broken".utf8).write(to: url)
        #expect(UsageHistory.load(from: url) == UsageHistory())
    }
}

@Suite struct ScannerTests {
    @Test func scansTwoLevelsAndSkipsAppContents() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "\(UUID())"); defer { try? fm.removeItem(at: root) }
        for p in ["One.app/Contents/Inner.app", "Suite/Two.app", "Suite/More/Three.app", "a/b/c/TooDeep.app", ".Hidden.app"] {
            try fm.createDirectory(at: root.appending(path: p), withIntermediateDirectories: true)
        }
        try fm.createSymbolicLink(at: root.appending(path: "Link.app"), withDestinationURL: root.appending(path: "One.app"))
        let names = AppScanner.scan(roots: [root, root], extras: []).map(\.name)
        #expect(names.count == 3)
        #expect(Set(names).isSuperset(of: ["Two", "Three"]))
    }
    @Test func findsSystemApps() {
        let paths = AppScanner.scan().map(\.id)
        #expect(paths.contains("/Applications/Safari.app"))
        #expect(paths.contains("/System/Library/CoreServices/Finder.app"))
        #expect(paths.contains { $0.hasSuffix("/Utilities/Terminal.app") })
    }
}
