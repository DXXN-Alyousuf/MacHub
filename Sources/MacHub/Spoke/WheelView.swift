import SwiftUI
import Observation

@Observable
final class WheelState {
    var wheel = Wheel(name: "", trigger: [], wedges: [])
    var names: [String] = []
    var currentIndex = 0
    var fileCount = 0
    var shelfHot = false
    /// The pointer is on the middle, where a click goes to the next wheel.
    var overHub = false
    /// False for the instant before the wheel opens, so the pie can spring out.
    var open = true
    /// True while the wheel was opened by a file drag, so the shelf is a visible drop target even when empty.
    var dragging = false
    var hovered: Int? {
        didSet {
            if hovered != nil, hovered != oldValue, ConfigStore.shared.hapticsOn {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
        }
    }

    /// Runs a slice for VoiceOver; clicks and drops are handled by the window itself.
    @ObservationIgnored var press: ((Int) -> Void)?

    var layout: WheelLayout {
        // The shelf arc is a drop target, so it only exists while files are being dragged. The shelf window itself
        // is Dropshelf-style (screen edge); this arc is just a shortcut to it from the wheel.
        WheelLayout(g: WheelGeometry(count: wheel.allWedges.count), shelfOn: ConfigStore.shared.shelfOn && dragging)
    }
}

/// A pie: slices around a small round middle. Drawing, clicks and drops all use these sizes.
struct WheelGeometry {
    let count: Int
    var scale = CGFloat(ConfigStore.shared.scale)

    /// Where the slices begin; the middle is inside it. Grows a little with the count, so the tips keep some width.
    var inner: CGFloat { max(42, CGFloat(count) * 1.9) * scale }
    /// From the middle of the wheel to a slice's icon. Grows with the count, so every slice is wide enough for its icon.
    var radius: CGFloat { max(82, CGFloat(count) * 40 / (2 * .pi)) * scale }
    var rim: CGFloat { radius + 27 * scale }
    /// How far the slice under the pointer slides out. A single action is a whole ring and stays where it is.
    var pull: CGFloat { count > 1 ? 7 * scale : 0 }
    var outer: CGFloat { rim + pull }

    /// The point at distance `r` in the direction of slice `i` (y down). 0 is at the top, then clockwise.
    func point(_ i: Int, _ r: CGFloat) -> CGPoint {
        let a = 2 * CGFloat.pi * CGFloat(i) / CGFloat(max(count, 1))
        return CGPoint(x: r * sin(a), y: -r * cos(a))
    }

    func slice(_ i: Int) -> ArcBand {
        let step = 360 / Double(max(count, 1)), mid = -90 + Double(i) * step
        return ArcBand(from: mid - step / 2, to: mid + step / 2, inner: inner, outer: rim, gap: 2.5 * scale, corner: 4 * scale)
    }

    /// The slice for a point relative to the middle (y up).
    func index(dx: CGFloat, dy: CGFloat) -> Int? {
        let r = hypot(dx, dy)
        guard count > 0, r >= inner, r <= outer else { return nil }
        let turns = atan2(dx, dy) / (2 * .pi)      // 0 = top, clockwise
        return Int(((turns + 1) * CGFloat(count)).rounded()) % count
    }
}

/// The wheel sits in the middle. The shelf bends around its top while files are dragged.
struct WheelLayout {
    enum Region { case wheel, hub, shelf, none }

    let g: WheelGeometry
    let shelfOn: Bool
    let shelfHalfSpan = 66.0       // degrees either side of the top

    var ringInner: CGFloat { g.outer + 6 }
    var ringOuter: CGFloat { ringInner + 38 }
    var radius: CGFloat { (shelfOn ? ringOuter : g.outer) + 8 }      // room for the shadow
    var center: CGPoint { CGPoint(x: radius, y: radius) }
    var shelfMid: CGFloat { (ringInner + ringOuter) / 2 }

