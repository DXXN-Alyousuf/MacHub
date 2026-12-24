import AppKit
import CoreText
import Foundation

/// Text documents: Word, RTF, HTML, Markdown, PDF text. Uses the AppKit text engine, so HTML import and export
/// run on the main thread.
enum TextDocs {
    static let loadable: Set<String> = ["rtf", "rtfd", "doc", "docx", "odt", "html", "htm", "webarchive", "txt", "text"]

    // MARK: Load

    static func load(_ url: URL) throws -> NSAttributedString {
        let ext = url.pathExtension.lowercased()
        if ext == "md" || ext == "markdown" {
            let text = try String(contentsOf: url, encoding: .utf8)
            return try attributed(fromHTML: Markdown.html(text, title: url.deletingPathExtension().lastPathComponent))
        }
        return try NSAttributedString(url: url, options: [:], documentAttributes: nil)
    }

    static func attributed(fromHTML html: String) throws -> NSAttributedString {
        guard let data = html.data(using: .utf8) else { throw Converter.Failure(message: "Couldn't read the text") }
        return try NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.html,
                                                           .characterEncoding: String.Encoding.utf8.rawValue],
                                      documentAttributes: nil)
    }

    // MARK: Write

    static func write(_ attr: NSAttributedString, as target: String, to out: URL) throws {
        let range = NSRange(location: 0, length: attr.length)
        switch target {
        case "txt": try attr.string.write(to: out, atomically: true, encoding: .utf8)
        case "md": try markdown(attr).write(to: out, atomically: true, encoding: .utf8)
        case "pdf": try pdf(attr, to: out)
        case "rtfd":
            let wrapper = try attr.fileWrapper(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
            try wrapper.write(to: out, options: .atomic, originalContentsURL: nil)
        default:
            let type: NSAttributedString.DocumentType
            switch target {
            case "rtf": type = .rtf
            case "html": type = .html
            case "docx": type = .officeOpenXML
            case "odt": type = .openDocument
            default: throw Converter.Failure(message: "Unsupported text format “\(target)”")
            }
            try attr.data(from: range, documentAttributes: [.documentType: type]).write(to: out)
        }
    }

    /// Paginated PDF with Core Text (US Letter, 54 pt margins).
    static func pdf(_ attr: NSAttributedString, to out: URL) throws {
        guard attr.length > 0 else { throw Converter.Failure(message: "The document is empty") }
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(out as CFURL, mediaBox: &box, nil) else { throw Converter.Failure(message: "Couldn't create the PDF") }
        let setter = CTFramesetterCreateWithAttributedString(attr as CFAttributedString)
        let area = box.insetBy(dx: 54, dy: 54)
        var index = 0
        while index < attr.length {
            ctx.beginPDFPage(nil)
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: index, length: 0), CGPath(rect: area, transform: nil), nil)
            CTFrameDraw(frame, ctx)
            let shown = CTFrameGetVisibleStringRange(frame).length
            ctx.endPDFPage()
            if shown == 0 { break }
            index += shown
        }
        ctx.closePDF()
    }

    // MARK: Attributed string → Markdown

    static func markdown(_ attr: NSAttributedString) -> String {
        // Body size = the most common font size, so headings are whatever is clearly bigger.
        var sizes: [CGFloat: Int] = [:]
        attr.enumerateAttribute(.font, in: NSRange(location: 0, length: attr.length)) { v, r, _ in
            if let f = v as? NSFont { sizes[f.pointSize, default: 0] += r.length }
        }
        let body = sizes.max { $0.value < $1.value }?.key ?? 12
        var lines: [String] = []
        let ns = attr.string as NSString
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .byParagraphs) { _, range, _, _ in
            var line = ""
            var biggest: CGFloat = 0
            var allBold = true
            var any = false
            attr.enumerateAttributes(in: range) { attrs, r, _ in
                var text = ns.substring(with: r)
                guard !text.isEmpty else { return }
                let font = attrs[.font] as? NSFont
                let traits = font?.fontDescriptor.symbolicTraits ?? []
                let bold = traits.contains(.bold), italic = traits.contains(.italic)
                biggest = max(biggest, font?.pointSize ?? body)
                if !text.trimmingCharacters(in: .whitespaces).isEmpty { any = true; if !bold { allBold = false } }
                func wrap(_ t: String, _ mark: String) -> String {
                    let core = t.trimmingCharacters(in: .whitespaces)
                    guard !core.isEmpty else { return t }
                    return String(t.prefix(while: { $0 == " " })) + mark + core + mark + String(t.reversed().prefix(while: { $0 == " " }))
                }
                if let link = attrs[.link] { text = "[\(text)](\(link))" }
                else if bold && italic { text = wrap(text, "***") }
                else if bold { text = wrap(text, "**") }
                else if italic { text = wrap(text, "*") }
                line += text
            }
            line = line.replacingOccurrences(of: "**  **", with: "").trimmingCharacters(in: .whitespaces)
            guard any else { lines.append(""); return }
            if biggest >= body * 1.7 { line = "# " + line.replacingOccurrences(of: "**", with: "") }
            else if biggest >= body * 1.35 { line = "## " + line.replacingOccurrences(of: "**", with: "") }
            else if biggest >= body * 1.15, allBold { line = "### " + line.replacingOccurrences(of: "**", with: "") }
            else if line.hasPrefix("•\t") || line.hasPrefix("◦\t") || line.hasPrefix("▪\t") { line = "- " + line.dropFirst(2) }
            else if let m = line.range(of: #"^\d+[\.\)]?\t"#, options: .regularExpression) {
                let number = line[m].filter(\.isNumber)
                line = number + ". " + line[m.upperBound...]
            }
            lines.append(line)
        }
        var out: [String] = []
        func isList(_ l: String) -> Bool { l.hasPrefix("- ") || l.range(of: #"^\d+[\.\)] "#, options: .regularExpression) != nil }
        for l in lines where !l.isEmpty {
            if let last = out.last, !(isList(last) && isList(l)) { out.append("") }
            out.append(l)
        }
        return out.joined(separator: "\n") + "\n"
    }
}

