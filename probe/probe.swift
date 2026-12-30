import AppKit
import CoreText
import PDFKit

setvbuf(stdout, nil, _IONBF, 0)
func timed(_ name: String, _ work: () -> String) { let t = Date(); let s = work(); print(name, String(format: "%.2f s", Date().timeIntervalSince(t)), s) }

let words = String(repeating: "{\"name\":\"value\",\"list\":[1,2,3]},", count: 60_000)
let solid = String(repeating: "x", count: 2_000_000)
let lines = String(repeating: "A line of a normal length, as in most of the files there are.\n", count: 30_000)
NSApplication.shared.setActivationPolicy(.prohibited)

func show(_ text: String, old: Bool, font: NSFont) {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
    let scroll = NSTextView.scrollableTextView(), view = scroll.documentView as! NSTextView
    if old { view.layoutManager?.allowsNonContiguousLayout = true }
    view.isRichText = false
    view.font = font
    window.contentView = scroll
    let kind = (old ? "old " : "new ") + font.fontName
    func draw() { window.layoutIfNeeded(); let r = scroll.bounds; if let rep = scroll.bitmapImageRepForCachingDisplay(in: r) { scroll.cacheDisplay(in: r, to: rep) } }
    timed("  \(kind) first") { view.string = text; draw(); return "height \(Int(view.frame.height))" }
    timed("  \(kind) idle 3 s") { RunLoop.current.run(until: Date(timeIntervalSinceNow: 3)); return "height \(Int(view.frame.height))" }
    timed("  \(kind) to the end") { view.scrollToEndOfDocument(nil); draw(); return "height \(Int(view.frame.height))" }
    timed("  \(kind) type at the end") { view.insertText("abc", replacementRange: NSRange(location: (view.string as NSString).length, length: 0)); draw(); return "" }
    timed("  \(kind) type at the start") { view.insertText("abc", replacementRange: NSRange(location: 0, length: 0)); draw(); return "" }
}

func broken(_ attr: NSAttributedString, width: CGFloat) -> NSAttributedString {
    let all = attr.string as NSString
    var cuts: [Int] = [], start = 0
    while start < all.length {
        let part = all.paragraphRange(for: NSRange(location: start, length: 0)), end = NSMaxRange(part)
        start = end
        guard part.length > 5000 else { continue }
        var at = part.location
        while at < end {
            let piece = NSRange(location: at, length: min(4000, end - at)), setter = CTTypesetterCreateWithAttributedString(attr.attributedSubstring(from: piece))
            var done = 0
            while done < piece.length {
                let next = done + max(1, CTTypesetterSuggestLineBreak(setter, done, Double(width)))
                if next >= piece.length, NSMaxRange(piece) < end, done > 0 { break }
                done = next
                if at + done < end { cuts.append(at + done) }
            }
            at += done
        }
    }
    let text = NSMutableAttributedString(attributedString: attr)
    for cut in cuts.reversed() { text.insert(NSAttributedString(string: "\n", attributes: attr.attributes(at: cut - 1, effectiveRange: nil)), at: cut) }
    return text
}
func pages(_ attr: NSAttributedString) -> Int {
    let storage = NSTextStorage(attributedString: attr), layout = NSLayoutManager()
    storage.addLayoutManager(layout)
    var n = 0
    while n < 20_000 { let page = NSTextContainer(size: NSSize(width: 504, height: 684)); page.lineFragmentPadding = 0; layout.addTextContainer(page); let r = layout.glyphRange(for: page); if r.length == 0 { break }; n += 1; if NSMaxRange(r) >= layout.numberOfGlyphs { break } }
    return n
}

switch CommandLine.arguments[1] {
case "pdf":
    let look: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12)]
    for (name, s) in [("solid", solid), ("words", words), ("lines", lines)] {
        let attr = NSAttributedString(string: s, attributes: look)
        var cut = attr
        timed("break \(name)") { cut = broken(attr, width: 504); return "\(cut.length - attr.length) cuts" }
        timed("pages \(name)") { "\(pages(cut)) pages" }
    }
    let small = NSAttributedString(string: String(words.prefix(60_000)), attributes: look)
    print("the same length:", pages(small), pages(broken(small, width: 504)))
case "links":
    func text(_ s: String) -> String { let t = "BT /F1 24 Tf 72 700 Td (\(s)) Tj ET"; return "<< /Length \(t.utf8.count) >>\nstream\n\(t)\nendstream" }
    func link(_ page: Int) -> String { "<< /Type /Annot /Subtype /Link /Rect [72 600 200 620] /Border [0 0 0] /Dest [\(page) 0 R /XYZ 0 700 0] >>" }
    let objects = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >>"]
        + zip([4, 3, 4], 6...).map { "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 9 0 R >> >> /Contents \($0.1) 0 R /Annots [\(link($0.0))] >>" }
        + [text("One"), text("Two"), text("Three"), "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
    var out = "%PDF-1.4\n", at: [Int] = []
    for (i, o) in objects.enumerated() { at.append(out.utf8.count); out += "\(i + 1) 0 obj\n\(o)\nendobj\n" }
    let table = out.utf8.count
    out += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n" + at.map { String(format: "%010d 00000 n \n", $0) }.joined() + "trailer << /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(table)\n%%EOF"
    let doc = PDFDocument(data: Data(out.utf8))!
    let old = (0..<3).map { doc.page(at: $0)! }, copies = old.map { $0.copy() as! PDFPage }
    func say(_ name: String, _ pages: [PDFPage], _ also: [PDFPage]) {
        for (i, p) in pages.enumerated() { for a in p.annotations {
            let d = (a.action as? PDFActionGoTo)?.destination ?? a.destination, to = d?.page
            print(name, i, a.type ?? "-", a.action.map { "\(type(of: $0))" } ?? "no action", "own destination \(a.destination != nil)", "page \(to.map { t in also.firstIndex { $0 === t }.map(String.init) ?? "a stranger, index \(doc.index(for: t))" } ?? "none")", "point \(d?.point ?? .zero)")
        } }
    }
    say("old", old, old); say("copy", copies, old); say("copy to copies", copies, copies)
    let new = PDFDocument()
    for (i, c) in copies.enumerated() { new.insert(c, at: i) }
    say("inserted", copies, old); say("inserted to copies", copies, copies)
    // By the old page's links instead.
    for (i, p) in old.enumerated() { for a in p.annotations where a.type == "Link" {
        for c in copies[i].annotations where c.type == "Link" { copies[i].removeAnnotation(c) }
        guard let d = (a.action as? PDFActionGoTo)?.destination ?? a.destination, let to = d.page, let n = old.firstIndex(where: { $0 === to }) else { print("no target", i); continue }
        let fresh = PDFAnnotation(bounds: a.bounds, forType: .link, withProperties: nil)
        fresh.action = PDFActionGoTo(destination: PDFDestination(page: copies[n], at: d.point))
        copies[i].addAnnotation(fresh)
    } }
    let saved = PDFDocument(data: new.dataRepresentation()!)!, after = (0..<saved.pageCount).map { saved.page(at: $0)! }
    say("saved", after, after)
default:
    let parts = CommandLine.arguments[1].split(separator: "-").map(String.init)
    print(CommandLine.arguments[1])
    show(["solid": solid, "words": words, "lines": lines][parts[0]]!, old: parts[1] == "old", font: parts[2] == "mono" ? .monospacedSystemFont(ofSize: 13, weight: .regular) : .systemFont(ofSize: 14))
}
