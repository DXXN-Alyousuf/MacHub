import Foundation
import Testing
@testable import MacHub

@Test func everyTileIsWhereAClickFindsIt() {
    for count in 1...30 {
        for scale in [0.8, 1, 1.5] {
            let g = WheelGeometry(count: count, scale: scale)
            for i in 0..<count {
                let p = g.position(i), half = g.tile / 2 - 1
                #expect(g.index(dx: p.x, dy: -p.y) == i)
                // Its four edges too, not only the middle.
                for (x, y) in [(half, 0), (-half, 0), (0, half), (0, -half)] { #expect(g.index(dx: p.x + x, dy: -p.y + y) == i) }
                // Round corners: two tiles are clear of each other at this distance in any direction.
                if count > 1 {
                    let q = g.position((i + 1) % count)
                    #expect(hypot(p.x - q.x, p.y - q.y) > 2 * (g.tile * 0.7072 - g.corner * 0.4142))
                }
            }
            #expect(g.index(dx: 0, dy: 0) == nil)
            #expect(g.index(dx: 0, dy: g.radius - g.tile / 2 - 7 * scale) == nil)      // empty space is the middle, not the nearest tile
            #expect(g.index(dx: g.outer + 5, dy: 0) == nil)
        }
    }
}

@Test func labelsAndShelfStayInsideTheWindow() {
    for count in [1, 6, 8, 12, 26] {
        for shelf in [false, true] {
            let l = WheelLayout(g: WheelGeometry(count: count, scale: 1), shelfOn: shelf)
            for i in 0..<count {
                let p = l.labelPosition(i, width: 140)
                #expect(abs(p.x) + 70 <= l.radius && abs(p.y) + WheelLayout.labelHeight / 2 <= l.radius)
            }
            #expect(l.region(dx: 0, dy: l.shelfMid) == (shelf ? .shelf : .none))
            #expect(l.region(dx: 0, dy: -l.shelfMid) == .none)
            #expect(l.region(dx: 0, dy: 0) == .hub)
        }
    }
}
