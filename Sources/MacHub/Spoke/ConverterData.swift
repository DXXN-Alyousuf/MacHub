import Foundation

/// Spreadsheets, data files, presentations, subtitles and archives. Pure Foundation: no Office needed.
enum DataDocs {
    typealias Table = [[String]]

    // MARK: Helpers

    static func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("spoke-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @discardableResult
    static func run(_ path: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard p.terminationStatus == 0 else { throw Converter.Failure(message: text.isEmpty ? "\((path as NSString).lastPathComponent) failed" : text) }
        return text
    }

    static func unzip(_ url: URL, into dir: URL) throws {
        try run("/usr/bin/ditto", ["-x", "-k", url.path, dir.path])
    }

    static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: CSV

    static func parseCSV(_ text: String, delimiter: Character) -> Table {
        var rows: Table = [], row: [String] = [], field = ""
        var quoted = false
        var chars = Array(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        if chars.first == "\u{FEFF}" { chars.removeFirst() }
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if quoted {
                if c == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" { field.append("\""); i += 1 } else { quoted = false }
                } else { field.append(c) }
            } else if c == "\"" { quoted = true }
            else if c == delimiter { row.append(field); field = "" }
            else if c == "\n" { row.append(field); rows.append(row); row = []; field = "" }
            else { field.append(c) }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }

    static func csv(_ t: Table, delimiter: String) -> String {
        t.map { row in
            row.map { f in
                f.contains(delimiter) || f.contains("\"") || f.contains("\n") ? "\"" + f.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : f
            }.joined(separator: delimiter)
        }.joined(separator: "\n") + "\n"
    }

    // MARK: XLSX read

    private final class SharedStrings: NSObject, XMLParserDelegate {
        var items: [String] = []
        private var current = ""
        private var inT = false, inPhonetic = false
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String]) {
            if e == "si" { current = "" }
            if e == "rPh" { inPhonetic = true }
            if e == "t" { inT = true }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { if inT, !inPhonetic { current += s } }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName q: String?) {
            if e == "t" { inT = false }
            if e == "rPh" { inPhonetic = false }
            if e == "si" { items.append(current) }
        }
    }

    private final class SheetParser: NSObject, XMLParserDelegate {
        let shared: [String]
        var cells: [Int: [Int: String]] = [:]
        private var row = 0, col = 0, type = "", text = "", inV = false, inT = false
        init(shared: [String]) { self.shared = shared }
        static func index(of ref: String) -> (row: Int, col: Int) {
            var c = 0, r = ""
            for ch in ref { if ch.isLetter { c = c * 26 + Int(ch.asciiValue ?? 65) - 64 } else { r.append(ch) } }
            return ((Int(r) ?? 1) - 1, c - 1)
        }
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String]) {
            if e == "c" { let ix = Self.index(of: a["r"] ?? "A1"); row = ix.row; col = ix.col; type = a["t"] ?? "n"; text = "" }
            if e == "v" { inV = true }
            if e == "t" { inT = true }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { if inV || inT { text += s } }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName q: String?) {
            if e == "v" { inV = false }
            if e == "t" { inT = false }
            if e == "c" {
                var value = text
                if type == "s", let i = Int(text), shared.indices.contains(i) { value = shared[i] }
                if type == "b" { value = text == "1" ? "TRUE" : "FALSE" }
                if !value.isEmpty { cells[row, default: [:]][col] = value }
            }
        }
    }

    private final class SheetList: NSObject, XMLParserDelegate {
        var sheets: [(name: String, rid: String)] = []
        var rels: [String: String] = [:]
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String]) {
            if e == "sheet", let n = a["name"], let r = a["r:id"] { sheets.append((n, r)) }
            if e == "Relationship", let id = a["Id"], let t = a["Target"] { rels[id] = t }
        }
    }

    /// Every sheet of a workbook as (name, rows).
    static func readXLSX(_ url: URL) throws -> [(name: String, rows: Table)] {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try unzip(url, into: dir)
        func parse(_ rel: String, _ delegate: XMLParserDelegate) -> Bool {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(rel)) else { return false }
            let p = XMLParser(data: data)
            p.delegate = delegate
            return p.parse()
        }
        let shared = SharedStrings()
        _ = parse("xl/sharedStrings.xml", shared)
        let list = SheetList()
        guard parse("xl/workbook.xml", list) else { throw Converter.Failure(message: "Not a readable .xlsx workbook") }
        _ = parse("xl/_rels/workbook.xml.rels", list)
        var out: [(String, Table)] = []
        for (i, s) in list.sheets.enumerated() {
            var target = list.rels[s.rid] ?? "worksheets/sheet\(i + 1).xml"
            if target.hasPrefix("/") { target.removeFirst() } else { target = "xl/" + target }
            let sp = SheetParser(shared: shared.items)
            guard parse(target, sp), !sp.cells.isEmpty else { continue }
            let maxRow = sp.cells.keys.max() ?? 0
            let maxCol = sp.cells.values.flatMap { $0.keys }.max() ?? 0
            let table: Table = (0...maxRow).map { r in (0...maxCol).map { c in sp.cells[r]?[c] ?? "" } }
            out.append((s.name, table))
        }
        guard !out.isEmpty else { throw Converter.Failure(message: "The workbook has no data") }
        return out
    }

    // MARK: XLSX write

    static func writeXLSX(_ t: Table, to out: URL) throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        func file(_ path: String, _ text: String) throws {
            let u = dir.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: u, atomically: true, encoding: .utf8)
        }
        let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        try file("[Content_Types].xml", head + """
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>
        """)
        try file("_rels/.rels", head + """
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
        """)
        try file("xl/workbook.xml", head + """
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>
        """)
        try file("xl/_rels/workbook.xml.rels", head + """
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/></Relationships>
        """)
        func column(_ i: Int) -> String {
            var n = i + 1, s = ""
            while n > 0 { let r = (n - 1) % 26; s = String(UnicodeScalar(65 + r)!) + s; n = (n - 1) / 26 }
            return s
        }
        var rows = ""
        for (r, row) in t.enumerated() {
            rows += "<row r=\"\(r + 1)\">"
            for (c, v) in row.enumerated() where !v.isEmpty {
                let ref = column(c) + String(r + 1)
                if let d = Double(v), v.trimmingCharacters(in: .whitespaces) == v, d.isFinite, !v.hasPrefix("0") || v == "0" || v.contains(".") {
                    rows += "<c r=\"\(ref)\"><v>\(v)</v></c>"
                } else {
                    rows += "<c r=\"\(ref)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(xmlEscape(v))</t></is></c>"
                }
            }
            rows += "</row>"
        }
        try file("xl/worksheets/sheet1.xml", head + "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>\(rows)</sheetData></worksheet>")
        try? FileManager.default.removeItem(at: out)
        try run("/usr/bin/ditto", ["-c", "-k", dir.path, out.path])
    }

    // MARK: Table → other text formats

    static func records(_ t: Table) -> [[String: String]]? {
        guard let head = t.first, head.contains(where: { !$0.isEmpty }) else { return nil }
        return t.dropFirst().map { row in
            var d: [String: String] = [:]
            for (i, h) in head.enumerated() { d[h.isEmpty ? "column\(i + 1)" : h] = i < row.count ? row[i] : "" }
            return d
        }
    }

    static func json(_ t: Table) throws -> String {
        let headers = t.first ?? []
        let objects: [[String: Any]] = (records(t) ?? []).map { rec in rec.mapValues { v in typed(v) } }
        _ = headers
        let data = try JSONSerialization.data(withJSONObject: objects, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    private static func typed(_ v: String) -> Any {
        if v == "TRUE" { return true }
        if v == "FALSE" { return false }
        if let i = Int(v), String(i) == v { return i }
        if let d = Double(v), d.isFinite, !v.hasPrefix("0") || v.hasPrefix("0.") { return d }
        return v
    }

    static func htmlTable(_ t: Table, title: String) -> String {
        var s = "<!DOCTYPE html>\n<html><head><meta charset=\"utf-8\"><title>\(xmlEscape(title))</title><style>table{border-collapse:collapse;font-family:-apple-system,Helvetica,sans-serif}td,th{border:1px solid #ccc;padding:4px 8px}th{background:#f4f4f4}</style></head><body>\n<table>\n"
        for (i, row) in t.enumerated() {
            let tag = i == 0 ? "th" : "td"
            s += "<tr>" + row.map { "<\(tag)>\(xmlEscape($0))</\(tag)>" }.joined() + "</tr>\n"
        }
        return s + "</table>\n</body></html>\n"
    }

    static func markdownTable(_ t: Table) -> String {
        guard let head = t.first else { return "" }
        func cell(_ s: String) -> String { s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ") }
        var lines = ["| " + head.map(cell).joined(separator: " | ") + " |", "|" + head.map { _ in " --- " }.joined(separator: "|") + "|"]
        for row in t.dropFirst() {
            let padded = row + Array(repeating: "", count: max(0, head.count - row.count))
            lines.append("| " + padded.prefix(head.count).map(cell).joined(separator: " | ") + " |")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func xmlTable(_ t: Table) -> String {
        let head = (t.first ?? []).enumerated().map { i, h in tagName(h.isEmpty ? "column\(i + 1)" : h) }
        var s = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<rows>\n"
        for row in t.dropFirst() {
            s += "  <row>\n"
            for (i, v) in row.enumerated() where i < head.count { s += "    <\(head[i])>\(xmlEscape(v))</\(head[i])>\n" }
            s += "  </row>\n"
        }
        return s + "</rows>\n"
    }

    static func tagName(_ s: String) -> String {
        var n = s.map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" ? String($0) : "_" }.joined()
        if n.isEmpty || n.first!.isNumber || n.first == "-" { n = "_" + n }
        return n
    }

    static func text(_ t: Table) -> String {
        let cols = t.map(\.count).max() ?? 0
        let widths = (0..<cols).map { c in min(40, t.map { c < $0.count ? $0[c].count : 0 }.max() ?? 0) }
        return t.map { row in
            (0..<cols).map { c in
                let v = c < row.count ? row[c] : ""
                return v.count >= widths[c] ? String(v.prefix(widths[c])) : v + String(repeating: " ", count: widths[c] - v.count)
            }.joined(separator: "  ").trimmingCharacters(in: .whitespaces)
        }.joined(separator: "\n") + "\n"
    }

    // MARK: Sheet conversions

    static func convertSheet(_ input: URL, _ target: String) throws -> [URL] {
        let ext = input.pathExtension.lowercased()
        let sheets: [(name: String, rows: Table)]
        if ext == "xlsx" {
            sheets = try readXLSX(input)
        } else {
            let raw = try String(contentsOf: input, encoding: .utf8)
            sheets = [("", parseCSV(raw, delimiter: ext == "tsv" ? "\t" : ","))]
        }
        var outs: [URL] = []
        for s in sheets {
            let suffix = sheets.count > 1 ? " (\(s.name))" : ""
            let out = Converter.outputURL(for: input, ext: target, suffix: suffix)
            let t = s.rows
            switch target {
            case "csv": try csv(t, delimiter: ",").write(to: out, atomically: true, encoding: .utf8)
            case "tsv": try csv(t, delimiter: "\t").write(to: out, atomically: true, encoding: .utf8)
            case "json": try json(t).write(to: out, atomically: true, encoding: .utf8)
            case "html": try htmlTable(t, title: input.deletingPathExtension().lastPathComponent).write(to: out, atomically: true, encoding: .utf8)
            case "md": try markdownTable(t).write(to: out, atomically: true, encoding: .utf8)
            case "xml": try xmlTable(t).write(to: out, atomically: true, encoding: .utf8)
            case "yaml": try Structured.yaml(Structured.object(fromJSON: json(t))).write(to: out, atomically: true, encoding: .utf8)
            case "txt": try text(t).write(to: out, atomically: true, encoding: .utf8)
            case "xlsx": try writeXLSX(t, to: out)
            default: throw Converter.Failure(message: "Can't make \(target.uppercased()) from a spreadsheet")
            }
            outs.append(out)
        }
        return outs
    }

    // MARK: Presentations (.pptx text)

    private final class SlideParser: NSObject, XMLParserDelegate {
        var paragraphs: [String] = []
        private var current = "", inT = false
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String]) {
            if e == "a:p" { current = "" }
            if e == "a:t" { inT = true }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { if inT { current += s } }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName q: String?) {
            if e == "a:t" { inT = false }
            if e == "a:p" { let t = current.trimmingCharacters(in: .whitespaces); if !t.isEmpty { paragraphs.append(t) } }
        }
    }

    static func convertSlides(_ input: URL, _ target: String) throws -> URL {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try unzip(input, into: dir)
        let slidesDir = dir.appendingPathComponent("ppt/slides")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: slidesDir.path)) ?? [])
            .filter { $0.hasPrefix("slide") && $0.hasSuffix(".xml") }
            .sorted { (Int($0.filter(\.isNumber)) ?? 0) < (Int($1.filter(\.isNumber)) ?? 0) }
        guard !names.isEmpty else { throw Converter.Failure(message: "No slides found in \(input.lastPathComponent)") }
        var slides: [[String]] = []
        for n in names {
            guard let data = try? Data(contentsOf: slidesDir.appendingPathComponent(n)) else { continue }
            let sp = SlideParser()
            let p = XMLParser(data: data)
            p.delegate = sp
            p.parse()
            slides.append(sp.paragraphs)
        }
        let out = Converter.outputURL(for: input, ext: target)
        let result: String
        switch target {
        case "txt":
            result = slides.enumerated().map { "Slide \($0.offset + 1)\n" + $0.element.joined(separator: "\n") }.joined(separator: "\n\n") + "\n"
        case "md":
            result = slides.enumerated().map { i, s in
                "## Slide \(i + 1)\n\n" + s.enumerated().map { $0.offset == 0 ? "**\($0.element)**" : "- \($0.element)" }.joined(separator: "\n")
            }.joined(separator: "\n\n") + "\n"
        case "html":
            result = "<!DOCTYPE html>\n<html><head><meta charset=\"utf-8\"><title>\(xmlEscape(input.deletingPathExtension().lastPathComponent))</title></head><body>\n"
                + slides.enumerated().map { i, s in
                    "<section><h2>Slide \(i + 1)</h2>\n" + s.map { "<p>\(xmlEscape($0))</p>" }.joined(separator: "\n") + "\n</section>"
                }.joined(separator: "\n") + "\n</body></html>\n"
        case "json":
            let obj = slides.enumerated().map { ["slide": $0.offset + 1, "text": $0.element] as [String: Any] }
            result = String(decoding: try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self) + "\n"
        default: throw Converter.Failure(message: "Can't make \(target.uppercased()) from a presentation")
        }
        try result.write(to: out, atomically: true, encoding: .utf8)
        return out
    }

    // MARK: Subtitles

    static func convertSubtitle(_ input: URL, _ target: String) throws -> URL {
        let raw = try String(contentsOf: input, encoding: .utf8).replacingOccurrences(of: "\r\n", with: "\n")
        let out = Converter.outputURL(for: input, ext: target)
        let time = #"\d{1,2}:\d{2}:\d{2}[,.]\d{3}\s+-->"#
        var cues: [(time: String, text: [String])] = []
        for block in raw.components(separatedBy: "\n\n") {
            let lines = block.components(separatedBy: "\n").filter { !$0.isEmpty }
            guard let ti = lines.firstIndex(where: { $0.range(of: time, options: .regularExpression) != nil }) else { continue }
            cues.append((lines[ti], Array(lines[(ti + 1)...])))
        }
        guard !cues.isEmpty else { throw Converter.Failure(message: "No subtitles found in \(input.lastPathComponent)") }
        var text: String
        switch target {
        case "vtt":
            text = "WEBVTT\n\n" + cues.map { $0.time.replacingOccurrences(of: ",", with: ".") + "\n" + $0.text.joined(separator: "\n") }.joined(separator: "\n\n") + "\n"
        case "srt":
            text = cues.enumerated().map { "\($0.offset + 1)\n" + $0.element.time.replacingOccurrences(of: ".", with: ",") + "\n" + $0.element.text.joined(separator: "\n") }
                .joined(separator: "\n\n") + "\n"
        case "txt":
            text = cues.map { $0.text.joined(separator: " ") }.joined(separator: "\n") + "\n"
        default: throw Converter.Failure(message: "Can't make \(target.uppercased()) from subtitles")
        }
        try text.write(to: out, atomically: true, encoding: .utf8)
        return out
    }

    // MARK: Archives

    static func extract(_ input: URL) throws -> URL {
        let name = input.deletingPathExtension().lastPathComponent.replacingOccurrences(of: ".tar", with: "")
        let dir = Converter.uniqueURL(dir: input.deletingLastPathComponent(), base: name + " (converted)", ext: "")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            switch input.pathExtension.lowercased() {
            case "zip": try run("/usr/bin/ditto", ["-x", "-k", input.path, dir.path])
            case "gz" where !input.lastPathComponent.lowercased().hasSuffix(".tar.gz"):
                // Unpacked in place: reading the output as text would damage anything that isn't text.
                let copy = dir.appendingPathComponent(name + ".gz")
                try FileManager.default.copyItem(at: input, to: copy)
                try run("/usr/bin/gunzip", [copy.path])
            default: try run("/usr/bin/tar", ["-xf", input.path, "-C", dir.path])
            }
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
        return dir
    }
}

