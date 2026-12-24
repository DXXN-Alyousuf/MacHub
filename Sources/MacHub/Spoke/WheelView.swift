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
    /// False for the instant before the wheel opens, so the tiles can spring out.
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

    /// Runs a tile for VoiceOver; clicks and drops are handled by the window itself.
    @ObservationIgnored var press: ((Int) -> Void)?

    var layout: WheelLayout {
        // The shelf arc is a drop target, so it only exists while files are being dragged. The shelf window itself
        // is Dropshelf-style (screen edge); this arc is just a shortcut to it from the wheel.
        WheelLayout(g: WheelGeometry(count: wheel.allWedges.count), shelfOn: ConfigStore.shared.shelfOn && dragging)
    }
}

/// Rounded tiles on one circle. Drawing, clicks and drops all use these positions.
struct WheelGeometry {
    let count: Int
    var scale = CGFloat(ConfigStore.shared.scale)

    var tile: CGFloat { 46 * scale }
    var corner: CGFloat { 14 * scale }
    /// From the middle of the wheel to the middle of a tile. Grows with the count, so neighbours never touch.
    var radius: CGFloat { max(78 * scale, count < 2 ? 0 : 57 * scale / (2 * sin(.pi / CGFloat(count)))) }
    var outer: CGFloat { radius + tile / 2 + 4 }
    /// The open middle, right up to the tiles.
    var hub: CGFloat { radius - tile / 2 - 6 * scale }

    /// The middle of tile `i`, from the middle of the wheel (y down). 0 is at the top, then clockwise.
    func position(_ i: Int) -> CGPoint {
        let a = 2 * CGFloat.pi * CGFloat(i) / CGFloat(max(count, 1))
        return CGPoint(x: radius * sin(a), y: -radius * cos(a))
    }

    /// The tile for a point relative to the middle (y up). Generous: anything between the middle and the outer edge
    /// picks the nearest tile, so drops don't fall into gaps.
    func index(dx: CGFloat, dy: CGFloat) -> Int? {
        let r = hypot(dx, dy)
        guard count > 0, r >= hub, r <= outer else { return nil }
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
    static let labelHeight: CGFloat = 24

    var ringInner: CGFloat { g.outer + 6 }
    var ringOuter: CGFloat { ringInner + 38 }
    /// Leaves room for the label that pops up beside a tile.
    var radius: CGFloat { shelfOn ? ringOuter + 4 : g.outer + Self.labelHeight + 8 }
    var center: CGPoint { CGPoint(x: radius, y: radius) }
    var shelfMid: CGFloat { (ringInner + ringOuter) / 2 }

    func region(dx: CGFloat, dy: CGFloat) -> Region {
        let r = hypot(dx, dy)
        if r < g.hub { return .hub }
        if r <= g.outer { return .wheel }
        guard shelfOn, r >= ringInner, r <= ringOuter else { return .none }
        return abs(atan2(Double(dx), Double(dy)) * 180 / .pi) <= shelfHalfSpan ? .shelf : .none
    }

    /// Where the label of tile `i` goes: above it in the top half and below it in the bottom half, never cut off at the
    /// sides. While the shelf arc is there, labels in the top half go below their tile instead.
    func labelPosition(_ i: Int, width: CGFloat) -> CGPoint {
        let p = g.position(i), up = p.y <= 1 && !shelfOn
        let limit = max(0, radius - width / 2 - 2)
        return CGPoint(x: min(max(p.x, -limit), limit), y: p.y + (up ? -1 : 1) * (g.tile * 0.54 + 4 + Self.labelHeight / 2))
    }
}

/// A band of the circle between two angles (degrees, 0 = right, clockwise).
struct ArcBand: Shape {
    let from: Double, to: Double
    let inner: CGFloat, outer: CGFloat

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        var p = Path()
        p.addArc(center: c, radius: outer, startAngle: .degrees(from), endAngle: .degrees(to), clockwise: false)
        p.addArc(center: c, radius: inner, startAngle: .degrees(to), endAngle: .degrees(from), clockwise: true)
        p.closeSubpath()
        return p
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
        let l = state.layout, all = state.wheel.allWedges
        ZStack {
            if l.shelfOn { ShelfArc(state: state, layout: l) }
            WheelHub(state: state).opacity(state.open ? 1 : 0)
            ForEach(Array(all.enumerated()), id: \.offset) { i, wedge in
                let p = l.g.position(i), out: CGFloat = state.open || reduceMotion ? 1 : 0.7
                WheelTile(wedge: wedge, hot: state.hovered == i, g: l.g)
                    .scaleEffect(out)
                    .opacity(state.open ? 1 : 0)
                    .offset(x: p.x * out, y: p.y * out)
                    .accessibilityAddTraits(state.press == nil ? [] : .isButton)
                    .accessibilityAction { state.press?(i) }
            }
            if let i = state.hovered, all.indices.contains(i) { label(all[i].display.title, i, l) }
        }
        .frame(width: l.radius * 2, height: l.radius * 2)
        .animation(reduceMotion ? nil : .spring(duration: 0.16, bounce: 0.3), value: state.hovered)
        .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.25), value: state.open)
    }

    private func label(_ title: String, _ i: Int, _ l: WheelLayout) -> some View {
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let key = i < 9 ? "⌥\(i + 1)" : ""
        let text = (title as NSString).size(withAttributes: [.font: font]).width + (key as NSString).size(withAttributes: [.font: font]).width
        let width = min(ceil(text) + (key.isEmpty ? 22 : 28), l.radius * 2 - 4)
        let p = l.labelPosition(i, width: width)
        return HStack(spacing: 6) {
            Text(title).foregroundStyle(.white)
            if !key.isEmpty { Text(key).foregroundStyle(.white.opacity(0.55)) }
        }
        .font(Font(font)).lineLimit(1)
        .padding(.horizontal, 10)
        .frame(width: width, height: WheelLayout.labelHeight)
        .plate(Capsule(), tint: Color(white: 0.1).opacity(0.92))
        .offset(x: p.x, y: p.y)
        .transition(.opacity)
        .id(i)      // a new label fades in, instead of one label sliding across the wheel
        .accessibilityHidden(true)
    }
}

