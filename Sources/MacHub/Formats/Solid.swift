import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// A drawing as a plate with straight sides, for 3D printing. It starts from the drawn picture and not from the paths in the file: there, shapes lie on top of
/// each other and lines have no width, and a printer needs one closed surface.
enum Solid {
    typealias Point = SIMD2<Double>
    /// The first line goes around the solid, with it on the left. The others are its holes.
    typealias Part = [[Point]]

    /// `ink` is how much is drawn at each pixel, row by row from the top; what is above `level` is solid. `level` must lie between two numbers, so that no pixel is on the edge.
    /// `scale` gets the width and height in pixels and says how many millimetres one is. nil: there are too many details.
    static func mesh(ink: [UInt8], width: Int, height: Int, level: Double, thickness: Double, scale: (Point) -> Double) throws -> Mesh? {
        guard let parts = try outlines(ink, width, height, level) else { return nil }
        guard !parts.isEmpty else { throw Converter.Failure(message: "There is nothing in this drawing that could become solid") }
        var low = Point(repeating: .infinity), high = -low
        for p in parts { for q in p[0] { low = pointwiseMin(low, q); high = pointwiseMax(high, q) } }
        let mm = scale(high - low)
        var m = Mesh()
        for part in parts {
            try Task.checkCancellation()
            let (lines, faces) = try Ears.cut(part), points = lines.joined().map { ($0 - low) * mm }
            let base = Int32(m.points.count), n = Int32(points.count)
            for z in [0, Float(thickness)] { m.points += points.map { SIMD3(Float($0.x), Float($0.y), z) } }
            for f in faces { m.triangles += [f &+ (base + n), SIMD3(f.z, f.y, f.x) &+ base] }
            var start = base
            for line in lines {
                let count = Int32(line.count)
                for k in 0..<count {
                    let i = start + k, j = start + (k + 1) % count
                    m.triangles += [SIMD3(i, j, j + n), SIMD3(i, j + n, i + n)]
                }
                start += count
            }
        }
        return m
    }

    // MARK: The picture

    /// What is drawn in a picture (red, green, blue and opacity for each pixel), and the level for it. If nothing is see-through, that is all that has another colour than the border.
    static func ink(_ rgba: [UInt8], _ w: Int, _ h: Int) -> (ink: [UInt8], level: Double) {
        guard w > 0, h > 0, rgba.count >= w * h * 4 else { return ([], 0.5) }
        var ink = [UInt8](repeating: 0, count: w * h), colours: [SIMD3<UInt8>: Int] = [:], full = w > 8 && h > 8
        rgba.withUnsafeBufferPointer { rgba in
            func colour(_ x: Int, _ y: Int) -> SIMD3<UInt8> { let i = (y * w + x) * 4; return SIMD3(rgba[i], rgba[i + 1], rgba[i + 2]) }
            for i in 0..<w * h { ink[i] = rgba[i * 4 + 3] }
            // Not the two outermost pixels: there, the size may have been rounded.
            if full { full = (2..<h - 2).allSatisfy { y in (2..<w - 2).allSatisfy { ink[y * w + $0] > 250 } } }
            guard full else { return }
            for x in 2..<w - 2 { colours[colour(x, 2), default: 0] += 1; colours[colour(x, h - 3), default: 0] += 1 }
            for y in 2..<h - 2 { colours[colour(2, y), default: 0] += 1; colours[colour(w - 3, y), default: 0] += 1 }
            let back = colours.max { $0.value < $1.value }!.key
            var other = [UInt8](repeating: 0, count: w * h), most: UInt8 = 0
            for y in 0..<h {
                for x in 0..<w where ink[y * w + x] > 250 {
                    let c = colour(x, y), d = pointwiseMax(c, back) &- pointwiseMin(c, back), v = max(d.x, d.y, d.z)
                    other[y * w + x] = v
                    most = max(most, v)
                }
            }
            if most > 25 { ink = other } else { full = false }      // of one colour all over: a plate
        }
        // Half of the faintest shape. A shadow is none: it has no even part.
        var even = [Int](repeating: 0, count: 257)
        ink.withUnsafeBufferPointer { ink in
            for y in 0..<h - 1 { for x in 0..<w - 1 { let i = y * w + x; if ink[i] == ink[i + 1], ink[i] == ink[i + w] { even[Int(ink[i])] += 1 } } }
        }
        func isShape(_ v: Int) -> Bool {
            let beside = even[v - 1] + even[v + 1]
            return even[v] > w * h / 5000 && (full || even[v] > 4 * beside)
        }
        let faintest = (13...255).first(where: isShape) ?? Int(ink.max() ?? 0)
        return (ink, Double(faintest / 2) + 0.5)
    }