// MARK: - JSON / plist / YAML / XML

enum Structured {
    static func object(fromJSON text: String) throws -> Any {
        guard let data = text.data(using: .utf8) else { throw Converter.Failure(message: "Not valid JSON") }
        return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    static func load(_ input: URL) throws -> Any {
        let data = try Data(contentsOf: input)
        if input.pathExtension.lowercased() == "plist" {
            return jsonSafe(try PropertyListSerialization.propertyList(from: data, options: [], format: nil))
        }
        do { return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) }
        catch { throw Converter.Failure(message: "\(input.lastPathComponent) isn't valid JSON") }
    }

    /// Plists can hold dates and binary data, which JSON can't: turn them into strings.
    static func jsonSafe(_ v: Any) -> Any {
        switch v {
        case let d as [String: Any]: return d.mapValues(jsonSafe)
        case let a as [Any]: return a.map(jsonSafe)
        case let d as Date: return ISO8601DateFormatter().string(from: d)
        case let d as Data: return d.base64EncodedString()
        default: return v
        }
    }

    static func convert(_ input: URL, _ target: String) throws -> URL {
        let value = try load(input)
        let out = Converter.outputURL(for: input, ext: target)
        switch target {
        case "json":
            try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]).write(to: out)
        case "txt":
            try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]).write(to: out)
        case "yaml":
            try yaml(value).write(to: out, atomically: true, encoding: .utf8)
        case "plist":
            let clean = stripNulls(value)
            try PropertyListSerialization.data(fromPropertyList: clean, format: .xml, options: 0).write(to: out)
        case "xml":
            try xml(value).write(to: out, atomically: true, encoding: .utf8)
        case "csv", "tsv":
            try DataDocs.csv(try table(value), delimiter: target == "tsv" ? "\t" : ",").write(to: out, atomically: true, encoding: .utf8)
        default: throw Converter.Failure(message: "Can't make \(target.uppercased()) from this data file")
        }
        return out
    }

    static func stripNulls(_ v: Any) -> Any {
        switch v {
        case let d as [String: Any]: return d.filter { !($0.value is NSNull) }.mapValues(stripNulls)
        case let a as [Any]: return a.filter { !($0 is NSNull) }.map(stripNulls)
        default: return v
        }
    }

    static func table(_ v: Any) throws -> DataDocs.Table {
        var rows: [Any]
        if let a = v as? [Any] { rows = a }
        else if let d = v as? [String: Any], d.count == 1, let a = d.values.first as? [Any] { rows = a }
        else { throw Converter.Failure(message: "The JSON isn't a list of records") }
        if rows.allSatisfy({ $0 is [Any] }) { return rows.map { ($0 as! [Any]).map(cell) } }
        var headers: [String] = []
        for r in rows { if let d = r as? [String: Any] { for k in d.keys.sorted() where !headers.contains(k) { headers.append(k) } } }
        guard !headers.isEmpty else { throw Converter.Failure(message: "The JSON isn't a list of records") }
        var t: DataDocs.Table = [headers]
        for r in rows { let d = (r as? [String: Any]) ?? [:]; t.append(headers.map { d[$0].map(cell) ?? "" }) }
        return t
    }

    private static func cell(_ v: Any) -> String {
        switch v {
        case is NSNull: return ""
        case let s as String: return s
        case let n as NSNumber: return CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "true" : "false") : n.stringValue
        default:
            let d = (try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])) ?? Data()
            return String(decoding: d, as: UTF8.self)
        }
    }

    // MARK: YAML

    static func yaml(_ v: Any, indent: Int = 0) -> String {
        let pad = String(repeating: "  ", count: indent)
        switch v {
        case let d as [String: Any]:
            if d.isEmpty { return "{}\n" }
            return d.keys.sorted().map { k in
                let val = d[k]!
                if let sub = val as? [String: Any], !sub.isEmpty { return "\(pad)\(key(k)):\n" + yaml(sub, indent: indent + 1) }
                if let arr = val as? [Any], !arr.isEmpty { return "\(pad)\(key(k)):\n" + yaml(arr, indent: indent + 1) }
                return "\(pad)\(key(k)): \(scalar(val))\n"
            }.joined()
        case let a as [Any]:
            if a.isEmpty { return "[]\n" }
            return a.map { item in
                if let sub = item as? [String: Any], !sub.isEmpty {
                    let inner = yaml(sub, indent: indent + 1)
                    return "\(pad)- " + inner.dropFirst((indent + 1) * 2)
                }
                if let arr = item as? [Any], !arr.isEmpty { return "\(pad)-\n" + yaml(arr, indent: indent + 1) }
                return "\(pad)- \(scalar(item))\n"
            }.joined()
        default:
            return scalar(v) + "\n"
        }
    }

    private static func key(_ k: String) -> String { needsQuotes(k) ? quote(k) : k }

    private static func scalar(_ v: Any) -> String {
        switch v {
        case is NSNull: return "null"
        case let d as [String: Any]: return d.isEmpty ? "{}" : "{}"
        case let a as [Any]: return a.isEmpty ? "[]" : "[]"
        case let s as String: return needsQuotes(s) ? quote(s) : s
        case let n as NSNumber: return CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "true" : "false") : n.stringValue
        default: return quote("\(v)")
        }
    }

    private static func needsQuotes(_ s: String) -> Bool {
        if s.isEmpty || s != s.trimmingCharacters(in: .whitespaces) { return true }
        if ["true", "false", "null", "yes", "no", "on", "off", "~"].contains(s.lowercased()) { return true }
        if Double(s) != nil { return true }
        if s.contains(": ") || s.contains(" #") || s.contains("\n") || s.contains("\"") || s.contains("\t") { return true }
        return "-?:,[]{}#&*!|>'\"%@`".contains(s.first!)
    }

    private static func quote(_ s: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [s], options: [.withoutEscapingSlashes])) ?? Data()
        var t = String(decoding: data, as: UTF8.self)
        t.removeFirst(); t.removeLast()
        return t
    }

    // MARK: XML

    static func xml(_ v: Any) -> String {
        func node(_ name: String, _ value: Any, _ depth: Int) -> String {
            let pad = String(repeating: "  ", count: depth)
            switch value {
            case let d as [String: Any]:
                return "\(pad)<\(name)>\n" + d.keys.sorted().map { node(DataDocs.tagName($0), d[$0]!, depth + 1) }.joined() + "\(pad)</\(name)>\n"
            case let a as [Any]:
                return "\(pad)<\(name)>\n" + a.map { node("item", $0, depth + 1) }.joined() + "\(pad)</\(name)>\n"
            default:
                return "\(pad)<\(name)>\(DataDocs.xmlEscape(cell(value)))</\(name)>\n"
            }
        }
        return "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" + node("root", v, 0)
    }
}
