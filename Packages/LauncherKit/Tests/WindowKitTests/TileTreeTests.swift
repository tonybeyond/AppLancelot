import CoreGraphics
import Testing
@testable import WindowKit

private typealias Tree = TileTree<Int>
private let screen = CGRect(x: 0, y: 39, width: 1800, height: 1094)

/// Unlike #expect, accepts calls that change the tree.
private func check(_ ok: Bool, at location: SourceLocation = #_sourceLocation) { #expect(ok, sourceLocation: location) }

private func overlapping(_ frames: [Int: CGRect]) -> Int {
    let f = frames.values.map { $0.insetBy(dx: 0.5, dy: 0.5) }
    return f.indices.reduce(0) { n, i in n + f.indices.filter { $0 > i && f[$0].intersects(f[i]) }.count }
}

@Suite struct TileTreeTests {
    private func space(_ gap: Double = 0, _ minimums: [Int: CGSize] = [:], _ area: CGRect = CGRect(x: 0, y: 0, width: 1200, height: 900)) -> Tree.Space { Tree.Space(area, gap: gap, minimums: minimums) }
    private func tree(_ n: Int, _ s: Tree.Space) -> Tree {
        var t = Tree()
        for i in 1...n { t.insert(i, near: i - 1, in: s) }
        return t
    }

    @Test(arguments: 1...9, [0.0, 8, 24]) func fillsWithoutOverlap(n: Int, gap: Double) {
        let s = space(gap), f = tree(n, s).frames(in: s)
        check(f.count == n && overlapping(f) == 0)
        check(f.values.allSatisfy { s.area.contains($0) })
    }
    @Test func spirals() {
        let s = space(), f = tree(3, s).frames(in: s)
        check(f[1] == CGRect(x: 0, y: 0, width: 600, height: 900))
        check(f[2] == CGRect(x: 600, y: 0, width: 600, height: 450))
        check(f[3] == CGRect(x: 600, y: 450, width: 600, height: 450))
    }
    /// The case seen on screen: three Finder windows, which refuse to be narrow, and two small ones.
    @Test func threeFindersAndTwoSmallWindows() {
        let finder = CGSize(width: 578, height: 300)
        for order in [[1, 2, 3, 4, 5], [4, 1, 5, 2, 3], [1, 4, 2, 5, 3]] {
            let s = Tree.Space(screen, gap: 8, minimums: [1: finder, 2: finder, 3: finder])
            var t = Tree()
            for (i, id) in order.enumerated() { t.insert(id, near: i > 0 ? order[i - 1] : nil, in: s) }
            let f = t.frames(in: s)
            check(overlapping(f) == 0 && f.count == 5)
            check([1, 2, 3].allSatisfy { f[$0]!.width >= 578 && f[$0]!.height >= 300 })
        }
    }
    @Test func learnedMinimumsRebuildTheTree() {
        var t = tree(5, space())
        let s = space(0, [4: CGSize(width: 700, height: 400), 5: CGSize(width: 700, height: 400)])
        check(t.settle(in: s).isEmpty)
        let f = t.frames(in: s)
        check(f[4]!.width >= 700 && f[5]!.width >= 700 && f[4]!.height >= 400 && f[5]!.height >= 400)
        check(Set(t.ids) == [1, 2, 3, 4, 5])
    }
    @Test func stacksWhatDoesNotFitThenFreesIt() {
        let big = CGSize(width: 700, height: 500), s = space(0, [1: big, 2: big])
        var t = tree(2, s)
        check(t.leaves == [[1, 2]])
        check(t.settle(in: s).isEmpty && t.leaves == [[1, 2]])
        t.remove(2)
        t.insert(3, near: 1, in: s)
        check(t.leaves.count == 2)
        var u = tree(2, s)
        let larger = space(0, [1: big, 2: big], CGRect(x: 0, y: 0, width: 2000, height: 1000))
        check(u.settle(in: larger).isEmpty && u.leaves.count == 2)
    }
    @Test func refusesWhatIsLargerThanTheScreen() {
        let s = space(0, [2: CGSize(width: 1300, height: 100)])
        var t = Tree()
        check(t.insert(1, near: nil, in: s))
        check(!t.insert(2, near: 1, in: s))
        check(t.ids == [1])
    }
    @Test func removing() {
        let s = space()
        var t = tree(3, s)
        t.remove(2)
        check(t.frames(in: s)[3] == CGRect(x: 600, y: 0, width: 600, height: 900))
        t.remove(1); t.remove(3)
        check(t.root == nil)
    }
    @Test func neighbours() {
        let s = space(8), f = tree(3, s).frames(in: s)
        check(Tree.neighbour(of: 1, toward: .right, in: f) == 2)
        check(Tree.neighbour(of: 3, toward: .left, in: f) == 1)
        check(Tree.neighbour(of: 3, toward: .top, in: f) == 2)
        check(Tree.neighbour(of: 1, toward: .top, in: f) == nil)
        check(Tree.neighbour(of: 1, toward: .left, in: f) == nil)
    }
    @Test func swapping() {
        let s = space(), before = tree(4, s)
        var t = before
        t.swap(1, 3)
        let (a, b) = (before.frames(in: s), t.frames(in: s))
        check(b[1] == a[3] && b[3] == a[1] && b[2] == a[2] && b[4] == a[4])
    }
    @Test func moving() {
        let s = space()
        var t = tree(2, s)
        check(t.move(1, toward: .right, in: s) && t.leaves == [[2], [1]])
        check(!t.move(1, toward: .right, in: s))
        var u = tree(3, s)
        check(u.move(1, toward: .right, in: s))
        check(u.frames(in: s)[1] == CGRect(x: 600, y: 0, width: 600, height: 450))
        check(u.move(1, toward: .bottom, in: s))
        check(u.frames(in: s)[1] == CGRect(x: 0, y: 675, width: 1200, height: 225))
        // No room beside the neighbour: they trade places.
        let wide = CGSize(width: 1000, height: 100), narrow = space(0, [1: wide, 2: wide])
        var v = tree(2, narrow)
        check(v.leaves == [[1], [2]] && v.move(1, toward: .bottom, in: narrow) && v.leaves == [[2], [1]])
    }
    @Test func togglingTheSplit() {
        let s = space()
        var t = tree(2, s)
        check(t.toggleSplit(of: 1, in: s))
        check(t.frames(in: s)[1] == CGRect(x: 0, y: 0, width: 1200, height: 450))
        var alone = tree(1, s)
        check(!alone.toggleSplit(of: 1, in: s))
    }
    @Test func resizing() {
        let s = space()
        var t = tree(3, s)
        check(t.moveEdge(.right, of: 1, by: 90, in: s))
        check(t.frames(in: s)[1]!.width == 690 && t.frames(in: s)[2]!.minX == 690)
        check(!t.moveEdge(.left, of: 1, by: 90, in: s))
        check(t.moveEdge(.left, of: 3, by: -90, in: s) && t.frames(in: s)[1]!.width == 600)
        check(t.resize(3, width: 60, height: 60, in: s))
        check(t.frames(in: s)[3]! == CGRect(x: 540, y: 390, width: 660, height: 510))
        // A minimum size stops it, and coming back answers at once.
        let m = space(0, [2: CGSize(width: 500, height: 0)])
        for _ in 0..<5 { t.moveEdge(.right, of: 1, by: 200, in: m) }
        check(t.frames(in: m)[2]!.width == 500)
        t.moveEdge(.right, of: 1, by: -100, in: m)
        check(t.frames(in: m)[2]!.width == 600)
    }
    /// Many random operations, with minimum sizes: never an overlap, a lost window or a window off the screen.
    @Test(arguments: 1...40) func randomOperations(seed: UInt64) {
        var state = seed &* 0x9E3779B97F4A7C15
        func random(_ n: Int) -> Int { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return Int(state % UInt64(n)) }
        var minimums: [Int: CGSize] = [:]
        for i in 1...9 where random(2) == 0 { minimums[i] = CGSize(width: 200 + random(500), height: 100 + random(400)) }
        let s = Tree.Space(screen, gap: 8, minimums: minimums), edges = [WindowAction.Edge.left, .right, .top, .bottom]
        var t = Tree(), present = Set<Int>()
        for _ in 0..<150 {
            let id = 1 + random(9)
            switch random(6) {
            case 0: t.remove(id); present.remove(id)
            case 1, 2: if t.insert(id, near: 1 + random(9), in: s) { present.insert(id) }
            case 3: _ = t.move(id, toward: edges[random(4)], in: s)
            case 4: _ = t.resize(id, width: Double(random(200) - 100), height: Double(random(200) - 100), in: s)
            default: _ = t.toggleSplit(of: id, in: s)
            }
            present.subtract(t.settle(in: s))
            check(Set(t.ids) == present && t.ids.count == present.count)
            let f = t.frames(in: s)
            check(overlapping(Dictionary(uniqueKeysWithValues: t.leaves.map { ($0[0], f[$0[0]]!) })) == 0)
            check(f.allSatisfy { id, r in s.area.insetBy(dx: -1, dy: -1).contains(r) && r.width >= (minimums[id]?.width ?? 0) - 1 && r.height >= (minimums[id]?.height ?? 0) - 1 })
        }
    }
}

@Suite struct ZoneGridTests {
    let thirds = ZoneGrid(columns: [0.25, 0.5, 0.25])
    func covers(_ g: ZoneGrid) -> Bool { ZoneGrid(zones: g.zones) != nil }

    @Test func splitting() {
        var g = thirds
        check(g.split(1, vertical: false, at: 0.4) && g.zones.count == 4 && covers(g))
        check(!g.split(0, vertical: true, at: 0.01) && g.zones.count == 4)
    }
    @Test func merging() {
        var g = ZoneGrid(columns: [0.5, 0.5], rows: [0.5, 0.5])
        g.merge([0, 1])
        check(g.zones.count == 3 && covers(g) && g.zones[0] == CGRect(x: 0, y: 0, width: 1, height: 0.5))
        // A diagonal takes everything between.
        var h = ZoneGrid(columns: [0.5, 0.5], rows: [0.5, 0.5])
        h.merge([0, 3])
        check(h.zones == [CGRect(x: 0, y: 0, width: 1, height: 1)])
    }
    /// Two lines one point apart on a large display stay two lines.
    @Test func linesOnePointApart() {
        let point = 1.0 / 5120
        var g = ZoneGrid(columns: [0.5, 0.5], rows: [0.5, 0.5])
        g.merge([0, 1])
        g.split(0, vertical: true, at: 0.5 + point)
        check(g.zones.count == 4 && covers(g))
        let vertical = g.dividers.filter(\.vertical)
        check(vertical.count == 2 && abs(abs(vertical[0].position - vertical[1].position) - point) < 1e-9)
        for d in vertical { var h = g; check(abs(h.move(d, to: d.position + point) - d.position - point) < 1e-9 && covers(h) && h != g) }
    }
    @Test func dividers() {
        var g = thirds
        check(g.dividers.count == 2)
        check(g.move(g.dividers[0], to: 0.4) == 0.4 && covers(g) && g.zones[0].width == 0.4)
        check(g.move(g.dividers[0], to: 0) == 0.05 && covers(g))
        g.split(1, vertical: false, at: 0.5)
        let horizontal = g.dividers.filter { !$0.vertical }
        check(horizontal.count == 1 && horizontal[0].range.lowerBound == 0.05)
        check(g.dividers.filter(\.vertical).allSatisfy { $0.range == 0...1 })
        for d in [0.1, 0.3, 0.62] { g.move(g.dividers[1], to: d); check(covers(g)) }
    }
    @Test func targets() {
        let reach = CGSize(width: 0.02, height: 0.02)
        check(thirds.target(at: CGPoint(x: 0.1, y: 0.5), reach: reach) == [0])
        check(thirds.target(at: CGPoint(x: 0.26, y: 0.5), reach: reach) == [0, 1])
        check(thirds.union([0, 1]) == CGRect(x: 0, y: 0, width: 0.75, height: 1))
    }
    @Test(arguments: [0.0, 5, 8, 24]) func gaps(gap: Double) {
        let area = CGRect(x: 0, y: 39, width: 1800, height: 1094)
        let f = thirds.zones.map { ZoneGrid.frame(of: $0, in: area, gap: gap) }
        check(f[0].minX == gap && f[0].minY == 39 + gap && f[2].maxX == 1800 - gap && f[2].maxY == 1133 - gap)
        check(f[1].minX - f[0].maxX == gap && f[2].minX - f[1].maxX == gap)
        let joined = ZoneGrid.frame(of: thirds.union([0, 1]), in: area, gap: gap)
        check(joined.minX == f[0].minX && joined.maxX == f[1].maxX)
    }
    @Test func saving() {
        check(ZoneGrid(saved: thirds.saved) == thirds)
        check(ZoneGrid(saved: [[0, 0, 0.5, 1]]) == nil)
        check(ZoneGrid(saved: [[0, 0, 0.6, 1], [0.4, 0, 0.4, 1]]) == nil)
        check(ZoneGrid(saved: [[1]]) == nil)
    }
}