    /// Width and height in millimetres, as an SVG file says them. 0: not in a unit of length.
    static func size(svg: Data) -> Point {
        final class Root: NSObject, XMLParserDelegate {
            var size = Point(0, 0)
            func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String]) {
                func mm(_ s: String?) -> Double {
                    let s = (s ?? "").trimmingCharacters(in: .whitespaces).lowercased()
                    guard let unit = ["mm": 1, "cm": 10, "q": 0.25, "in": 25.4, "pt": 25.4 / 72, "pc": 25.4 / 6].first(where: { s.hasSuffix($0.key) }),
                          let v = Double(s.dropLast(unit.key.count).trimmingCharacters(in: .whitespaces)), v.isFinite, v > 0 else { return 0 }
                    return v * unit.value
                }
                size = Point(mm(a["width"]), mm(a["height"]))
                p.abortParsing()
            }
        }
        let root = Root(), parser = XMLParser(data: svg)
        parser.delegate = root
        _ = parser.parse()
        return root.size
    }

    // MARK: Outlines

    static func outlines(_ ink: [UInt8], _ w: Int, _ h: Int, _ level: Double) throws -> [Part]? {
        guard w > 0, h > 0, ink.count >= w * h else { return [] }
        let edge = UInt8(min(max(level.rounded(.up), 1), 255))      // the first number that is solid
        // The solid pixels of each row in pieces, and which pieces hang together.
        var pieces: [(from: Int, to: Int)] = [], rows = [0], group: [Int] = []
        func root(_ i: Int) -> Int { var i = i; while group[i] != i { group[i] = group[group[i]]; i = group[i] }; return i }
        ink.withUnsafeBufferPointer { ink in
            for y in 0..<h {
                var x = 0, above = y > 0 ? rows[y - 1] : 0
                let aboveEnd = rows[y], row = y * w
                while x < w {
                    if ink[row + x] < edge { x += 1; continue }
                    let from = x
                    while x < w, ink[row + x] >= edge { x += 1 }
                    let me = pieces.count
                    pieces.append((from, x)); group.append(me)
                    while above < aboveEnd, pieces[above].to <= from { above += 1 }
                    var k = above
                    while k < aboveEnd, pieces[k].from < x { group[root(me)] = root(k); k += 1 }
                }
                rows.append(pieces.count)
            }
        }
        var parts: [Int: Part] = [:], total = 0, seen = Set<Int>(), raw = 0
        for y in 0..<h {
            try Task.checkCancellation()
            // Every outline goes down past the left end of a piece somewhere.
            for p in rows[y]..<rows[y + 1] where !seen.contains(p) {
                var line: [Point] = []
                ink.withUnsafeBufferPointer { ink in
                    func value(_ x: Int, _ y: Int) -> UInt8 { x >= 0 && y >= 0 && x < w && y < h ? ink[y * w + x] : 0 }
                    // Along the edge, with the last solid pixel (x, y) on the left and the empty one beside it, at (x + ax, y + ay), on the right.
                    var x = pieces[p].from, y = y, ax = -1, ay = 0, piece = p
                    let start = (x, y)
                    repeat {
                        if ax == -1 {
                            if (x, y) != start || line.isEmpty {
                                var (lo, hi) = (rows[y], rows[y + 1])
                                while hi - lo > 1 { let mid = (lo + hi) / 2; if pieces[mid].from <= x { lo = mid } else { hi = mid } }
                                piece = lo
                            }
                            seen.insert(piece)
                        }
                        let solid = Double(value(x, y)), empty = Double(value(x + ax, y + ay)), part = (solid - level) / (solid - empty)
                        line.append(Point(Double(x) + Double(ax) * part, Double(h - y) - Double(ay) * part))
                        let dx = ay, dy = -ax      // forward
                        if value(x + dx, y + dy) < edge { (ax, ay) = (dx, dy) }      // around this pixel, also where another one touches it with a corner
                        else if value(x + dx + ax, y + dy + ay) < edge { (x, y) = (x + dx, y + dy) }
                        else { (x, y, ax, ay) = (x + dx + ax, y + dy + ay, -dx, -dy) }
                    } while !((x, y) == start && ax == -1 && ay == 0)
                }
                raw += line.count
                guard raw < 8_000_000 else { return nil }
                line = try simpler(line)
                guard line.count >= 3, abs(area(line)) > 2 else { continue }      // specks
                total += line.count
                guard total <= 400_000 else { return nil }
                if area(line) > 0 { parts[root(p), default: []].insert(line, at: 0) } else { parts[root(p), default: []].append(line) }
            }
        }
        let whole = parts.values.filter { area($0[0]) > 0 }      // not the holes of a speck
        guard whole.allSatisfy({ $0.count * $0.reduce(0) { $0 + $1.count } < 3_000_000_000 }) else { return nil }
        return whole.sorted { $0[0][0].x < $1[0][0].x }
    }

    static func area(_ p: [Point]) -> Double {
        var sum = 0.0, last = p[p.count - 1]
        for q in p { sum += last.x * q.y - q.x * last.y; last = q }
        return sum / 2
    }

    /// Without the points that lie on the line between their neighbours, give or take a fifth of a pixel.
    static func simpler(_ all: [Point]) throws -> [Point] {
        // First those exactly on it, which is most of them along a straight edge.
        let p = all.indices.filter { all[$0] - all[$0 == 0 ? all.count - 1 : $0 - 1] != all[$0 + 1 == all.count ? 0 : $0 + 1] - all[$0] }.map { all[$0] }
        guard p.count > 3 else { return p }
        func far(_ a: Point) -> Int { p.indices.max { let (u, v) = (p[$0] - a, p[$1] - a); return u.x * u.x + u.y * u.y < v.x * v.x + v.y * v.y }! }
        let one = far(p[0]), two = far(p[one])
        guard one != two else { return [] }
        let (a, b) = (min(one, two), max(one, two)), n = p.count
        var keep = Array(repeating: false, count: n), work = [(a, b), (b, a + n)]
        keep[a] = true; keep[b] = true
        while let (from, to) = work.popLast() {
            guard to - from > 1 else { continue }
            if to - from > 10_000 { try Task.checkCancellation() }
            let u = p[from % n], v = p[to % n] - u, length = v.x * v.x + v.y * v.y
            var worst = 0.04, at = -1
            for i in from + 1..<to {
                let q = p[i % n] - u, t = length > 0 ? min(max((q.x * v.x + q.y * v.y) / length, 0), 1) : 0, d = q - v * t, off = d.x * d.x + d.y * d.y
                if off > worst { worst = off; at = i }
            }
            if at >= 0 { keep[at % n] = true; work += [(from, at), (at, to)] }
        }
        return p.indices.filter { keep[$0] }.map { p[$0] }
    }
}

