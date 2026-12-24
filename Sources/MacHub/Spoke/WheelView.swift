import SwiftUI
import Observation

@Observable
final class WheelState {
    var wheel = Wheel(name: "", trigger: [], wedges: [])
    var names: [String] = []
    var currentIndex = 0
    var fileCount = 0
    var shelfHot = false
    /// True while the wheel was opened by a file drag, so the shelf is a visible drop target even when empty.
    var dragging = false
    var hovered: Int? {
        didSet {
            if hovered != nil, hovered != oldValue, ConfigStore.shared.hapticsOn {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
        }
    }

    var layout: WheelLayout {
        // The shelf arc is a drop target, so it only exists while files are being dragged. The shelf window itself
        // is Dropshelf-style (screen edge); this arc is just a shortcut to it from the wheel.
        WheelLayout(g: WheelGeometry(ringCounts: wheel.rings.map(\.count)),
                    shelfOn: ConfigStore.shared.shelfOn && dragging,
                    pagerOn: names.count > 1)
    }
}

/// Concentric rings: ring 0 is the centre, later rings wrap around it.
struct WheelGeometry {
    let ringCounts: [Int]
    var scale: CGFloat { CGFloat(ConfigStore.shared.scale) }
    var hole: CGFloat { 30 * scale }
    var band: CGFloat { 48 * scale }
    /// A ring is a fixed-width band. Its inner radius grows with the wedge count so every wedge's arc
    /// fits its icon and label, which keeps wheels compact (no thick rings, no stacking).
    var edges: [(inner: CGFloat, outer: CGFloat)] {
        let minArc = 56 * scale
        let width = 52 * scale
        var r0 = hole
        var out: [(inner: CGFloat, outer: CGFloat)] = []
        for n in ringCounts {
            let needMid = CGFloat(n) * minArc / (2 * .pi)
            let inner = max(r0, needMid - width / 2)
            out.append((inner: inner, outer: inner + width))
            r0 = inner + width
        }
        return out
    }
    var centerRadius: CGFloat { edges.first?.inner ?? hole }
    var outer: CGFloat { edges.last?.outer ?? (hole + band) }

    func bounds(ring: Int) -> (inner: CGFloat, outer: CGFloat) { edges[ring] }
    func step(ring: Int) -> Double { 360.0 / Double(max(ringCounts[ring], 1)) }
    func offset(ring: Int) -> Int { ringCounts.prefix(ring).reduce(0, +) }

    /// Global wedge index at a point relative to the centre (y up). Generous: anything inside the
    /// outer edge (except the tiny centre) picks the nearest wedge, so drops don't fall into gaps.
    func index(dx: CGFloat, dy: CGFloat) -> Int? {
        let r = hypot(dx, dy)
        let e = edges
        guard !ringCounts.isEmpty, r >= centerRadius * 0.4, r <= outer + 4 else { return nil }
        let ring = e.firstIndex { r < $0.outer } ?? ringCounts.count - 1
        let n = ringCounts[ring]
        guard n > 0 else { return nil }
        var deg = atan2(Double(dx), Double(dy)) * 180 / .pi      // 0 = top, clockwise
        if deg < 0 { deg += 360 }
        let st = step(ring: ring)
        return offset(ring: ring) + Int((deg + st / 2) / st) % n
    }
}

/// The wheel sits in the middle. The shelf bends around its top, the wheel switcher around its bottom.
struct WheelLayout {
    enum Region { case wheel, shelf, pager, none }

    let g: WheelGeometry
    let shelfOn: Bool
    let pagerOn: Bool
    let gap: CGFloat = 6
    let band: CGFloat = 38
    let shelfHalfSpan = 66.0       // degrees either side of the top
    let pagerHalfSpan = 66.0       // degrees either side of the bottom

    var ringInner: CGFloat { g.outer + gap }
    var ringOuter: CGFloat { ringInner + ((shelfOn || pagerOn) ? band : 0) }
    var radius: CGFloat { ringOuter + 4 }
    var width: CGFloat { radius * 2 }
    var height: CGFloat { radius * 2 }
    var center: CGPoint { CGPoint(x: radius, y: radius) }
    var shelfMid: CGFloat { ringInner + band / 2 }

    func region(dx: CGFloat, dy: CGFloat) -> Region {
        let r = hypot(dx, dy)
        if r <= g.outer + 4 { return .wheel }
        guard r >= ringInner, r <= ringOuter else { return .none }
        let deg = abs(atan2(Double(dx), Double(dy)) * 180 / .pi)     // 0 = top, 180 = bottom
        if shelfOn, deg <= shelfHalfSpan { return .shelf }
        if pagerOn, deg >= 180 - pagerHalfSpan { return .pager }
        return .none
    }
}

struct SectorShape: Shape {
    let index: Int, count: Int
    let inner: CGFloat, outer: CGFloat