/// One rounded tile: an icon, an app's own icon, or the name of a file format.
struct WheelTile: View {
    let wedge: Wedge
    let hot: Bool
    let g: WheelGeometry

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
                Image(nsImage: image).resizable().frame(width: g.tile * 0.7, height: g.tile * 0.7)
            } else if let name = shortName {
                Text(name).font(.system(size: g.tile * 0.27, weight: .bold, design: .rounded)).minimumScaleFactor(0.7).lineLimit(1)
                    .padding(.horizontal, 3)
            } else {
                Image(systemName: d.icon).font(.system(size: g.tile * 0.41, weight: .medium))
            }
        }
        .foregroundStyle(.white)
        .frame(width: g.tile, height: g.tile)
        .plate(RoundedRectangle(cornerRadius: g.corner, style: .continuous), tint: hot ? .accentColor : nil)
        .scaleEffect(hot ? 1.08 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(d.title)
    }
}

/// The open middle: the wheel's name, how many files, and a dot for every wheel you can switch to.
struct WheelHub: View {
    var state: WheelState

    var body: some View {
        let g = state.layout.g, count = state.names.count
        let next = state.overHub && count > 1 ? state.names[(state.currentIndex + 1) % count] : nil
        VStack(spacing: 4) {
            Text(next.map { "\($0) ›" } ?? state.wheel.name).font(.system(size: 11 * g.scale, weight: .semibold))
                .foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.7).multilineTextAlignment(.center)
            if state.fileCount > 0 {
                Text("\(state.fileCount) file\(state.fileCount == 1 ? "" : "s")")
                    .font(.system(size: 9 * g.scale)).foregroundStyle(.white.opacity(0.7))
            }
            if count > 9 {
                Text("\(state.currentIndex + 1) / \(count)").font(.system(size: 9 * g.scale)).foregroundStyle(.white.opacity(0.7))
            } else if count > 1 {
                HStack(spacing: 4) {
                    ForEach(0..<count, id: \.self) { i in
                        Circle().fill(.white.opacity(i == state.currentIndex ? 1 : 0.35)).frame(width: 4.5, height: 4.5)
                    }
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: 84 * g.scale)
        .fixedSize(horizontal: false, vertical: true)
        .plate(RoundedRectangle(cornerRadius: 13, style: .continuous))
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