/// Cuts a flat shape with holes into triangles, one corner after the other. Each piece of the outline ends up in exactly one triangle, so the solid is closed.
private struct Ears {
    private var at: [Solid.Point] = []
    // The corners that are left, as a ring. A bridge to a hole has its two ends in it twice.
    private var point: [Int32] = [], next: [Int32] = [], back: [Int32] = [], gone: [Bool] = []

    static func cut(_ part: Solid.Part) throws -> (lines: Solid.Part, faces: [SIMD3<Int32>]) {
        var e = Ears()
        var ring = e.add(part[0]), lines = [part[0]]
        // From left to right, so that a bridge to the left always meets the outline, or a hole that already belongs to it.
        func left(_ line: [Solid.Point]) -> Int { line.indices.min { (line[$0].x, line[$0].y) < (line[$1].x, line[$1].y) }! }
        for (hole, i) in part.dropFirst().map({ ($0, left($0)) }).sorted(by: { ($0.0[$0.1].x, $0.0[$0.1].y) < ($1.0[$1.1].x, $1.0[$1.1].y) }) {
            try Task.checkCancellation()
            guard let to = e.bridge(from: hole[i], ring) else { continue }      // can only be a tiny one, on the edge: it is filled
            let first = e.add(hole)
            e.join(to, first + Int32(i))
            lines.append(hole)
            ring = to
        }
        return (lines, try e.clip(ring))
    }

    private mutating func add(_ line: [Solid.Point]) -> Int32 {
        let first = Int32(point.count), n = Int32(line.count), known = Int32(at.count)
        at += line
        for i in 0..<n { point.append(known + i); next.append(first + (i + 1) % n); back.append(first + (i + n - 1) % n) }
        return first
    }

    private subscript(_ i: Int32) -> Solid.Point { at[Int(point[Int(i)])] }
    private func after(_ i: Int32) -> Int32 { next[Int(i)] }
    private func before(_ i: Int32) -> Int32 { back[Int(i)] }
    /// Above 0: a turn to the left.
    private func turn(_ a: Solid.Point, _ b: Solid.Point, _ c: Solid.Point) -> Double { (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x) }
    private func turn(at i: Int32) -> Double { turn(self[before(i)], self[i], self[after(i)]) }
    private func inside(_ p: Solid.Point, _ a: Solid.Point, _ b: Solid.Point, _ c: Solid.Point) -> Bool { turn(a, b, p) >= 0 && turn(b, c, p) >= 0 && turn(c, a, p) >= 0 }

    /// Whether the line from corner `i` to `p` starts inside the shape.
    private func opens(_ i: Int32, to p: Solid.Point) -> Bool {
        let a = self[before(i)], b = self[i], c = self[after(i)]
        return turn(a, b, c) > 0 ? turn(b, p, c) <= 0 && turn(b, a, p) <= 0 : turn(b, p, a) > 0 || turn(b, c, p) > 0
    }

