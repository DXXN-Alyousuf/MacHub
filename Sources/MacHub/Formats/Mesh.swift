import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Triangles, for the 3D formats that macOS doesn't know: 3MF (3D printing) and GLB (the web).
/// Colours, parts and materials are not carried over: only the shape.
struct Mesh {
    var points: [SIMD3<Float>] = []
    var triangles: [SIMD3<Int32>] = []

    private static let empty = Converter.Failure(message: "The model came out empty (it may have no meshes)")

    static func read(_ url: URL) throws -> Mesh {
        let m: Mesh
        switch url.pathExtension.lowercased() {
        case "3mf": m = try ThreeMF.read(url)
        case "glb", "gltf": m = try GLB.read(url)
        case "stl": m = try stl(try Data(contentsOf: url, options: .mappedIfSafe))
        default: throw Converter.Failure(message: "Can't read \(url.lastPathComponent) as a 3D model")
        }
        guard !m.triangles.isEmpty else { throw empty }
        return m
    }

    func data(as target: String) throws -> Data {
        guard !triangles.isEmpty else { throw Self.empty }
        switch target {
        case "stl": return stl()
        case "3mf": return ThreeMF.write(self)
        case "glb": return GLB.write(self)
        case "obj":
            var text = ""
            for p in points { text += "v \(p.x) \(p.y) \(p.z)\n" }
            for t in triangles { text += "f \(t.x + 1) \(t.y + 1) \(t.z + 1)\n" }
            return Data(text.utf8)
        default: throw Converter.Failure(message: "Can't make \(target.uppercased()) from a 3D model")
        }
    }

    // MARK: STL

    static func stl(_ d: Data) throws -> Mesh {
        let b = Bytes(d)
        var m = Mesh(), known: [SIMD3<Float>: Int32] = [:]
        // Points that are the same become one, so the parts of the surface stay joined.
        func index(_ p: SIMD3<Float>) -> Int32 {
            if let i = known[p] { return i }
            let i = Int32(m.points.count); m.points.append(p); known[p] = i
            return i
        }
        if let n = b.u32(80), b.count >= 84 + n * 50, b.count - (84 + n * 50) < 512, n > 0 {
            func f(_ at: Int) -> Float { Float(bitPattern: UInt32(b.u32(at) ?? 0)) }
            for t in 0..<n {
                let p = (0..<3).map { k in let o = 84 + t * 50 + 12 + k * 12; return SIMD3(f(o), f(o + 4), f(o + 8)) }
                guard p.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { continue }
                m.triangles.append(SIMD3(index(p[0]), index(p[1]), index(p[2])))
            }
        } else {
            var corner: [Int32] = []
            for line in String(decoding: d, as: UTF8.self).split(whereSeparator: \.isNewline) {
                let w = line.split(whereSeparator: \.isWhitespace)
                if w.first == "vertex", w.count >= 4, let x = Float(w[1]), let y = Float(w[2]), let z = Float(w[3]), x.isFinite, y.isFinite, z.isFinite { corner.append(index(SIMD3(x, y, z))) }
                if w.first == "endloop" { if corner.count == 3 { m.triangles.append(SIMD3(corner[0], corner[1], corner[2])) }; corner = [] }
            }
        }
        return m
    }

    private func normal(_ t: SIMD3<Int32>) -> SIMD3<Float> {
        let a = points[Int(t.x)], u = points[Int(t.y)] - a, v = points[Int(t.z)] - a
        let n = SIMD3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x), l = (n.x * n.x + n.y * n.y + n.z * n.z).squareRoot()
        return l > 0 && l.isFinite ? n / l : SIMD3(0, 0, 0)
    }

    private func stl() -> Data {
        var d = Data("Made by Mac Hub".utf8); d.count = 80
        func put(_ v: some FixedWidthInteger) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        put(UInt32(triangles.count))
        for t in triangles {
            for p in [normal(t), points[Int(t.x)], points[Int(t.y)], points[Int(t.z)]] { put(p.x.bitPattern); put(p.y.bitPattern); put(p.z.bitPattern) }
            put(UInt16(0))
        }
        return d
    }
}

/// A place, a turn and a size: 3 rows for the axes and one for the move.
private struct Transform {
    var x = SIMD3<Float>(1, 0, 0), y = SIMD3<Float>(0, 1, 0), z = SIMD3<Float>(0, 0, 1), move = SIMD3<Float>(0, 0, 0)
    func apply(_ p: SIMD3<Float>, moving: Bool = true) -> SIMD3<Float> { x * p.x + y * p.y + z * p.z + (moving ? move : SIMD3(0, 0, 0)) }
    /// First `self`, then `outer`.
    func then(_ outer: Transform) -> Transform {
        Transform(x: outer.apply(x, moving: false), y: outer.apply(y, moving: false), z: outer.apply(z, moving: false), move: outer.apply(move))
    }
}

