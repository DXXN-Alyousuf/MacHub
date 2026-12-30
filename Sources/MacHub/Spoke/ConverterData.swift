import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Spreadsheets, data files, presentations, subtitles and archives. Pure Foundation: no Office needed.
enum DataDocs {
    typealias Table = [[String]]

    // MARK: Helpers

    /// A folder of our own. `beside` puts it on the same disk as that file, so what is made in it can be moved there at once.
    static func tempDir(beside: URL? = nil) throws -> URL {
        if let beside, let d = try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: beside, create: true) { return d }
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("spoke-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @discardableResult
    static func run(_ path: String, _ args: [String], in dir: URL? = nil) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        if let dir { p.currentDirectoryURL = dir }
        let pipe = Pipe()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = pipe
        p.standardError = pipe
        // Read on the side, so that a tool with much to say never has to wait, and this thread sees when the work is stopped.
        let said = MediaDocs.Box(Data()), read = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async { said.value = pipe.fileHandleForReading.readDataToEndOfFile(); read.signal() }
        do { try finish(p) } catch { try? pipe.fileHandleForWriting.close(); throw error }
        read.wait()
        let text = String(decoding: said.value, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard p.terminationStatus == 0 else {
            throw Converter.Failure(message: text.isEmpty ? "\((path as NSString).lastPathComponent) failed" : String(text.prefix(300)))
        }
        return text
    }

    /// Starts `p` and waits for its end. It is stopped when the task is cancelled, or after `limit` seconds.
    static func finish(_ p: Process, limit: Double = .infinity) throws {
        let ended = DispatchSemaphore(value: 0), start = Date()
        p.terminationHandler = { _ in ended.signal() }
        try p.run()
        while ended.wait(timeout: .now() + 0.25) == .timedOut {
            let stopped = Task.isCancelled
            guard stopped || Date().timeIntervalSince(start) > limit else { continue }
            kill(p.processIdentifier, SIGKILL)
            ended.wait()
            throw stopped ? CancellationError() as Error : Converter.Failure(message: "\((p.executableURL?.lastPathComponent ?? "The tool")) didn't come to an end")
        }
    }

    static func unzip(_ url: URL, into dir: URL) throws {
        try run("/usr/bin/ditto", ["-x", "-k", url.path, dir.path])
    }

    static func xmlEscape(_ s: String) -> String {
        // XML has no way to write most control characters: one of them would make the whole file unreadable.
        String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.value >= 32 || $0 == "\n" || $0 == "\t" || $0 == "\r" }))
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// 3.0 → "3", 0.1 + 0.2 → "0.3".
    static func plain(_ d: Double) -> String {
        d == d.rounded() && d.magnitude < 1e15 ? String(format: "%.0f", d == 0 ? 0 : d) : String(format: "%.15g", d)
    }

    /// What a spreadsheet may keep as a number. Phone numbers, "007" and card numbers (over 15 digits) would lose digits, so they stay text.
    static func isNumber(_ s: String) -> Bool {
        s.utf8.count < 32 && s.range(of: #"^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][-+]?[0-9]{1,3})?$"#, options: .regularExpression) != nil
            && s.prefix { $0 != "e" && $0 != "E" }.filter(\.isNumber).count <= 15 && Double(s)?.isFinite == true
    }

    // MARK: CSV

    /// A field may hold anything between quotes. A quote further on, as in 5" nail, is a letter like any other, and so is one that is never closed.
    /// `each` hears about every row: its bytes in the file with the line break, and which fields stood in quotes.
    static func parseCSV(_ text: String, delimiter: Character, each: ((ArraySlice<UInt8>, [Bool]) -> Void)? = nil) -> Table {
        let b = Array(text.utf8), cut = delimiter.utf8.first!
        var rows: Table = [], row: [String] = [], quotes: [Bool] = []
        var i = b.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0, start = i

        /// The field that opens here, and the place after its last quote.
        func quoted() -> (String, Int)? {
            var j = i + 1, field: [UInt8] = []
            while j < b.count {
                if b[j] == 34 {
                    guard j + 1 < b.count, b[j + 1] == 34 else { return (String(decoding: field, as: UTF8.self), j + 1) }
                    j += 1
                }
                if b[j] == 13 { if j + 1 == b.count || b[j + 1] != 10 { field.append(10) } } else { field.append(b[j]) }
                j += 1
            }
            return nil
        }
        func endRow() { rows.append(row); each?(b[start..<i], quotes); row = []; quotes = []; start = i }

        while i < b.count {
            var field = ""
            let inQuotes = b[i] == 34 ? quoted() : nil
            if let q = inQuotes { (field, i) = q }
            let from = i
            while i < b.count, b[i] != cut, b[i] != 10, b[i] != 13 { i += 1 }
            if i > from { field += String(decoding: b[from..<i], as: UTF8.self) }
            row.append(field)
            quotes.append(inQuotes != nil)
            if i == b.count { endRow(); break }
            if b[i] == cut {
                i += 1
                if i == b.count { row.append(""); quotes.append(false); endRow() }
                continue
            }
            i += b[i] == 13 && i + 1 < b.count && b[i + 1] == 10 ? 2 : 1
            endRow()
        }
        return rows
    }

    /// `quoted`: columns that get quotes even where they need none.
    static func csv(row: [String], delimiter: String, quoted: [Bool] = []) -> String {
        let cut = delimiter.utf8.first!
        return row.enumerated().map { i, f in
            (quoted.indices.contains(i) && quoted[i]) || f.utf8.contains { $0 == cut || $0 == 34 || $0 == 10 || $0 == 13 } ? "\"" + f.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : f
        }.joined(separator: delimiter)
    }

    static func csv(_ t: Table, delimiter: String) -> String { t.map { csv(row: $0, delimiter: delimiter) + "\n" }.joined() }

    // MARK: XLSX write

    static func writeXLSX(_ sheets: [(name: String, rows: Table)]) -> Data {
        let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n", all = sheets.indices.map { $0 + 1 }
        var used: Set<String> = []
        /// Excel wants short names, each only once, without some signs.
        func title(_ name: String, _ i: Int) -> String {
            var t = String(name.map { "[]:*?/\\".contains($0) ? "-" : $0 }.prefix(28)).trimmingCharacters(in: CharacterSet(charactersIn: "' "))
            if t.isEmpty { t = "Sheet\(i)" }
            if !used.insert(t.lowercased()).inserted { t += " \(i)"; used.insert(t.lowercased()) }
            return t
        }
        var w = ZipWriter()
        w.add("[Content_Types].xml", head + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/>"
            + all.map { "<Override PartName=\"/xl/worksheets/sheet\($0).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>" }.joined() + "</Types>")
        w.add("_rels/.rels", head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>")
        w.add("xl/workbook.xml", head + "<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"><sheets>"
            + all.map { "<sheet name=\"\(xmlEscape(title(sheets[$0 - 1].name, $0)))\" sheetId=\"\($0)\" r:id=\"rId\($0)\"/>" }.joined() + "</sheets></workbook>")
        w.add("xl/_rels/workbook.xml.rels", head + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            + all.map { "<Relationship Id=\"rId\($0)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\($0).xml\"/>" }.joined() + "</Relationships>")
        for (i, sheet) in sheets.enumerated() {
            let columns = (0..<(sheet.rows.map(\.count).max() ?? 0)).map(Workbook.column)
            var rows = ""
            for (r, row) in sheet.rows.enumerated() {
                rows += "<row r=\"\(r + 1)\">"
                for (c, v) in row.enumerated() where !v.isEmpty {
                    let ref = columns[c] + String(r + 1)
                    rows += isNumber(v) ? "<c r=\"\(ref)\"><v>\(v)</v></c>" : "<c r=\"\(ref)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(xmlEscape(v))</t></is></c>"
                }
                rows += "</row>"
            }
            w.add("xl/worksheets/sheet\(i + 1).xml", head + "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>\(rows)</sheetData></worksheet>")
        }
        return w.finish()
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
        s += htmlRows(t)
        return s + "</table>\n</body></html>\n"
    }

    private static func htmlRows(_ t: Table) -> String {
        var s = ""
        for (i, row) in t.enumerated() {
            let tag = i == 0 ? "th" : "td"
            s += "<tr>"
            for v in row { s += "<\(tag)>\(xmlEscape(v).replacingOccurrences(of: "\n", with: "<br>"))</\(tag)>" }
            s += "</tr>\n"
        }
        return s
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
        let all = try Workbook.read(input).sheets.map { (name: $0.name, rows: $0.rows) }
        #if canImport(AppKit)
        if target == "pdf" {
            let filled = all.filter { !$0.rows.isEmpty }
            guard filled.reduce(0, { $0 + $1.rows.count * ($1.rows.first?.count ?? 0) }) <= 60_000 else { throw Converter.Failure(message: "This sheet is too big for a PDF. Try CSV or Excel") }
            let page = filled.map { ($0.name.isEmpty ? "" : "<h3>\(xmlEscape($0.name))</h3>") + "<table>\(htmlRows($0.rows))</table>" }.joined(separator: "<br>")
            let wide = (filled.map { $0.rows.first?.count ?? 0 }.max() ?? 0) > 6, out = Converter.outputURL(for: input, ext: "pdf")
            let text = try Converter.onMain { try TextDocs.attributed(fromHTML: "<html><head><style>body{font:9px Helvetica}td,th{border:1px solid #bbb;padding:3px}</style></head><body>\(page)</body></html>") }
            try TextDocs.pdf(text, to: out, wide: wide)
            return [out]
        }
        #endif
        if target == "xlsx" || target == "ods" {      // these keep all the sheets in one file
            let out = Converter.outputURL(for: input, ext: target)
            try (target == "ods" ? OpenSheet.write(all) : writeXLSX(all)).write(to: out)
            return [out]
        }
        let filled = all.filter { !$0.rows.isEmpty }, sheets = filled.isEmpty ? Array(all.prefix(1)) : filled
        var outs: [URL] = []
        for s in sheets {
            let suffix = sheets.count > 1 ? " (\(s.name.map { "/:".contains($0) ? "-" : String($0) }.joined()))" : ""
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
            default: throw Converter.Failure(message: "Can't make \(target.uppercased()) from a spreadsheet")
            }
            outs.append(out)
        }
        return outs
    }

    // MARK: Presentations (.pptx and .odp text)

    private final class SlideParser: NSObject, XMLParserDelegate {
        var paragraphs: [String] = [], pages: [[String]] = []
        private var current = "", inT = false, inNotes = false
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String]) {
            if e == "a:p" { current = "" }
            if e == "a:t" { inT = true }
            if e == "draw:page" { paragraphs = [] }
            if e == "presentation:notes" { inNotes = true }
            if e == "text:p", !inNotes { current = ""; inT = true }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { if inT { current += s } }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName q: String?) {
            if e == "draw:page" { pages.append(paragraphs) }
            if e == "presentation:notes" { inNotes = false }
            if e == "a:t" || e == "text:p" { inT = false }
            if e == "a:p" || (e == "text:p" && !inNotes) { let t = current.trimmingCharacters(in: .whitespaces); if !t.isEmpty { paragraphs.append(t) } }
        }
    }

    static func slideText(_ input: URL) throws -> [[String]] {
        let zip = try ZipFile(input)
        func read(_ name: String) throws -> SlideParser {
            let sp = SlideParser(), p = XMLParser(data: try zip.data(name) ?? Data())
            p.delegate = sp
            _ = p.parse()
            return sp
        }
        if zip.has("content.xml") { return try read("content.xml").pages }      // OpenDocument keeps all slides in one file
        let names = zip.entries.map(\.name).filter { $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") }
            .sorted { (Int($0.filter(\.isNumber)) ?? 0) < (Int($1.filter(\.isNumber)) ?? 0) }
        guard !names.isEmpty else { throw Converter.Failure(message: "No slides found in \(input.lastPathComponent)") }
        return try names.map { try read($0).paragraphs }
    }

    static func convertSlides(_ input: URL, _ target: String) throws -> URL {
        let slides = try slideText(input)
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
        let text = try Subtitles(try TextFile.read(input), ext: input.pathExtension.lowercased()).write(target)
        let out = Converter.outputURL(for: input, ext: target)
        try text.write(to: out, atomically: true, encoding: .utf8)
        return out
    }

}

