import SwiftUI
import Testing
@testable import MacHub

@Test func everySliceIsWhereAClickFindsIt() {
    for count in 1...40 {
        for scale in [0.8, 1, 1.5] {
            let g = WheelGeometry(count: count, scale: scale), box = CGRect(x: -500, y: -500, width: 1000, height: 1000)
            for i in 0..<count {
                let slice = g.slice(i).path(in: box), icon = g.point(i, g.radius), half = 14 * scale
                #expect(slice.contains(icon))
                for (x, y) in [(half, 0), (-half, 0), (0, half), (0, -half)] { #expect(slice.contains(CGPoint(x: icon.x + x, y: icon.y + y))) }
                // Whatever is drawn as this slice, from the tip to the rim, also runs this slice.
                // A bit off the rim: a line that only touches the shape there is neither in nor out.
                for x in stride(from: -g.rim + 0.37, through: g.rim, by: 9) {
                    for y in stride(from: -g.rim + 0.37, through: g.rim, by: 9) where slice.contains(CGPoint(x: x, y: y)) {
                        let hit = g.index(dx: x, dy: -y)
                        #expect(hit == i || hit == nil && abs(hypot(x, y) - g.inner) < 1,      // SwiftUI rounds curves by up to half a point
                                "\(count) slices at \(scale): \(x), \(y) is \(hypot(x, y)) from the middle, the edge is \(g.inner), slice \(i), hit \(String(describing: hit))")
                    }
                }
            }
            #expect(g.index(dx: 0, dy: 0) == nil && g.index(dx: 0, dy: g.inner - 1) == nil)      // the middle is no slice
            #expect(g.index(dx: g.outer + 1, dy: 0) == nil)
            #expect((g.pull == 0) == (count == 1))      // a whole ring would slide over the middle
        }
    }
}

@Test func theMiddleAndTheShelfAreNoSlices() {
    for count in [1, 6, 8, 12, 26] {
        for shelf in [false, true] {
            let l = WheelLayout(g: WheelGeometry(count: count, scale: 1), shelfOn: shelf)
            #expect(l.region(dx: 0, dy: l.shelfMid) == (shelf ? .shelf : .none))
            #expect(l.region(dx: 0, dy: -l.shelfMid) == .none)
            #expect(l.region(dx: 0, dy: 0) == .hub)
            #expect(l.region(dx: 0, dy: l.g.rim) == .wheel)
        }
    }
}

@MainActor @Test func theShortcutAndTheMenuCloseTheToolsWheelAgain() {
    _ = NSApplication.shared
    let app = AppDelegate()
    for press in [app.showFromHotKey, app.showTools] {
        app.wheel.show(wheels: Config.toolWheels, urls: [], at: NSPoint(x: 400, y: 400), mode: .click)
        #expect(app.wheel.isVisible)
        press()
        #expect(!app.wheel.isVisible)
    }
}