    func path(in rect: CGRect) -> Path {
        let step = 360.0 / Double(count)
        let mid = -90 + Double(index) * step
        let gap = count > 1 ? 1.2 : 0
        return arc(in: rect, from: mid - step / 2 + gap, to: mid + step / 2 - gap, inner: inner, outer: outer)
    }
}

/// A band of the circle between two angles (degrees, 0 = right, clockwise).
struct ArcBand: Shape {
    let from: Double, to: Double
    let inner: CGFloat, outer: CGFloat
    func path(in rect: CGRect) -> Path { arc(in: rect, from: from, to: to, inner: inner, outer: outer) }
}

private func arc(in rect: CGRect, from: Double, to: Double, inner: CGFloat, outer: CGFloat) -> Path {
    let c = CGPoint(x: rect.midX, y: rect.midY)
    var p = Path()
    p.addArc(center: c, radius: outer, startAngle: .degrees(from), endAngle: .degrees(to), clockwise: false)
    p.addArc(center: c, radius: inner, startAngle: .degrees(to), endAngle: .degrees(from), clockwise: true)
    p.closeSubpath()
    return p
}

extension View {
    /// Cheap, steady system material (plain `Material`, not Liquid Glass, so dozens of pieces never flicker).
    func plate<S: Shape>(_ shape: S, tint: Color? = nil) -> some View {
        self.background(shape.fill(.regularMaterial))
            .overlay(shape.fill((tint ?? .clear).opacity(0.55)))
            .overlay(shape.stroke(.white.opacity(0.14), lineWidth: 0.5))
    }

    /// System material everywhere; Liquid Glass on macOS 26+ (used for the single floating shelf panel).
    @ViewBuilder func surface<S: Shape>(_ shape: S, tint: Color? = nil) -> some View {
        if #available(macOS 26, *) {
            self.glassEffect(tint.map { Glass.regular.tint($0) } ?? Glass.regular, in: shape)
        } else {
            self.plate(shape, tint: tint)
        }
    }
}

struct WheelRoot: View {
    var state: WheelState
    var body: some View {
        let l = state.layout
        ZStack {
            if l.shelfOn { ShelfArc(state: state, layout: l) }
            if l.pagerOn { PagerArc(state: state, layout: l) }
            WheelView(state: state)
        }
        .frame(width: l.width, height: l.height)
    }
}

struct WheelView: View {
    var state: WheelState

    var body: some View {
        let rings = state.wheel.rings
        let g = WheelGeometry(ringCounts: rings.map(\.count))
        let canvas = (g.outer + 6) * 2
        ZStack {
            // Orbs-style: one soft ring track, round bubbles on it, a hub in the middle.
            Color.clear.frame(width: canvas, height: canvas)
                .plate(ArcBand(from: -90, to: 269.99, inner: g.centerRadius, outer: g.outer))
            ForEach(Array(rings.enumerated()), id: \.offset) { r, wedges in
                let b = g.bounds(ring: r)
                let base = g.offset(ring: r)
                let n = wedges.count
                let mid = (b.inner + b.outer) / 2
                let dia = max(30, min(b.outer - b.inner - 4, 2 * .pi * mid / CGFloat(max(n, 1)) - 5))
                ForEach(Array(wedges.enumerated()), id: \.offset) { i, w in
                    let d = w.display
                    let hot = state.hovered == base + i
                    let a = (-90 + Double(i) * g.step(ring: r)) * .pi / 180
                    ZStack {
                        Circle().fill(hot ? AnyShapeStyle(d.color) : AnyShapeStyle(.thinMaterial))
                        Circle().strokeBorder(.white.opacity(hot ? 0.55 : 0.16), lineWidth: 0.7)
                        VStack(spacing: 1) {
                            if let img = d.image {
                                Image(nsImage: img).resizable().frame(width: 22, height: 22)
                            } else {
                                Image(systemName: d.icon).font(.system(size: 15, weight: .medium))
                                    .symbolRenderingMode(.hierarchical)
                            }
                            if dia >= 44 {
                                Text(d.title).font(.system(size: 8.5, weight: .medium)).lineLimit(1).minimumScaleFactor(0.5)
                                    .frame(width: dia - 14)
                            }
                        }
                        .foregroundStyle(hot ? Color.white : Color.primary)
                    }
                    .frame(width: dia, height: dia)
                    .overlay(alignment: .topTrailing) {
                        if base + i < 9 {
                            Text("\(base + i + 1)")
                                .font(.system(size: 7.5, weight: .bold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.9))
                                .frame(width: 12, height: 12)
                                .background(Circle().fill(.black.opacity(0.4)))
                                .offset(x: 1, y: -1)
                        }
                    }
                    .scaleEffect(hot ? 1.12 : 1)
                    .shadow(color: hot ? d.color.opacity(0.55) : .clear, radius: 7)
                    .animation(.easeOut(duration: 0.1), value: hot)
                    .offset(x: mid * cos(a), y: mid * sin(a))
                }
            }
            // Hub: what you are pointing at, else the wheel's name, and which wheel of how many.
            ZStack {
                Circle().fill(.thinMaterial).frame(width: g.centerRadius * 2 - 8, height: g.centerRadius * 2 - 8)
                Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.7)
                    .frame(width: g.centerRadius * 2 - 8, height: g.centerRadius * 2 - 8)
                VStack(spacing: 2) {
                    let all = state.wheel.allWedges
                    let hovered = state.hovered.flatMap { all.indices.contains($0) ? all[$0].display.title : nil }
                    Text(hovered ?? state.wheel.name).font(.system(size: 10, weight: .semibold)).lineLimit(2)
                        .minimumScaleFactor(0.6).multilineTextAlignment(.center)
                    if state.fileCount > 0 {
                        Text("\(state.fileCount) file\(state.fileCount == 1 ? "" : "s")")
                            .font(.system(size: 8.5)).foregroundStyle(.secondary)
                    } else if state.names.count > 1 {
                        Text("\u{2039}  \(state.currentIndex + 1) / \(state.names.count)  \u{203A}")
                            .font(.system(size: 8.5)).foregroundStyle(.secondary)
                    }
                }
                .frame(width: g.centerRadius * 1.5)
            }
        }
        .frame(width: canvas, height: canvas)
    }
}