// MARK: - JSON / plist / YAML / XML

enum Structured {
    static func isBool(_ n: NSNumber) -> Bool {
        #if canImport(Darwin)
        CFGetTypeID(n) == CFBooleanGetTypeID()
        #else
        String(cString: n.objCType) == "c"
        #endif
    }

    static func object(fromJSON text: String) throws -> Any {
        guard let data = text.data(using: .utf8) else { throw Converter.Failure(message: "Not valid JSON") }
        return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    /// Data files, and what each can become.
    static let extensions: Set<String> = ["json", "plist", "yaml", "yml", "toml", "ini", "cfg", "xml", "jsonl", "ndjson", "geojson", "ics", "vcf", "webmanifest", "ipynb"]

    static func load(_ input: URL) throws -> Any {
        let value = try read(input)
        guard !isDeeper(value, than: 128) else { throw Converter.Failure(message: "\(input.lastPathComponent) is nested too deeply") }
        return jsonSafe(value)
    }

    /// Everything here works its way in level by level, and a file can be made to have more of them than there is room for.
    private static func isDeeper(_ v: Any, than levels: Int) -> Bool {
        if levels < 0 { return true }
        if let d = v as? [String: Any] { return d.values.contains { isDeeper($0, than: levels - 1) } }
        if let a = v as? [Any] { return a.contains { isDeeper($0, than: levels - 1) } }
        return false
    }

    private static func read(_ input: URL) throws -> Any {
        let data = try Data(contentsOf: input), ext = input.pathExtension.lowercased()
        func text() -> String { TextFile.decode(data).text }
        switch ext {
        case "plist": return try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        case "yaml", "yml": return try YAML.parse(text())
        case "toml": return try TOML.parse(text())
        case "ini", "cfg": return try DataFormats.ini(text())
        case "xml": return try DataFormats.xml(data)
        case "jsonl", "ndjson": return try DataFormats.jsonLines(text())
        case "ics", "vcf": return try DataFormats.cards(text())
        default:
            do { return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) }
            catch { throw Converter.Failure(message: "\(input.lastPathComponent) isn't valid JSON") }
        }
    }

