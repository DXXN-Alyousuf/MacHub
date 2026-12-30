import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// E-books: EPUB in and out, FB2 in.
enum Book {
    static let extensions: Set<String> = ["epub", "fb2"]

    /// The whole book as one web page, with its pictures inside it.
    static func html(_ url: URL) throws -> String {
        let (title, body) = url.pathExtension.lowercased() == "fb2" ? try fb2(url) : try epub(url)
        return page(title: title.isEmpty ? url.deletingPathExtension().lastPathComponent : title, body: body)
    }

    private static func page(title: String, body: String) -> String {
        """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><title>\(DataDocs.xmlEscape(title))</title>
        <style>body{font-family:Georgia,serif;max-width:680px;margin:2em auto;line-height:1.55;padding:0 1em}img{max-width:100%}</style></head>
        <body>
        \(body)
        </body></html>
        """
    }

    // MARK: EPUB in

    private final class Package: NSObject, XMLParserDelegate {
        var root = "", title = "", files: [String: (path: String, type: String)] = [:], order: [String] = []
        private var inTitle = false
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String]) {
            switch Workbook.local(e) {
            case "rootfile": if root.isEmpty { root = a["full-path"] ?? "" }
            case "title": inTitle = title.isEmpty
            case "item": if let id = a["id"], let h = a["href"] { files[id] = (h, a["media-type"] ?? "") }
            case "itemref": if let id = a["idref"] { order.append(id) }
            default: break
            }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { if inTitle { title += s } }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName q: String?) { if Workbook.local(e) == "title" { inTitle = false } }
    }

    /// "../images/a.png" as seen from "OEBPS/text/one.xhtml" → "OEBPS/images/a.png".
    static func resolve(_ ref: String, from file: String) -> String {
        let clean = ref.split(separator: "#", omittingEmptySubsequences: false).first.map(String.init) ?? ref
        var parts = clean.hasPrefix("/") ? [] : file.split(separator: "/").dropLast().map(String.init)
        for p in (clean.removingPercentEncoding ?? clean).split(separator: "/") {
            if p == ".." { if !parts.isEmpty { parts.removeLast() } } else if p != "." { parts.append(String(p)) }
        }
        return parts.joined(separator: "/")
    }

    private static func epub(_ url: URL) throws -> (String, String) {
        let zip = try ZipFile(url), pack = Package()
        if zip.has("META-INF/rights.xml") || zip.has("META-INF/sinf.xml") { throw Converter.Failure(message: "This book is locked by the shop it came from (DRM)") }
        func parse(_ name: String) throws -> Bool {
            guard let d = try zip.data(name) else { return false }
            let p = XMLParser(data: d); p.delegate = pack
            return p.parse()
        }
        guard try parse("META-INF/container.xml"), !pack.root.isEmpty, try parse(pack.root) else { throw Converter.Failure(message: "Not a readable EPUB") }
        var out = "", total = 0, seen: Set<String> = []
        for id in pack.order where seen.insert(id).inserted {
            guard out.utf8.count < 500 << 20 else { throw Converter.Failure(message: "This book is too big to open here") }
            guard let file = pack.files[id] else { continue }
            let path = resolve(file.path, from: pack.root)
            guard let text = try zip.text(path) else { continue }
            out += "<section>\n" + picturesInside(body(text)) { ref in
                let name = resolve(ref, from: path)
                guard !ref.contains(":"), let d = try? zip.data(name), total + d.count < 300 << 20 else { return nil }
                total += d.count
                return "data:\(type(name));base64,\(d.base64EncodedString())"
            } + "\n</section>\n"
        }
        guard !out.isEmpty else { throw Converter.Failure(message: "The book has no text") }
        return (pack.title.trimmingCharacters(in: .whitespacesAndNewlines), out)
    }

    static func type(_ name: String) -> String {
        ["jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png", "gif": "image/gif", "svg": "image/svg+xml", "webp": "image/webp"][(name as NSString).pathExtension.lowercased()] ?? "application/octet-stream"
    }

    /// What is between <body> and </body>, without scripts.
    static func body(_ html: String) -> String {
        var s = html
        if let open = s.range(of: #"<body[^>]*>"#, options: [.regularExpression, .caseInsensitive]) { s = String(s[open.upperBound...]) }
        if let close = s.range(of: "</body>", options: [.caseInsensitive, .backwards]) { s = String(s[..<close.lowerBound]) }
        return s.replacingOccurrences(of: #"<(script|style|iframe|object)\b[\s\S]*?(</\1>|/>)"#, with: "", options: [.regularExpression, .caseInsensitive])
    }

    /// Puts every picture into the page. One that isn't in the book is taken out: nothing is fetched from the web.
    private static func picturesInside(_ html: String, _ find: (String) -> String?) -> String {
        guard let re = try? NSRegularExpression(pattern: #"(<(?:img|image)\b[^>]*?\b(?:src|xlink:href|href)\s*=\s*)(?:"([^"]*)"|'([^']*)')"#, options: .caseInsensitive) else { return html }
        let ns = html as NSString
        var out = "", at = 0, room = 400 << 20      // the same picture can be asked for again and again
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let ref = ns.substring(with: m.range(at: 2).location == NSNotFound ? m.range(at: 3) : m.range(at: 2))
            let picture = room > 0 ? find(ref) ?? "" : ""
            room -= picture.utf8.count
            out += ns.substring(with: NSRange(location: at, length: m.range.location - at)) + ns.substring(with: m.range(at: 1)) + "\"" + picture + "\""
            at = m.range.location + m.range.length
        }
        return out + ns.substring(from: at)
    }

    // MARK: FB2 in

    private final class FictionBook: NSObject, XMLParserDelegate {
        var title = "", body = "", pictures: [String: String] = [:], isBook = false
        private var path: [String] = [], depth = 0, id = "", type = "", binary = ""
        private static let tags = ["p": "p", "emphasis": "em", "strong": "strong", "strikethrough": "del", "sub": "sub", "sup": "sup", "code": "code",
                                   "cite": "blockquote", "epigraph": "blockquote", "poem": "blockquote", "stanza": "p", "table": "table", "tr": "tr", "td": "td", "th": "th", "subtitle": "h4"]
        private var inBody: Bool { path.contains("body") }
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String]) {
            let n = Workbook.local(e)
            path.append(n)
            if path.count > 200 { p.abortParsing() }
            if n == "FictionBook" { isBook = true }
            if n == "binary" { id = a["id"] ?? ""; type = a["content-type"] ?? "image/jpeg"; binary = "" }
            guard inBody else { return }
            if n == "section" { depth += 1; body += "<section>\n" }
            if n == "title" { body += "<h\(min(depth + 1, 6))>" }
            if n == "empty-line" { body += "<br>\n" }
            if n == "image", let ref = a.first(where: { $0.key.hasSuffix("href") })?.value { body += "<img src=\"#\(DataDocs.xmlEscape(ref.replacingOccurrences(of: "#", with: "")))\">" }
            if n == "v" { return }
            if let t = Self.tags[n], !(n == "p" && path.dropLast().last == "title") { body += "<\(t)>" }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) {
            if path.last == "binary" { binary += s; return }
            if path.last == "book-title", title.isEmpty || path.contains("title-info") { title += s }
            if inBody { body += DataDocs.xmlEscape(s) }
        }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName q: String?) {
            let n = Workbook.local(e)
            defer { path.removeLast() }
            if n == "binary", type.hasPrefix("image/"), let d = Data(base64Encoded: binary, options: .ignoreUnknownCharacters) { pictures[id] = "data:\(type);base64,\(d.base64EncodedString())" }
            guard inBody else { return }
            if n == "section" { depth = max(0, depth - 1); body += "</section>\n"; return }
            if n == "title" { body += "</h\(min(depth + 1, 6))>\n"; return }
            if n == "p", path.dropLast().last == "title" { body += " "; return }
            if n == "v" { body += "<br>\n"; return }
            if let t = Self.tags[n] { body += "</\(t)>" + (["p", "blockquote", "h4"].contains(t) ? "\n" : "") }
        }
    }

    private static func fb2(_ url: URL) throws -> (String, String) {
        let r = FictionBook(), p = XMLParser(data: try Data(contentsOf: url))
        p.delegate = r
        guard p.parse(), r.isBook, !r.body.isEmpty else { throw Converter.Failure(message: "Not a readable FB2 book") }
        return (r.title, picturesInside(r.body) { r.pictures[$0.replacingOccurrences(of: "#", with: "")] })
    }

    // MARK: EPUB out

    /// An EPUB from a page's body. Every main heading starts a chapter.
    static func epub(title: String, body: String) throws -> Data {
        // EPUB is strict XML: tags without an end get one, and pictures that are in the page become files.
        var html = Self.body(body).replacingOccurrences(of: #"<(img|br|hr|col|wbr)\b([^>]*?)\s*/?>"#, with: "<$1$2/>", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "&nbsp;", with: "&#160;")
            .replacingOccurrences(of: #"</?(section|article|main|header|footer)\b[^>]*>"#, with: "", options: [.regularExpression, .caseInsensitive])      // a chapter may end inside one
        var pictures: [(name: String, data: Data)] = []
        html = picturesInside(html) { ref in
            guard ref.hasPrefix("data:image/"), let comma = ref.firstIndex(of: ","), let d = Data(base64Encoded: String(ref[ref.index(after: comma)...])) else { return nil }
            let kind = ref.dropFirst(11).prefix { $0.isLetter }, name = "image\(pictures.count + 1).\(kind == "svg" ? "svg" : String(kind))"
            pictures.append((name, d))
            return name
        }
        var chapters: [(title: String, html: String)] = []
        let ns = html as NSString, heads = (try? NSRegularExpression(pattern: #"<h[12]\b[^>]*>([\s\S]*?)</h[12]>"#, options: .caseInsensitive))?.matches(in: html, range: NSRange(location: 0, length: ns.length)) ?? []
        let cuts = heads.map(\.range.location) + [ns.length]
        let before = ns.substring(to: cuts[0])
        if heads.isEmpty || !words(before).isEmpty || before.contains("<img") { chapters.append((DataDocs.xmlEscape(title), before)) }
        for (i, h) in heads.enumerated() {
            let name = ns.substring(with: h.range(at: 1)).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            chapters.append((name, ns.substring(with: NSRange(location: cuts[i], length: cuts[i + 1] - cuts[i]))))
        }
        let esc = DataDocs.xmlEscape, id = "urn:uuid:\(UUID().uuidString.lowercased())", stamp = ISO8601DateFormatter().string(from: Date())
        func file(_ t: String, _ b: String, _ extra: String = "") -> String {
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE html>\n<html xmlns=\"http://www.w3.org/1999/xhtml\"\(extra)><head><title>\(t)</title></head><body>\n\(b)\n</body></html>\n"
        }
        var w = ZipWriter()
        w.add("mimetype", "application/epub+zip", stored: true)
        w.add("META-INF/container.xml", "<?xml version=\"1.0\"?>\n<container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>")
        for (i, c) in chapters.enumerated() {
            // Tags that don't close would make readers refuse the book: then the chapter keeps its words only.
            let plain = words("<b>\(c.title)</b>").replacingOccurrences(of: "</?p>", with: "", options: .regularExpression)
            let tries = [c.html, c.html.replacingOccurrences(of: #"</?(div|span)\b[^>]*>"#, with: "", options: [.regularExpression, .caseInsensitive])].map { file(plain, $0) }
            w.add("OEBPS/chapter\(i + 1).xhtml", tries.first { XMLParser(data: Data($0.utf8)).parse() } ?? file(plain, words(c.html)))
        }
        for p in pictures { w.add("OEBPS/" + p.name, p.data, stored: true) }
        w.add("OEBPS/nav.xhtml", file(esc(title), "<nav epub:type=\"toc\"><ol>" + chapters.enumerated().map { "<li><a href=\"chapter\($0 + 1).xhtml\">\(words($1.title).isEmpty ? "Chapter \($0 + 1)" : words($1.title).replacingOccurrences(of: "</?p>", with: "", options: .regularExpression))</a></li>" }.joined() + "</ol></nav>", " xmlns:epub=\"http://www.idpf.org/2007/ops\""))
        w.add("OEBPS/content.opf", """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">\(id)</dc:identifier><dc:title>\(esc(title))</dc:title><dc:language>en</dc:language><meta property="dcterms:modified">\(stamp)</meta></metadata><manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>\(chapters.indices.map { "<item id=\"c\($0 + 1)\" href=\"chapter\($0 + 1).xhtml\" media-type=\"application/xhtml+xml\"/>" }.joined())\(pictures.enumerated().map { "<item id=\"p\($0 + 1)\" href=\"\($1.name)\" media-type=\"\(type($1.name))\"/>" }.joined())</manifest><spine>\(chapters.indices.map { "<itemref idref=\"c\($0 + 1)\"/>" }.joined())</spine></package>
        """)
        return w.finish()
    }

    /// Only the words of a page, as paragraphs.
    static func words(_ html: String) -> String {
        html.replacingOccurrences(of: #"</(p|div|h\d|li|tr|blockquote)>|<br[^>]*>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: #"&(?!(amp|lt|gt|quot|#\d+|#x[0-9a-fA-F]+);)"#, with: "&amp;", options: .regularExpression).replacingOccurrences(of: "<", with: "&lt;")
            .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { "<p>\($0)</p>" }.joined(separator: "\n")
    }
}
