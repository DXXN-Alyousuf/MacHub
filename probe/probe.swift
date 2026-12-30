import AppKit
import CoreText
import ImageIO
import ModelIO
import PDFKit
import UniformTypeIdentifiers
let dir = FileManager.default.temporaryDirectory.appendingPathComponent("probe-\(UUID().uuidString)")
try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
func pic(_ w: Int, _ h: Int) -> CGImage {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w / 2, height: h)); return c.makeImage()!
}
print("== names")
let names = ["-rf.png", "a\nb.png", "$(touch HACKED).png", "\"quoted\".png", "%s%n%d.png", "file:x.png", "é e\u{301} 👩‍👩‍👧.png", ".hidden.png", "no ending", "two..dots.png", " space .png",
             String(repeating: "n", count: 200) + ".png", String(repeating: "n", count: 230) + ".png", String(repeating: "n", count: 250) + ".png", String(repeating: "ü", count: 120) + ".png"]
for n in names {
    let u = dir.appendingPathComponent(n), d = CGImageDestinationCreateWithURL(u as CFURL, UTType.png.identifier as CFString, 1, nil)
    var ok = false; if let d { CGImageDestinationAddImage(d, pic(20, 10), nil); ok = CGImageDestinationFinalize(d) }
    var plain = "ok"; do { try Data("x".utf8).write(to: u) } catch { plain = "\(error)" }
    print(n.prefix(30).debugDescription, n.utf8.count, "dest", d != nil, "done", ok, "plain", plain.prefix(80))
}
print("== thumbnails")
let a = dir.appendingPathComponent("a.jpg"), b = dir.appendingPathComponent("b.jpg")
func thumb(_ u: URL, _ o: [CFString: Any]) -> String { let s = CGImageSourceCreateWithURL(u as CFURL, nil)!; return CGImageSourceCreateThumbnailAtIndex(s, 0, o as CFDictionary).map { "\($0.width)x\($0.height)" } ?? "nil" }
func marks(_ u: URL) -> Int { let d = [UInt8](try! Data(contentsOf: u)); return (0..<d.count - 2).filter { d[$0] == 0xFF && d[$0 + 1] == 0xD8 && d[$0 + 2] == 0xFF }.count }
for (u, t) in [(a, true), (b, false)] {
    let d = CGImageDestinationCreateWithURL(u as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, pic(800, 600), [kCGImageDestinationEmbedThumbnail: t] as CFDictionary); CGImageDestinationFinalize(d)
    print(t, "bytes", try! Data(contentsOf: u).count, "pictures in the file", marks(u), "ifAbsent false:", thumb(u, [kCGImageSourceCreateThumbnailFromImageIfAbsent: false]), "none:", thumb(u, [:]), "max 5000:", thumb(u, [kCGImageSourceThumbnailMaxPixelSize: 5000]))
}
print("== fonts")
let fd = (CTFontManagerCreateFontDescriptorsFromURL(URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Andale Mono.ttf") as CFURL) as? [CTFontDescriptor])!.first!, font = CTFontCreateWithFontDescriptor(fd, 12, nil)
let list = CTFontCopyAvailableTables(font, [])!
print((0..<CFArrayGetCount(list)).map { i -> String in let t = UInt32(truncatingIfNeeded: UInt(bitPattern: CFArrayGetValueAtIndex(list, i))); return String(decoding: [UInt8(t >> 24), UInt8(t >> 16 & 255), UInt8(t >> 8 & 255), UInt8(t & 255)], as: UTF8.self) + ":\(CTFontCopyTable(font, t, []).map { CFDataGetLength($0) } ?? -1)" })
print("== models")
for e in ["stl", "obj", "ply", "usdz"] { let u = dir.appendingPathComponent("m." + e); try! Data("x".utf8).write(to: u); let m = MDLAsset(url: u); print(e, "count", m.count, "meshes", (m.childObjects(of: MDLMesh.self)).count, "gone:", MDLAsset(url: dir.appendingPathComponent("gone." + e)).count) }
print("== pdf")
func text(_ s: String) -> String { let t = "BT /F1 24 Tf 72 700 Td (\(s)) Tj ET"; return "<< /Length \(t.utf8.count) >>\nstream\n\(t)\nendstream" }
func link(_ page: Int) -> String { "<< /Type /Annot /Subtype /Link /Rect [72 600 200 620] /Border [0 0 0] /Dest [\(page) 0 R /XYZ 0 700 0] >>" }
let objects = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >>",
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 9 0 R >> >> /Contents 6 0 R /Annots [\(link(4))] >>",
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 9 0 R >> >> /Contents 7 0 R /Annots [\(link(3))] >>",
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 9 0 R >> >> /Contents 8 0 R /Annots [\(link(4))] >>",
    text("TOPSECRET"), text("Open page"), text("Last page"), "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
var out = "%PDF-1.4\n", at: [Int] = []
for (i, o) in objects.enumerated() { at.append(out.utf8.count); out += "\(i + 1) 0 obj\n\(o)\nendobj\n" }
let table = out.utf8.count
out += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n" + at.map { String(format: "%010d 00000 n \n", $0) }.joined()
out += "trailer << /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(table)\n%%EOF"
let doc = PDFDocument(data: Data(out.utf8))!
func show(_ label: String, _ d: PDFDocument) {
    print("--", label, "pages", d.pageCount)
    for i in 0..<d.pageCount { let p = d.page(at: i)!; for l in p.annotations {
        let go = l.action as? PDFActionGoTo
        func at(_ x: PDFDestination?) -> String { guard let x else { return "none" }; guard let q = x.page else { return "no page" }; return "page \(d.index(for: q)) same \(q === d.page(at: d.index(for: q))) at \(x.point)" }
        print("  page", i, l.type ?? "-", "action", l.action.map { "\(type(of: $0))" } ?? "none", at(go?.destination), "| dest", at(l.destination))
    } }
}
func has(_ d: Data) -> Bool { String(decoding: d, as: UTF8.self).contains("(TOPSECRET) Tj") || { () -> Bool in
    let u = dir.appendingPathComponent("x.pdf"); try! d.write(to: u); let p = Process(), q = Pipe(); p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    p.arguments = ["-I", "-c", "import re,sys,zlib\nd=open(sys.argv[1],'rb').read()\nfor m in re.finditer(rb'stream\\r?\\n',d):\n  try:\n    if b'TOPSECRET' in zlib.decompressobj().decompress(d[m.end():]): print('yes')\n  except zlib.error: pass", u.path]
    p.standardOutput = q; try! p.run(); let r = q.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit(); return !r.isEmpty }() }
show("as it is", doc)
show("written again", PDFDocument(data: doc.dataRepresentation()!)!)
for way in ["action", "destination", "action, pages first", "own annotation, action"] {
    for only in [[0, 1, 2], [1]] {
        let new = PDFDocument(); var places: [Int: PDFPage] = [:]
        for i in only {
            let old = doc.page(at: i)!
            let next: PDFPage = i == 0 ? PDFPage(image: NSImage(cgImage: pic(612, 792), size: NSSize(width: 612, height: 792)))! : old.copy() as! PDFPage
            if way.contains("first") || way == "action" || way == "destination" || way.contains("own") { new.insert(next, at: new.pageCount) }
            places[i] = next
        }
        for i in only where i != 0 {
            let next = places[i]!
            for l in next.annotations where l.type == "Link" {
                let old = (l.action as? PDFActionGoTo)?.destination ?? l.destination, t = old?.page.map { doc.index(for: $0) }
                if only.count == 3 { print("   old target of", i, "is", t ?? -1) }
                next.removeAnnotation(l)
                guard let t, let q = places[t] else { continue }
                let d = PDFDestination(page: q, at: CGPoint(x: 0, y: 700)), f = PDFAnnotation(bounds: l.bounds, forType: .link, withProperties: nil)
                if way == "destination" { f.destination = d } else { f.action = PDFActionGoTo(destination: d) }
                next.addAnnotation(f)
            }
        }
        show("\(way) \(only) before", new)
        let data = new.dataRepresentation()!
        show("\(way) \(only) after, secret \(has(data))", PDFDocument(data: data)!)
        if way == "action" { print(String(decoding: data, as: UTF8.self).components(separatedBy: "\n").filter { $0.contains("/Annot") || $0.contains("/GoTo") || $0.contains("/Dest") }.prefix(12).joined(separator: "\n").prefix(1500)) }
    }
}
// again
