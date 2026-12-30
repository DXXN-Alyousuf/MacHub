import AppKit
import CoreText
import Foundation
import os

/// Text documents: Word, RTF, HTML, Markdown, PDF text. Uses the AppKit text engine, so HTML import and export
/// run on the main thread.
enum TextDocs {
    // MARK: Load

    /// Some damaged RTF and Word files keep the readers of macOS busy for ever, or crash them. They have to work on the main thread, where that would be the end of
    /// all of Mac Hub. So a process of its own, with the same readers in it, has to get through the file first.
    static func check(_ url: URL) throws {
        let ext = url.pathExtension.lowercased(), real = URL(fileURLWithPath: FFmpeg.realPath(url))      // the file itself, not a link to it
        let about = try? real.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]), size = about?.fileSize ?? 0
        guard Converter.kind(of: url) == .richText, !["html", "htm", "xhtml"].contains(ext) else { return }
        // Looking at a file, its text and a conversion of it all come here. One long wait is enough.
        let key = "\(real.path) \(size) \(about?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        if endless.withLock({ $0.contains(key) }) { throw damaged(url) }
        let p = Process(), format = ["docx": "docx", "docm": "docx", "dotx": "docx", "dotm": "docx", "odt": "odt", "ott": "odt", "doc": "doc", "dot": "doc"][ext]
        p.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        p.arguments = ["-convert", "txt", "-stdout", "-noload"] + (format.map { ["-format", $0] } ?? []) + ["--", url.path]
        (p.standardInput, p.standardOutput, p.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice, FileHandle.nullDevice)
        do { try DataDocs.finish(p, limit: 20 + Double(size) / 500_000) } catch is Converter.Failure {
            endless.withLock { _ = $0.insert(key) }
            throw damaged(url)
        }
        if p.terminationReason == .uncaughtSignal { throw damaged(url) }
    }

    private static let endless = OSAllocatedUnfairLock(initialState: Set<String>())

    private static func damaged(_ url: URL) -> Converter.Failure { Converter.Failure(message: "\(url.lastPathComponent) is damaged and can't be read") }

    /// Not for the main thread.
    static func loadSafely(_ url: URL) throws -> NSAttributedString {
        try check(url)
        return try Converter.onMain { try load(url) }
    }

    /// Main thread only, and only after `check`.
    static func load(_ url: URL) throws -> NSAttributedString {
        let ext = url.pathExtension.lowercased(), title = url.deletingPathExtension().lastPathComponent
        typealias Kind = NSAttributedString.DocumentType
        var type: Kind?
        switch Converter.kind(of: url) {
        case .markdown: return try attributed(fromHTML: Markdown.html(try TextFile.read(url), title: title), near: url)
        case .book: return try attributed(fromHTML: try Book.html(url))
        case .plainText: return NSAttributedString(string: try TextFile.read(url), attributes: [.font: NSFont.systemFont(ofSize: 12)])
        default: break
        }
        switch ext {
        case "html", "htm", "xhtml": return try attributed(fromHTML: try TextFile.read(url), near: url)
        case "docx", "docm", "dotx", "dotm": type = .officeOpenXML
        case "odt", "ott": type = .openDocument
        case "doc", "dot": type = .docFormat
        default: break
        }
        return try NSAttributedString(url: url, options: type.map { [.documentType: $0] } ?? [:], documentAttributes: nil)
    }

    /// `near` is the folder that the page's own pictures are in.
    static func attributed(fromHTML html: String, near: URL? = nil) throws -> NSAttributedString {
        guard let data = offline(html).data(using: .utf8) else { throw Converter.Failure(message: "Couldn't read the text") }
        var options: [NSAttributedString.DocumentReadingOptionKey: Any] = [.documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue]
        if let near { options[.baseURL] = near.deletingLastPathComponent() }
        return try NSAttributedString(data: data, options: options, documentAttributes: nil)
    }

    /// The page without anything that would be fetched from the web: that would tell someone that the file was opened, and could hang.
    static func offline(_ html: String) -> String {
        var s = html
        for (pattern, new) in [(#"<(script|iframe|object|applet|noscript)\b[\s\S]*?</\1\s*>"#, ""), (#"<(script|iframe|object|applet|embed|link|base|meta\s+http-equiv)\b[^>]*>"#, ""),
                               (#"@import[^;<]*;?"#, ""), (#"url\(\s*["']?\s*(https?:|//|ftp:)[^)]*\)"#, "none"),
                               (#"\b(src|srcset|poster|background|data|xlink:href)\s*=\s*("\s*(https?:|//|ftp:)[^"]*"|'\s*(https?:|//|ftp:)[^']*'|(https?:|//|ftp:)[^\s>]*)"#, "")] {
            s = s.replacingOccurrences(of: pattern, with: new, options: [.regularExpression, .caseInsensitive])
        }
        return s
    }

    // MARK: Write

    static func write(_ attr: NSAttributedString, as target: String, to out: URL, title: String = "") throws {
        let range = NSRange(location: 0, length: attr.length)
        switch target {
        case "txt": try attr.string.write(to: out, atomically: true, encoding: .utf8)
        case "md": try markdown(attr).write(to: out, atomically: true, encoding: .utf8)
        case "pdf": try pdf(attr, to: out)
        case "epub": try Book.epub(title: title, body: Markdown.html(markdown(attr), title: title)).write(to: out)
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
            case "doc": type = .docFormat
            case "webarchive": type = .webArchive
            default: throw Converter.Failure(message: "Unsupported text format “\(target)”")
            }
            try attr.data(from: range, documentAttributes: [.documentType: type]).write(to: out)
        }
    }

    /// A PDF with pages (US Letter, 54 pt margins), with the pictures and tables of the text.
    static func pdf(_ attr: NSAttributedString, to out: URL, wide: Bool = false) throws {
        guard attr.length > 0 else { throw Converter.Failure(message: "The document is empty") }
        var box = wide ? CGRect(x: 0, y: 0, width: 792, height: 612) : CGRect(x: 0, y: 0, width: 612, height: 792)
        let area = NSSize(width: box.width - 108, height: box.height - 108)
        guard let ctx = CGContext(out as CFURL, mediaBox: &box, nil) else { throw Converter.Failure(message: "Couldn't create the PDF") }
        let storage = NSTextStorage(attributedString: broken(fitted(attr, to: area), width: area.width)), layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        // Black on white, also when the Mac is dark.
        (NSAppearance(named: .aqua) ?? NSAppearance.currentDrawing()).performAsCurrentDrawingAppearance {
            for _ in 0..<20_000 where !Task.isCancelled {
                let page = NSTextContainer(size: area)
                page.lineFragmentPadding = 0
                layout.addTextContainer(page)
                let shown = layout.glyphRange(for: page)
                guard shown.length > 0 else { break }
                ctx.beginPDFPage(nil)
                ctx.translateBy(x: 0, y: box.height)
                ctx.scaleBy(x: 1, y: -1)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
                layout.drawBackground(forGlyphRange: shown, at: NSPoint(x: 54, y: 54))
                layout.drawGlyphs(forGlyphRange: shown, at: NSPoint(x: 54, y: 54))
                NSGraphicsContext.restoreGraphicsState()
                ctx.endPDFPage()
                if NSMaxRange(shown) >= layout.numberOfGlyphs { break }
            }
        }
        ctx.closePDF()
        try Task.checkCancellation()
    }

    /// For each line, macOS measures its whole paragraph again. With millions of letters in one (a log, a packed script) that takes many minutes, so such a paragraph is
    /// cut into its lines here.
    private static func broken(_ attr: NSAttributedString, width: CGFloat) -> NSAttributedString {
        let all = attr.string as NSString
        var cuts: [Int] = [], start = 0
        while start < all.length {
            let part = all.paragraphRange(for: NSRange(location: start, length: 0)), end = NSMaxRange(part)
            start = end
            guard part.length > 5000 else { continue }
            let style = attr.attribute(.paragraphStyle, at: part.location, effectiveRange: nil) as? NSParagraphStyle
            guard style?.textBlocks.isEmpty ?? true else { continue }       // in a table
            let room = max(width - (style?.headIndent ?? 0) + min(style?.tailIndent ?? 0, 0), 36)
            var at = part.location
            while at < end {
                let piece = NSRange(location: at, length: min(4000, end - at)), setter = CTTypesetterCreateWithAttributedString(attr.attributedSubstring(from: piece))
                var done = 0
                while done < piece.length {
                    let next = done + max(1, CTTypesetterSuggestLineBreak(setter, done, Double(room)))
                    // The last line of this piece goes on in the next one.
                    if next >= piece.length, NSMaxRange(piece) < end, done > 0 { break }
                    done = next
                    if at + done < end { cuts.append(at + done) }
                }
                at += done
            }
        }
        guard !cuts.isEmpty else { return attr }
        let text = NSMutableAttributedString(attributedString: attr)
        for cut in cuts.reversed() { text.insert(NSAttributedString(string: "\n", attributes: attr.attributes(at: cut - 1, effectiveRange: nil)), at: cut) }
        return text
    }

    /// Pictures wider or higher than the page would be cut off, or stop the text.
    private static func fitted(_ attr: NSAttributedString, to area: NSSize) -> NSAttributedString {
        let text = NSMutableAttributedString(attributedString: attr)
        attr.enumerateAttribute(.attachment, in: NSRange(location: 0, length: attr.length)) { v, range, _ in
            guard let a = v as? NSTextAttachment, let image = a.image ?? a.fileWrapper?.regularFileContents.flatMap(NSImage.init(data:)) else { return }
            let size = a.bounds.size.width > 1 ? a.bounds.size : image.size
            guard size.width > 0, size.height > 0 else { return }
            let k = min(1, area.width / size.width, area.height * 0.95 / size.height), new = NSTextAttachment()
            new.image = image
            new.bounds = CGRect(x: 0, y: 0, width: size.width * k, height: size.height * k)
            text.addAttribute(.attachment, value: new, range: range)
        }
        return text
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