    func region(dx: CGFloat, dy: CGFloat) -> Region {
        let r = hypot(dx, dy)
        if r < g.inner { return .hub }
        if r <= g.outer { return .wheel }
        guard shelfOn, r >= ringInner, r <= ringOuter else { return .none }
        return abs(atan2(Double(dx), Double(dy)) * 180 / .pi) <= shelfHalfSpan ? .shelf : .none
    }
}

/// A band of the circle between two angles (degrees, 0 = right, clockwise).
struct ArcBand: Shape {
    let from: Double, to: Double
    let inner: CGFloat, outer: CGFloat
    /// The width of the cut between two neighbours, the same from the tip to the rim.
    var gap: CGFloat = 0
    var corner: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        var p = Path()
        if to - from >= 360 {      // a wheel with one action: a ring without a cut
            p.addArc(center: c, radius: outer, startAngle: .zero, endAngle: .degrees(360), clockwise: false)
            p.closeSubpath()
            p.move(to: CGPoint(x: c.x + inner, y: c.y))
            p.addArc(center: c, radius: inner, startAngle: .degrees(360), endAngle: .zero, clockwise: true)
            p.closeSubpath()
            return p
        }
        func cut(_ r: CGFloat) -> Double { asin(Double((gap / 2 + corner) / r)) * 180 / .pi }
        let i = inner + corner, o = outer - corner
        p.addArc(center: c, radius: o, startAngle: .degrees(from + cut(o)), endAngle: .degrees(to - cut(o)), clockwise: false)
        p.addArc(center: c, radius: i, startAngle: .degrees(to - cut(i)), endAngle: .degrees(from + cut(i)), clockwise: true)
        p.closeSubpath()
        // Drawn smaller, then grown by a round pen: that rounds the corners.
        return corner == 0 ? p : p.union(p.strokedPath(StrokeStyle(lineWidth: corner * 2, lineJoin: .round)))
    }
}

extension View {
    /// Dark glass: the system material (plain `Material`, not Liquid Glass, so dozens of pieces never flicker),
    /// darkened so white icons read on any wallpaper.
    func plate<S: Shape>(_ shape: S, tint: Color? = nil) -> some View {
        self.background {
            shape.fill(.ultraThinMaterial)
                .overlay(shape.fill(tint ?? Color.black.opacity(0.42)))
                .overlay(shape.stroke(.white.opacity(tint == nil ? 0.16 : 0.4), lineWidth: 0.75))
                .shadow(color: .black.opacity(0.28), radius: 5, y: 2)
        }
    }
}

struct WheelRoot: View {
    var state: WheelState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let l = state.layout, g = l.g, all = state.wheel.allWedges
        ZStack {
            if l.shelfOn { ShelfArc(state: state, layout: l) }
            ZStack {
                // One sheet of glass under everything. It shows in the cuts and as a thin crust.
                Circle().fill(.ultraThinMaterial).overlay(Circle().stroke(.white.opacity(0.16), lineWidth: 0.75))
                    .frame(width: g.rim * 2 + 7 * g.scale, height: g.rim * 2 + 7 * g.scale)
                    .shadow(color: .black.opacity(0.28), radius: 5, y: 2)
                ForEach(Array(all.enumerated()), id: \.offset) { i, wedge in
                    let hot = state.hovered == i, icon = g.point(i, g.radius), out = g.point(i, hot ? g.pull : 0)
                    ZStack {
                        g.slice(i).fill(hot ? Color.accentColor : .black.opacity(0.5))
                            .overlay(g.slice(i).stroke(.white.opacity(hot ? 0.4 : 0.1), lineWidth: 0.75))
                        WheelIcon(wedge: wedge, size: 46 * g.scale)
                            .accessibilityAddTraits(state.press == nil ? [] : .isButton)
                            .accessibilityAction { state.press?(i) }
                            .offset(x: icon.x, y: icon.y)
                    }
                    .offset(x: out.x, y: out.y)
                }
                WheelHub(state: state)
            }
            .scaleEffect(state.open || reduceMotion ? 1 : 0.7)
            .opacity(state.open ? 1 : 0)
        }
        .frame(width: l.radius * 2, height: l.radius * 2)
        .animation(reduceMotion ? nil : .spring(duration: 0.16, bounce: 0.3), value: state.hovered)
        .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.25), value: state.open)
    }
}