/// The wheel switcher: each name is written along the bottom curve, letter by letter, following the circle.
/// Click it (or press ⌘1…, or tap the trigger) to switch.
struct PagerArc: View {
    var state: WheelState
    let layout: WheelLayout

    private static func charWidth(_ c: Character, size: CGFloat) -> CGFloat {
        (String(c) as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold)]).width
    }

    var body: some View {
        let l = layout
        let canvas = l.radius * 2
        let rp = l.shelfMid
        let labels = state.names.enumerated().map { "⌘\($0.offset + 1) \($0.element)" }
        let pad: CGFloat = 9, gap: CGFloat = 6
        // Natural widths at 10 pt, shrunk uniformly if the labels would not fit the arc.
        let natural = labels.map { $0.reduce(CGFloat(0)) { $0 + Self.charWidth($1, size: 10) } + pad * 2 }
        let naturalTotal = natural.reduce(0, +) + gap * CGFloat(max(labels.count - 1, 0))
        let arcLength = rp * CGFloat(2 * l.pagerHalfSpan * .pi / 180) - 8
        let f = min(1, arcLength / max(naturalTotal, 1))
        let size = 10 * f
        let widths = natural.map { $0 * f }
        let total = naturalTotal * f
        // SwiftUI degrees at arc length s from the bottom centre; left → right = decreasing angle.
        let theta: (CGFloat) -> Double = { 90 - Double($0 / rp) * 180 / .pi }
        ZStack {
            Color.clear.frame(width: canvas, height: canvas)
                .plate(ArcBand(from: 90 - l.pagerHalfSpan, to: 90 + l.pagerHalfSpan, inner: l.ringInner, outer: l.ringOuter))
            ForEach(Array(labels.enumerated()), id: \.offset) { i, label in
                let start = -total / 2 + widths.prefix(i).reduce(0, +) + gap * f * CGFloat(i)
                let on = i == state.currentIndex
                if on {
                    Color.clear.frame(width: canvas, height: canvas)
                        .background(ArcBand(from: theta(start + widths[i]), to: theta(start),
                                            inner: l.ringInner + 4, outer: l.ringOuter - 4).fill(Color.accentColor))
                }
                let chars = Array(label)
                let cw = chars.map { Self.charWidth($0, size: size) }
                ForEach(Array(chars.enumerated()), id: \.offset) { k, ch in
                    let s = start + pad * f + cw.prefix(k).reduce(0, +) + cw[k] / 2
                    let th = theta(s)
                    let a = th * .pi / 180
                    Text(String(ch))
                        .font(.system(size: size, weight: .semibold))
                        .foregroundStyle(on ? Color.white : Color.secondary)
                        .rotationEffect(.degrees(th - 90))
                        .offset(x: rp * cos(a), y: rp * sin(a))
                }
            }
        }
        .frame(width: canvas, height: canvas)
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