    /// The corner that can be seen from `h`, the left end of a hole (David Eberly's way, as in Mapbox's earcut).
    private func bridge(from h: Solid.Point, _ ring: Int32) -> Int32? {
        var hit = -Double.infinity, best: Int32?, i = ring
        repeat {
            let p = self[i], q = self[after(i)]
            if h.y <= p.y, h.y >= q.y, p.y != q.y {
                let x = p.x + (h.y - p.y) * (q.x - p.x) / (q.y - p.y)
                if x <= h.x, x > hit { hit = x; best = p.x < q.x ? i : after(i) }
            }
            i = after(i)
        } while i != ring
        guard var found = best else { return nil }
        let m = self[found], ray = Solid.Point(hit, h.y), stop = found
        var least = Double.infinity
        i = stop
        repeat {
            let p = self[i]
            if h.x > p.x, p.x >= m.x, h.y < m.y ? inside(p, ray, h, m) : inside(p, h, ray, m) {
                let slope = abs(h.y - p.y) / (h.x - p.x)
                if opens(i, to: h), slope < least || slope == least && p.x > self[found].x { found = i; least = slope }
            }
            i = after(i)
        } while i != stop
        return found
    }

    /// There and back between `a` in the outline and `b` in a hole, which makes one ring of the two.
    private mutating func join(_ a: Int32, _ b: Int32) {
        let a2 = Int32(point.count), b2 = a2 + 1, an = after(a), bp = before(b)
        point += [point[Int(a)], point[Int(b)]]
        next += [an, a2]
        back += [b2, bp]
        next[Int(a)] = b; back[Int(b)] = a
        back[Int(an)] = a2; next[Int(bp)] = b2
    }

    private mutating func clip(_ ring: Int32) throws -> [SIMD3<Int32>] {
        var alive: [Int32] = [], i = ring
        repeat { alive.append(i); i = after(i) } while i != ring
        gone = Array(repeating: false, count: point.count)
        // Only a corner that turns inwards can be in the way. A grid finds the near ones.
        var low = self[ring], high = low
        for i in alive { low = pointwiseMin(low, self[i]); high = pointwiseMax(high, self[i]) }
        let side = max(1, min(512, Int(Double(alive.count).squareRoot()))), step = pointwiseMax((high - low) / Double(side), Solid.Point(repeating: 1e-9))
        func cell(_ p: Solid.Point) -> (Int, Int) { (min(side - 1, max(0, Int((p.x - low.x) / step.x))), min(side - 1, max(0, Int((p.y - low.y) / step.y)))) }
        var cells = Array(repeating: [Int32](), count: side * side)
        for i in alive where turn(at: i) <= 0 { let (x, y) = cell(self[i]); cells[y * side + x].append(i) }

        func free(_ i: Int32) -> Bool {
            let u = before(i), v = after(i), a = self[u], b = self[i], c = self[v]
            guard turn(a, b, c) > 0 else { return false }
            let corners = (point[Int(u)], point[Int(i)], point[Int(v)])
            let (x0, y0) = cell(pointwiseMin(a, pointwiseMin(b, c))), (x1, y1) = cell(pointwiseMax(a, pointwiseMax(b, c)))
            for y in y0...y1 {
                for x in x0...x1 {
                    for k in cells[y * side + x] where !gone[Int(k)] {
                        let n = point[Int(k)]
                        if n != corners.0, n != corners.1, n != corners.2, inside(self[k], a, b, c), turn(at: k) <= 0 { return false }
                    }
                }
            }
            return true
        }

        var faces: [SIMD3<Int32>] = [], line = alive, at = 0, cuts = 0
        func cut(_ i: Int32) {
            let u = before(i), v = after(i)
            faces.append(SIMD3(point[Int(u)], point[Int(i)], point[Int(v)]))
            next[Int(u)] = v; back[Int(v)] = u
            gone[Int(i)] = true
            cuts += 1
            line += [v, u]      // at the end of the line, not next: the triangles would get very thin
        }
        let all = alive.count - 2
        while faces.count < all {
            if at & 4095 == 0 { try Task.checkCancellation() }
            if at < line.count {
                let i = line[at]
                at += 1
                if !gone[Int(i)], faces.count == all - 1 || free(i) { cut(i) }
                continue
            }
            alive.removeAll { gone[Int($0)] }
            (line, at) = (alive, 0)
            // No corner is free: lines cross somewhere, by less than a pixel. The flattest one goes, so that the surface stays closed.
            if cuts == 0 { cut(alive.filter { turn(at: $0) >= 0 }.min { turn(at: $0) < turn(at: $1) } ?? alive[0]) }
            cuts = 0
        }
        return faces
    }
}