/// What is on a slice: an icon, an app's own icon, or the name of a file format.
struct WheelIcon: View {
    let wedge: Wedge
    let size: CGFloat

    /// PNG, JPEG and HEIC, or two timers, would all have the same picture.
    private var shortName: String? {
        guard wedge.icon == nil else { return nil }
        if wedge.type == "builtin", wedge.params?["name"] == "timer" { return "\(wedge.params?["minutes"] ?? "5")m" }
        return wedge.type == "format" && wedge.display.title.count <= 5 ? wedge.display.title : nil
    }

    var body: some View {
        let d = wedge.display
        ZStack {
            if let image = d.image {
                Image(nsImage: image).resizable().frame(width: size * 0.7, height: size * 0.7)
            } else if let name = shortName {
                Text(name).font(.system(size: size * 0.27, weight: .bold, design: .rounded)).minimumScaleFactor(0.7).lineLimit(1)
            } else {
                Image(systemName: d.icon).font(.system(size: size * 0.41, weight: .medium))
            }
        }
        .foregroundStyle(.white)
        .frame(width: size * 0.8, height: size * 0.8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(d.title)
    }
}

/// The middle: the action you point at, else the wheel's name, how many files, and a dot for every wheel you can switch to.
struct WheelHub: View {
    var state: WheelState

    var body: some View {
        let g = state.layout.g, count = state.names.count, all = state.wheel.allWedges
        let hot = state.hovered.flatMap { all.indices.contains($0) ? $0 : nil }
        let next = state.overHub && count > 1 ? "\(state.names[(state.currentIndex + 1) % count]) ›" : nil
        let small = Font.system(size: 9 * g.scale)
        VStack(spacing: 3 * g.scale) {
            Text(hot.map { all[$0].display.title } ?? next ?? state.wheel.name).font(.system(size: 11 * g.scale, weight: .semibold))
                .lineLimit(hot == nil ? 2 : 3).minimumScaleFactor(0.6).multilineTextAlignment(.center)
            if let hot {
                if hot < 9 { Text("⌥\(hot + 1)").font(small).opacity(0.7) }
            } else {
                if state.fileCount > 0 { Text("\(state.fileCount) file\(state.fileCount == 1 ? "" : "s")").font(small).opacity(0.7) }
                if count > 9 {
                    Text("\(state.currentIndex + 1) / \(count)").font(small).opacity(0.7)
                } else if count > 1 {
                    HStack(spacing: 3 * g.scale) {
                        ForEach(0..<count, id: \.self) { i in
                            Circle().fill(.white.opacity(i == state.currentIndex ? 1 : 0.35)).frame(width: 4 * g.scale, height: 4 * g.scale)
                        }
                    }
                }
            }
        }
        .foregroundStyle(.white)
        .frame(width: 62 * g.scale)
        .frame(width: (g.inner - 3 * g.scale) * 2, height: (g.inner - 3 * g.scale) * 2)
        .background(Circle().fill(.black.opacity(0.5)).overlay(Circle().stroke(.white.opacity(0.1), lineWidth: 0.75)))
    }
}

/// The shelf shortcut: an arc along the top of the wheel that exists while files are being dragged. Drop on it and the
/// files go to the shelf window (which opens), the same as dragging to the screen edge.
struct ShelfArc: View {
    var state: WheelState
    let layout: WheelLayout
    var shelf = ShelfStore.shared

    var body: some View {
        let l = layout
        let canvas = l.radius * 2
        ZStack {
            Color.clear.frame(width: canvas, height: canvas)
                .plate(ArcBand(from: -90 - l.shelfHalfSpan, to: -90 + l.shelfHalfSpan, inner: l.ringInner, outer: l.ringOuter),
                       tint: state.shelfHot ? .accentColor : nil)
            HStack(spacing: 5) {
                Image(systemName: "tray.and.arrow.down.fill")
                Text(shelf.items.isEmpty ? "Shelf" : "Shelf · \(shelf.items.count)")
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(state.shelfHot ? Color.white : Color.secondary)
            .offset(y: -l.shelfMid)
        }
        .frame(width: canvas, height: canvas)
    }
}