// MARK: - Markdown → HTML

enum Markdown {
    static func html(_ md: String, title: String) -> String {
        let lines = md.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var out: [String] = []
        var paragraph: [String] = []
        var list: String?            // "ul" / "ol" while a list is open
        var i = 0

        func flushParagraph() {
            if !paragraph.isEmpty { out.append("<p>\(inline(paragraph.joined(separator: " ")))</p>"); paragraph = [] }
        }
        func closeList() { if let l = list { out.append("</\(l)>"); list = nil } }

        while i < lines.count {
            let line = lines[i]
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                flushParagraph(); closeList()
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") { code.append(lines[i]); i += 1 }
                out.append("<pre><code>\(escape(code.joined(separator: "\n")))</code></pre>")
            } else if t.isEmpty {
                flushParagraph(); closeList()
            } else if let h = t.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                flushParagraph(); closeList()
                let level = t[h].filter { $0 == "#" }.count
                out.append("<h\(level)>\(inline(String(t[h.upperBound...])))</h\(level)>")
            } else if t.range(of: #"^([-*_]\s*){3,}$"#, options: .regularExpression) != nil {
                flushParagraph(); closeList(); out.append("<hr>")
            } else if t.hasPrefix(">") {
                flushParagraph(); closeList()
                out.append("<blockquote>\(inline(String(t.dropFirst()).trimmingCharacters(in: .whitespaces)))</blockquote>")
            } else if t.hasPrefix("|"), i + 1 < lines.count, lines[i + 1].range(of: #"^\s*\|?[\s:\-|]+\|?\s*$"#, options: .regularExpression) != nil,
                      lines[i + 1].contains("-") {
                flushParagraph(); closeList()
                func cells(_ s: String) -> [String] {
                    var c = s.trimmingCharacters(in: .whitespaces)
                    if c.hasPrefix("|") { c.removeFirst() }
                    if c.hasSuffix("|") { c.removeLast() }
                    return c.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                }
                var rows = "<table>\n<tr>" + cells(t).map { "<th>\(inline($0))</th>" }.joined() + "</tr>\n"
                i += 2
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    rows += "<tr>" + cells(lines[i]).map { "<td>\(inline($0))</td>" }.joined() + "</tr>\n"
                    i += 1
                }
                out.append(rows + "</table>")
                continue
            } else if let m = t.range(of: #"^[-*+]\s+"#, options: .regularExpression) {
                flushParagraph()
                if list != "ul" { closeList(); out.append("<ul>"); list = "ul" }
                out.append("<li>\(inline(String(t[m.upperBound...])))</li>")
            } else if let m = t.range(of: #"^\d+[\.\)]\s+"#, options: .regularExpression) {
                flushParagraph()
                if list != "ol" { closeList(); out.append("<ol>"); list = "ol" }
                out.append("<li>\(inline(String(t[m.upperBound...])))</li>")
            } else {
                closeList()
                paragraph.append(t)
            }
            i += 1
        }
        flushParagraph(); closeList()
        return """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><title>\(escape(title))</title>
        <style>body{font-family:-apple-system,Helvetica,Arial,sans-serif;max-width:720px;margin:2em auto;line-height:1.5}
        pre{background:#f4f4f4;padding:12px;border-radius:6px;overflow:auto}code{font-family:Menlo,monospace}
        blockquote{border-left:3px solid #ccc;margin-left:0;padding-left:1em;color:#555}
        table{border-collapse:collapse}td,th{border:1px solid #ccc;padding:4px 8px}</style></head>
        <body>
        \(out.joined(separator: "\n"))
        </body></html>
        """
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    static func inline(_ raw: String) -> String {
        var s = escape(raw)
        func sub(_ pattern: String, _ template: String) {
            s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        sub(#"`([^`]+)`"#, "<code>$1</code>")
        sub(#"!\[([^\]]*)\]\(([^)\s]+)\)"#, "<img alt=\"$1\" src=\"$2\">")
        sub(#"\[([^\]]+)\]\(([^)\s]+)\)"#, "<a href=\"$2\">$1</a>")
        sub(#"\*\*([^*]+)\*\*"#, "<strong>$1</strong>")
        sub(#"__([^_]+)__"#, "<strong>$1</strong>")
        sub(#"(?<![\w*])\*([^*\s][^*]*)\*(?![\w*])"#, "<em>$1</em>")
        sub(#"(?<![\w_])_([^_\s][^_]*)_(?![\w_])"#, "<em>$1</em>")
        sub(#"~~([^~]+)~~"#, "<del>$1</del>")
        return s
    }
}
