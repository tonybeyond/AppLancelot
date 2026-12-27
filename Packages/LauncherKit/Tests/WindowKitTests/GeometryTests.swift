import CoreGraphics
import Testing
@testable import WindowKit

/// A 1800x1169 laptop with its menu bar, and a larger display on its right, set higher.
private let laptop = CGRect(x: 0, y: 39, width: 1800, height: 1094)
private let external = CGRect(x: 1800, y: -300, width: 2560, height: 1415)
private let window = CGRect(x: 100, y: 100, width: 900, height: 547)

private func go(_ a: String, _ w: CGRect = window, _ areas: [CGRect] = [laptop, external]) -> CGRect? {
    Geometry.target(for: WindowAction.named(a)!, window: w, areas: areas)?.frame
}

@Suite struct GeometryTests {
    @Test func flipsAppKitCoordinates() {
        #expect(Geometry.flipped(CGRect(x: 0, y: 36, width: 1800, height: 1094), mainScreenHeight: 1169) == laptop)
        #expect(Geometry.flipped(CGRect(x: 1800, y: 54, width: 2560, height: 1415), mainScreenHeight: 1169) == external)
    }
    @Test func halves() {
        #expect(go("leftHalf") == CGRect(x: 0, y: 39, width: 900, height: 1094))
        #expect(go("rightHalf") == CGRect(x: 900, y: 39, width: 900, height: 1094))
        #expect(go("topHalf") == CGRect(x: 0, y: 39, width: 1800, height: 547))
        #expect(go("bottomHalf") == CGRect(x: 0, y: 586, width: 1800, height: 547))
        #expect(go("fill") == laptop)
    }
    @Test func usesTheScreenOfTheWindow() {
        #expect(go("leftHalf", CGRect(x: 2000, y: 0, width: 500, height: 500)) == CGRect(x: 1800, y: -300, width: 1280, height: 1415))
        // Mostly on the external display.
        #expect(go("fill", CGRect(x: 1700, y: 100, width: 600, height: 400)) == external)
        // Out of sight, below the laptop.
        #expect(go("fill", CGRect(x: 300, y: 5000, width: 600, height: 400)) == laptop)
    }
    @Test(arguments: [1800.0, 1801, 1512, 2560, 1001]) func thirdsTouchWithoutOverlap(width: Double) throws {
        let area = CGRect(x: 7, y: 39, width: width, height: 900)
        let f = try ["leftThird", "centerThird", "rightThird"].map { try #require(go($0, area, [area])) }
        #expect(f[0].minX == area.minX && f[0].maxX == f[1].minX && f[1].maxX == f[2].minX && f[2].maxX == area.maxX)
        #expect(try #require(go("leftTwoThirds", area, [area])).maxX == f[2].minX)
        #expect(try #require(go("rightTwoThirds", area, [area])).minX == f[1].minX)
    }
    @Test func displaysKeepPlaceAndShare() throws {
        let half = try #require(go("leftHalf"))
        #expect(go("nextDisplay", half) == CGRect(x: 1800, y: -300, width: 1280, height: 1415))
        #expect(go("previousDisplay", half) == go("nextDisplay", half)) // two displays: both ways lead to the other one
        #expect(go("nextDisplay", external) == laptop)
        #expect(go("nextDisplay", half, [laptop]) == nil)
    }
    @Test func displaysGoFromLeftToRight() {
        let middle = CGRect(x: -1000, y: 0, width: 1000, height: 800), left = CGRect(x: -2000, y: 0, width: 1000, height: 800)
        #expect(go("nextDisplay", laptop, [laptop, middle, left]) == left)
        #expect(go("previousDisplay", laptop, [laptop, middle, left]) == middle)
        #expect(go("nextDisplay", left, [laptop, middle, left]) == middle)
    }
    @Test func displayChangeStaysInside() throws {
        let f = try #require(go("nextDisplay", CGRect(x: 1500, y: 900, width: 900, height: 900), [laptop, CGRect(x: 5000, y: 0, width: 1000, height: 800)]))
        #expect(CGRect(x: 5000, y: 0, width: 1000, height: 800).contains(f))
    }
    @Test func minimumSizeStaysOnScreen() {
        let right = CGRect(x: 1200, y: 39, width: 600, height: 1094)
        #expect(Geometry.settled(actual: CGSize(width: 800, height: 1094), target: right, area: laptop) == CGPoint(x: 1000, y: 39))
        #expect(Geometry.settled(actual: CGSize(width: 500, height: 1094), target: right, area: laptop) == right.origin)
        #expect(Geometry.settled(actual: CGSize(width: 2500, height: 1500), target: right, area: laptop) == laptop.origin)
    }
    @Test func noScreen() { #expect(go("fill", window, []) == nil) }

    @Test func everyActionHasItsOwnID() { #expect(Set(WindowAction.all.map(\.id)).count == WindowAction.all.count) }
    @Test func gridCellsCoverTheScreen() {
        for group in [WindowAction.Group.sixths, .eighths, .ninths, .twelfths, .sixteenths] {
            for portrait in [false, true] {
                var areaOf: [String: Double] = [:]
                for a in WindowAction.all where a.group == group {
                    let u = a.unitFrame(portrait: portrait)!
                    #expect(CGRect(x: -0.001, y: -0.001, width: 1.002, height: 1.002).contains(u))
                    areaOf[String(a.id.prefix(while: { $0 != "-" })), default: 0] += u.width * u.height
                }
                #expect(areaOf.values.allSatisfy { abs($0 - 1) < 1e-9 })
            }
        }
    }
    @Test func portraitScreensStackThirds() {
        let portrait = CGRect(x: 0, y: 0, width: 900, height: 1500)
        #expect(go("leftThird", portrait, [portrait]) == CGRect(x: 0, y: 0, width: 900, height: 500))
        #expect(go("leftHalf", portrait, [portrait]) == CGRect(x: 0, y: 0, width: 450, height: 1500))
        #expect(go("cell3x2-3-1", portrait, [portrait]) == CGRect(x: 0, y: 1000, width: 450, height: 500))
    }
    @Test func centers() {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 1000), w = CGRect(x: 7, y: 9, width: 400, height: 200)
        #expect(go("center", w, [area]) == CGRect(x: 300, y: 400, width: 400, height: 200))
        #expect(go("centerProminently", w, [area]) == CGRect(x: 300, y: 200, width: 400, height: 200))
        #expect(go("moveRight", w, [area]) == CGRect(x: 600, y: 400, width: 400, height: 200))
        #expect(go("moveUp", w, [area]) == CGRect(x: 300, y: 0, width: 400, height: 200))
        #expect(go("center", CGRect(x: 0, y: 0, width: 3000, height: 200), [area]) == CGRect(x: 0, y: 400, width: 1000, height: 200))
        #expect(go("fillHeight", w, [area]) == CGRect(x: 7, y: 0, width: 400, height: 1000))
    }
    @Test func resizing() {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        #expect(go("larger", CGRect(x: 300, y: 300, width: 400, height: 400), [area]) == CGRect(x: 285, y: 285, width: 430, height: 430))
        #expect(go("wider", CGRect(x: 0, y: 0, width: 500, height: 1000), [area]) == CGRect(x: 0, y: 0, width: 530, height: 1000))
        #expect(go("wider", CGRect(x: 500, y: 0, width: 500, height: 1000), [area]) == CGRect(x: 470, y: 0, width: 530, height: 1000))
        #expect(go("smaller", area, [area]) == CGRect(x: 15, y: 15, width: 970, height: 970))
        #expect(go("larger", area, [area]) == area)
        let tiny = CGRect(x: 0, y: 0, width: 130, height: 130)
        #expect(go("smaller", tiny, [area]) == tiny)
    }
    @Test func doublesAndHalves() {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 1000), w = CGRect(x: 400, y: 400, width: 200, height: 200)
        #expect(go("doubleLeft", w, [area]) == CGRect(x: 200, y: 400, width: 400, height: 200))
        #expect(go("doubleUp", w, [area]) == CGRect(x: 400, y: 200, width: 200, height: 400))
        #expect(go("doubleRight", CGRect(x: 700, y: 0, width: 200, height: 200), [area]) == CGRect(x: 700, y: 0, width: 300, height: 200))
        #expect(go("halveRight", area, [area]) == CGRect(x: 500, y: 0, width: 500, height: 1000))
        #expect(go("halveDown", area, [area]) == CGRect(x: 0, y: 500, width: 1000, height: 500))
        #expect(go("halveLeft", w, [area]) == nil)
    }
    @Test func numberedDisplays() {
        #expect(go("display2", laptop) == external)
        #expect(go("display1", laptop) == nil)
        #expect(go("display3", laptop) == nil)
    }
}

@Suite struct ArrangementTests {
    let area = CGRect(x: 0, y: 0, width: 1200, height: 900)
    func overlaps(_ f: [CGRect]) -> Bool {
        f.indices.contains { i in f.indices.contains { j in i < j && f[i].insetBy(dx: 0.5, dy: 0.5).intersects(f[j].insetBy(dx: 0.5, dy: 0.5)) } }
    }
    @Test(arguments: 1...11) func gridsFillTheScreen(n: Int) {
        let windows = Array(repeating: CGRect(x: 0, y: 0, width: 300, height: 300), count: n)
        for a in [WindowAction.Arrangement.grid, .rows, .columns] {
            let f = Geometry.arranged(windows, as: a, in: area)
            #expect(f.count == n && !overlaps(f))
            #expect(abs(f.map { $0.width * $0.height }.reduce(0, +) - 1200 * 900) < 1)
        }
    }
    @Test func cascadePutsTheFrontWindowLowest() {
        let f = Geometry.arranged([CGRect(x: 9, y: 9, width: 500, height: 400), CGRect(x: 5, y: 5, width: 2000, height: 300)], as: .cascade, in: area)
        #expect(f == [CGRect(x: 30, y: 30, width: 500, height: 400), CGRect(x: 0, y: 0, width: 1200, height: 300)])
    }
    @Test func mirror() {
        let w = CGRect(x: 100, y: 50, width: 300, height: 200)
        let once = Geometry.arranged([w], as: .mirror, in: area)
        #expect(once == [CGRect(x: 800, y: 50, width: 300, height: 200)])
        #expect(Geometry.arranged(once, as: .mirror, in: area) == [w])
    }
    @Test(arguments: 1...8, [0.0, 8, 16]) func dwindle(n: Int, gap: Double) {
        let f = Geometry.dwindle(minimums: Array(repeating: .zero, count: n), in: area, gap: gap)
        #expect(f.count == n && !overlaps(f))
        #expect(f.allSatisfy { area.insetBy(dx: gap, dy: gap).contains($0) })
        #expect(f[0].minX == gap && f[0].minY == gap)
        if n == 2 { let space = Double(f[1].minX - f[0].maxX); #expect(space == gap) }
    }
    @Test func dwindleHonoursMinimums() {
        // 1200 wide: the second window refuses less than 800, so the first one gives way.
        let f = Geometry.dwindle(minimums: [.zero, CGSize(width: 800, height: 100)], in: area, gap: 0)
        #expect(f == [CGRect(x: 0, y: 0, width: 400, height: 900), CGRect(x: 400, y: 0, width: 800, height: 900)])
        #expect(Geometry.dwindle(minimums: [CGSize(width: 700, height: 0), .zero], in: area, gap: 0)[0].width == 700)
        // Impossible to satisfy: nothing goes negative or off the screen.
        let g = Geometry.dwindle(minimums: Array(repeating: CGSize(width: 900, height: 900), count: 4), in: area, gap: 8)
        #expect(g.allSatisfy { $0.width > 0 && $0.height > 0 && area.contains($0) })
    }
    @Test func dwindleCutsTheOtherWayWhenOnlyThatFits() {
        let tall = CGSize(width: 200, height: 500), small = CGSize(width: 100, height: 130)
        let f = Geometry.dwindle(minimums: [tall, small], in: CGRect(x: 0, y: 0, width: 440, height: 535), gap: 0)
        #expect(f == [CGRect(x: 0, y: 0, width: 220, height: 535), CGRect(x: 220, y: 0, width: 220, height: 535)])
    }
    @Test func bandsRespectMinimums() {
        let columns = Geometry.bands(minimums: [0, 700, 0], rows: false, in: area)
        #expect(columns.map(\.width) == [250, 700, 250] && !overlaps(columns))
        let rows = Geometry.bands(minimums: [0, 0, 400], rows: true, in: area)
        #expect(rows.map(\.height) == [250, 250, 400] && !overlaps(rows))
        // Impossible: equal shares, still on the screen.
        #expect(Geometry.bands(minimums: [900, 900], rows: false, in: area).map(\.width) == [600, 600])
    }
}