private let tooBig = Converter.Failure(message: "This model has too many parts to open here")

private enum ThreeMF {
    final class Reader: NSObject, XMLParserDelegate {
        struct Object { var mesh = Mesh(); var parts: [(id: String, at: Transform)] = [] }
        var objects: [String: Object] = [:], build: [(id: String, at: Transform)] = [], unit: Float = 1
        private var id = ""
        private func place(_ s: String?) -> Transform {
            let v = (s ?? "").split(separator: " ").compactMap { Float($0) }
            guard v.count == 12, v.allSatisfy(\.isFinite) else { return Transform() }
            return Transform(x: SIMD3(v[0], v[1], v[2]), y: SIMD3(v[3], v[4], v[5]), z: SIMD3(v[6], v[7], v[8]), move: SIMD3(v[9], v[10], v[11]))
        }
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String]) {
            switch Workbook.local(e) {
            case "model": unit = ["micron": 0.001, "centimeter": 10, "inch": 25.4, "foot": 304.8, "meter": 1000][a["unit"] ?? ""] ?? 1
            case "object": id = a["id"] ?? ""; objects[id] = Object()
            case "vertex":
                if let x = a["x"].flatMap(Float.init), let y = a["y"].flatMap(Float.init), let z = a["z"].flatMap(Float.init), x.isFinite, y.isFinite, z.isFinite { objects[id]?.mesh.points.append(SIMD3(x, y, z)) }
                else { objects[id]?.mesh.points.append(SIMD3(0, 0, 0)) }
            case "triangle": if let x = a["v1"].flatMap(Int32.init), let y = a["v2"].flatMap(Int32.init), let z = a["v3"].flatMap(Int32.init) { objects[id]?.mesh.triangles.append(SIMD3(x, y, z)) }
            case "component": if let o = a["objectid"] { objects[id]?.parts.append((o, place(a["transform"]))) }
            case "item": if let o = a["objectid"] { build.append((o, place(a["transform"]))) }
            default: break
            }
        }
    }

    static func read(_ url: URL) throws -> Mesh {
        let zip = try ZipFile(url)
        var out = Mesh()
        // Slicers may keep each part in a file of its own; ids are only unique inside one.
        let models = zip.entries.filter { $0.name.lowercased().hasSuffix(".model") }
        guard !models.isEmpty else { throw Converter.Failure(message: "Not a readable .3mf model") }
        var readers: [Reader] = []
        for e in models {
            let r = Reader(), p = XMLParser(data: try zip.data(e))
            p.delegate = r
            guard p.parse() else { throw ZipFile.bad() }
            readers.append(r)
        }
        // Parts can be made of parts, so a tiny file can ask for billions of them.
        var visited = 0
        func add(_ r: Reader, _ id: String, _ t: Transform, _ depth: Int) throws {
            visited += 1
            guard visited < 100_000, out.triangles.count < 20_000_000, out.points.count < 20_000_000 else { throw tooBig }
            guard depth < 16, let o = r.objects[id] ?? readers.lazy.compactMap({ $0.objects[id] }).first else { return }
            let first = Int32(out.points.count), n = Int32(o.mesh.points.count)
            out.points += o.mesh.points.map { t.apply($0) * r.unit }
            out.triangles += o.mesh.triangles.compactMap { v in
                v.x >= 0 && v.y >= 0 && v.z >= 0 && v.x < n && v.y < n && v.z < n ? SIMD3(v.x + first, v.y + first, v.z + first) : nil
            }
            for p in o.parts { try add(r, p.id, p.at.then(t), depth + 1) }
        }
        for r in readers { for i in r.build { try add(r, i.id, i.at, 0) } }
        if out.triangles.isEmpty { for r in readers { for id in r.objects.keys.sorted() { try add(r, id, Transform(), 0) } } }
        return out
    }

    static func write(_ m: Mesh) -> Data {
        var w = ZipWriter()
        w.add("[Content_Types].xml", """
        <?xml version="1.0" encoding="UTF-8"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/></Types>
        """)
        w.add("_rels/.rels", """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Target="/3D/3dmodel.model" Id="rel0" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>
        """)
        var xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <model unit="millimeter" xml:lang="en-US" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02"><resources><object id="1" type="model"><mesh><vertices>
        """
        for p in m.points { xml += "<vertex x=\"\(p.x)\" y=\"\(p.y)\" z=\"\(p.z)\"/>" }
        xml += "</vertices><triangles>"
        for t in m.triangles where t.x != t.y && t.y != t.z && t.x != t.z { xml += "<triangle v1=\"\(t.x)\" v2=\"\(t.y)\" v3=\"\(t.z)\"/>" }
        xml += "</triangles></mesh></object></resources><build><item objectid=\"1\"/></build></model>"
        w.add("3D/3dmodel.model", xml)
        return w.finish()
    }
}

/// glTF. Its up is Y and its unit is the metre; printing uses Z and millimetres.
private enum GLB {
    static func read(_ url: URL) throws -> Mesh {
        let raw = try Data(contentsOf: url, options: .mappedIfSafe), b = Bytes(raw), bad = Converter.Failure(message: "Not a readable glTF model")
        var json = raw, bin: Data?
        if b.u32(0) == 0x4654_6C67 {
            guard let n = b.u32(12), b.u32(16) == 0x4E4F_534A, let j = b.slice(20, n) else { throw bad }
            json = j
            if let m = b.u32(20 + n), b.u32(24 + n) == 0x004E_4942 { bin = b.slice(28 + n, m) }
        }
        guard let doc = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { throw bad }
        func list(_ k: String) -> [[String: Any]] { doc[k] as? [[String: Any]] ?? [] }
        if (doc["extensionsRequired"] as? [String])?.contains(where: { $0.contains("draco") || $0.contains("meshopt") }) == true {
            throw Converter.Failure(message: "This model is packed in a way Mac Hub can't read")
        }
        let buffers: [Bytes?] = list("buffers").map { d in
            guard let uri = d["uri"] as? String else { return bin.map(Bytes.init) }
            if uri.hasPrefix("data:"), let comma = uri.firstIndex(of: ",") { return Data(base64Encoded: String(uri[uri.index(after: comma)...])).map(Bytes.init) }
            // A file beside the model, and nowhere else.
            guard let name = uri.removingPercentEncoding, !name.contains("/"), !name.contains(":"), name != ".." else { return nil }
            return (try? Data(contentsOf: url.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent(name))).map(Bytes.init)
        }
        let views = list("bufferViews"), accessors = list("accessors"), meshes = list("meshes"), nodes = list("nodes")
        func int(_ d: [String: Any], _ k: String) -> Int? { (d[k] as? NSNumber).flatMap { Int(exactly: $0.doubleValue) }.flatMap { $0 >= 0 && $0 < 1 << 40 ? $0 : nil } }
        /// Where the numbers of an accessor are: bytes, first, step, how many, kind.
        func numbers(_ i: Int) -> (Bytes, Int, Int, Int, Int)? {
            guard accessors.indices.contains(i), let v = int(accessors[i], "bufferView"), views.indices.contains(v), let bi = int(views[v], "buffer"), buffers.indices.contains(bi), let data = buffers[bi],
                  let n = int(accessors[i], "count"), let kind = int(accessors[i], "componentType"), let width = [5121: 1, 5123: 2, 5125: 4, 5126: 4][kind] else { return nil }
            let each = width * (accessors[i]["type"] as? String == "VEC3" ? 3 : 1), step = max(int(views[v], "byteStride") ?? each, each)
            let start = (int(views[v], "byteOffset") ?? 0) + (int(accessors[i], "byteOffset") ?? 0)
            guard n <= data.count, start <= data.count, n == 0 || step <= data.count, n == 0 || start + (n - 1) * step + each <= data.count else { return nil }
            return (data, start, step, n, kind)
        }
        var out = Mesh()
        func add(_ mesh: Int, _ t: Transform) throws {
            guard meshes.indices.contains(mesh) else { return }
            for p in meshes[mesh]["primitives"] as? [[String: Any]] ?? [] {
                guard (int(p, "mode") ?? 4) == 4, let at = p["attributes"] as? [String: Any], let pos = int(at, "POSITION"), let (d, start, step, n, kind) = numbers(pos), kind == 5126 else { continue }
                guard out.triangles.count < 20_000_000, out.points.count < 20_000_000 else { throw tooBig }
                let first = out.points.count
                for i in 0..<n {
                    func f(_ k: Int) -> Float { let v = Float(bitPattern: UInt32(d.u32(start + i * step + k * 4) ?? 0)); return v.isFinite ? v : 0 }
                    let q = t.apply(SIMD3(f(0), f(1), f(2)))
                    out.points.append(SIMD3(q.x, -q.z, q.y) * 1000)
                }
                var ids: [Int] = []
                if let ix = int(p, "indices") {
                    guard let (d, start, step, m, kind) = numbers(ix) else { continue }
                    ids = (0..<m).map { (kind == 5121 ? d.u8(start + $0 * step) : kind == 5123 ? d.u16(start + $0 * step) : d.u32(start + $0 * step)) ?? n }
                } else { ids = Array(0..<n) }
                for i in stride(from: 0, to: ids.count - 2, by: 3) where ids[i] < n && ids[i + 1] < n && ids[i + 2] < n {
                    out.triangles.append(SIMD3(Int32(first + ids[i]), Int32(first + ids[i + 1]), Int32(first + ids[i + 2])))
                }
            }
        }
        var visited = 0
        func walk(_ i: Int, _ outer: Transform, _ depth: Int) throws {
            visited += 1
            guard visited < 100_000 else { throw tooBig }
            guard nodes.indices.contains(i), depth < 64 else { return }
            let n = nodes[i]
            func floats(_ k: String, _ count: Int) -> [Float]? { (n[k] as? [NSNumber]).map { $0.map(\.floatValue) }.flatMap { $0.count == count && $0.allSatisfy(\.isFinite) ? $0 : nil } }
            var t = Transform()
            if let m = floats("matrix", 16) {
                t = Transform(x: SIMD3(m[0], m[1], m[2]), y: SIMD3(m[4], m[5], m[6]), z: SIMD3(m[8], m[9], m[10]), move: SIMD3(m[12], m[13], m[14]))
            } else {
                let s = floats("scale", 3) ?? [1, 1, 1], q = floats("rotation", 4) ?? [0, 0, 0, 1], m = floats("translation", 3) ?? [0, 0, 0], (x, y, z, w) = (q[0], q[1], q[2], q[3])
                t.x = SIMD3(1 - 2 * (y * y + z * z), 2 * (x * y + z * w), 2 * (x * z - y * w)) * s[0]
                t.y = SIMD3(2 * (x * y - z * w), 1 - 2 * (x * x + z * z), 2 * (y * z + x * w)) * s[1]
                t.z = SIMD3(2 * (x * z + y * w), 2 * (y * z - x * w), 1 - 2 * (x * x + y * y)) * s[2]
                t.move = SIMD3(m[0], m[1], m[2])
            }
            let here = t.then(outer)
            if let m = int(n, "mesh") { try add(m, here) }
            for case let c as NSNumber in n["children"] as? [Any] ?? [] { try walk(c.intValue, here, depth + 1) }
        }
        let scenes = list("scenes"), scene = int(doc, "scene") ?? 0
        if scenes.indices.contains(scene) { for case let r as NSNumber in scenes[scene]["nodes"] as? [Any] ?? [] { try walk(r.intValue, Transform(), 0) } }
        if out.triangles.isEmpty { out = Mesh(); for i in meshes.indices { try add(i, Transform()) } }
        return out
    }

    static func write(_ m: Mesh) -> Data {
        let points = m.points.map { SIMD3<Float>($0.x, $0.z, -$0.y) / 1000 }
        var bin = Data()
        func put(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { bin.append(contentsOf: $0) } }
        for p in points { put(p.x.bitPattern); put(p.y.bitPattern); put(p.z.bitPattern) }
        let split = bin.count
        for t in m.triangles { put(UInt32(t.x)); put(UInt32(t.y)); put(UInt32(t.z)) }
        let low = points.reduce(points.first ?? .zero) { SIMD3(min($0.x, $1.x), min($0.y, $1.y), min($0.z, $1.z)) }
        let high = points.reduce(points.first ?? .zero) { SIMD3(max($0.x, $1.x), max($0.y, $1.y), max($0.z, $1.z)) }
        var json = Data("""
        {"asset":{"version":"2.0","generator":"Mac Hub"},"scene":0,"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0}],"meshes":[{"primitives":[{"attributes":{"POSITION":0},"indices":1}]}],\
        "buffers":[{"byteLength":\(bin.count)}],"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":\(split),"target":34962},{"buffer":0,"byteOffset":\(split),"byteLength":\(bin.count - split),"target":34963}],\
        "accessors":[{"bufferView":0,"componentType":5126,"count":\(points.count),"type":"VEC3","min":[\(low.x),\(low.y),\(low.z)],"max":[\(high.x),\(high.y),\(high.z)]},{"bufferView":1,"componentType":5125,"count":\(m.triangles.count * 3),"type":"SCALAR"}]}
        """.utf8)
        while json.count % 4 != 0 { json.append(0x20) }
        var out = Data()
        func word(_ v: Int) { withUnsafeBytes(of: UInt32(truncatingIfNeeded: v).littleEndian) { out.append(contentsOf: $0) } }
        word(0x4654_6C67); word(2); word(28 + json.count + bin.count)
        word(json.count); word(0x4E4F_534A); out += json
        word(bin.count); word(0x004E_4942); out += bin
        return out
    }
}