    /// Plists can hold dates, binary data and references, and numbers can be endless. JSON has none of these: they become strings.
    static func jsonSafe(_ v: Any) -> Any {
        switch v {
        case let d as [String: Any]: return d.mapValues(jsonSafe)
        case let a as [Any]: return a.map(jsonSafe)
        case let d as Date: return ISO8601DateFormatter().string(from: d)
        case let d as Data: return d.base64EncodedString()
        case let n as NSNumber: return n.doubleValue.isFinite ? v : "\(n)"
        case is String, is NSNull: return v
        default: return "\(v)"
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
        case "toml":
            try TOML.write(value).write(to: out, atomically: true, encoding: .utf8)
        case "ini":
            try DataFormats.ini(from: value).write(to: out, atomically: true, encoding: .utf8)
        case "jsonl":
            try ((value as? [Any]) ?? [value]).map { String(decoding: try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]), as: UTF8.self) + "\n" }
                .joined().write(to: out, atomically: true, encoding: .utf8)
        case "xlsx":
            try DataDocs.writeXLSX([("", try table(value))]).write(to: out)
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
        else { throw Converter.Failure(message: "This file isn't a list of records") }
        if rows.allSatisfy({ $0 is [Any] }) { return rows.map { ($0 as! [Any]).map(cell) } }
        var headers: [String] = []
        for r in rows { if let d = r as? [String: Any] { for k in d.keys.sorted() where !headers.contains(k) { headers.append(k) } } }
        guard !headers.isEmpty else { throw Converter.Failure(message: "This file isn't a list of records") }
        var t: DataDocs.Table = [headers]
        for r in rows { let d = (r as? [String: Any]) ?? [:]; t.append(headers.map { d[$0].map(cell) ?? "" }) }
        return t
    }

    static func cell(_ v: Any) -> String {
        switch v {
        case is NSNull: return ""
        case let s as String: return s
        case let n as NSNumber: return isBool(n) ? (n.boolValue ? "true" : "false") : n.stringValue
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
        case let n as NSNumber: return isBool(n) ? (n.boolValue ? "true" : "false") : n.stringValue
        default: return quote("\(v)")
        }
    }

    private static func needsQuotes(_ s: String) -> Bool {
        if s.isEmpty || s != s.trimmingCharacters(in: .whitespaces) { return true }
        if ["true", "false", "null", "yes", "no", "on", "off", "~"].contains(s.lowercased()) { return true }
        if s.first!.isNumber || "+-.".contains(s.first!) { return true }      // 12:30 and 2026-01-02 would be read as a number and a date
        if s.contains(": ") || s.hasSuffix(":") || s.contains(" #") || s.contains("\n") || s.contains("\"") || s.contains("\t") { return true }
        return "-?:,[]{}#&*!|>'\"%@`".contains(s.first!)
    }

    static func quote(_ s: String) -> String {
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
