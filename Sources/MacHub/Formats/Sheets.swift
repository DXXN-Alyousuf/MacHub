import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Workbooks: Excel (.xlsx, .xlsm and old .xls) and OpenDocument (.ods). Pure Foundation: no Office needed.
struct Workbook {
    struct Cell: Hashable { var row: Int, col: Int }
    struct Sheet {
        var name: String
        var rows: DataDocs.Table
        /// Formulas by cell. Their values are shown, but editing one would break the sheet's sums.
        var formulas: [Cell: String] = [:]
        /// The first rows of tables: Excel calls the file damaged when one no longer matches the table's own list of names.
        var headers: Set<Cell> = []
        /// Cells that Excel shows as a date, as `rows` does too.
        var dates: Set<Cell> = []
        /// Cells that hold words although they look like numbers, such as part numbers.
        var words: Set<Cell> = []
        /// Where the sheet is inside the .xlsx.
        var path = ""
    }
    var sheets: [Sheet]
    var date1904 = false

    static let excel: Set<String> = ["xlsx", "xlsm", "xltx", "xltm"]

    static func read(_ url: URL) throws -> Workbook {
        let ext = url.pathExtension.lowercased()
        let book: Workbook
        switch ext {
        case "ods", "ots": book = try OpenSheet.read(url)
        case "xls", "xlt": book = try OldExcel.read(url)
        case _ where excel.contains(ext): book = try readExcel(Data(contentsOf: url, options: .mappedIfSafe))
        default:
            let text = try TextFile.read(url)
            book = Workbook(sheets: [Sheet(name: "", rows: DataDocs.parseCSV(text, delimiter: delimiter(ext, text)))])
        }
        guard !book.sheets.isEmpty else { throw Converter.Failure(message: "The workbook has no data") }
        return book
    }

    /// Many programs save "CSV" with semicolons: the first line shows which it is.
    static func delimiter(_ ext: String, _ text: String) -> Character {
        if ext == "tsv" || ext == "tab" { return "\t" }
        let line = text.prefix(4096).prefix { !$0.isNewline }
        func count(_ c: Character) -> Int { line.filter { $0 == c }.count }
        if count(",") > 0 { return count(";") > count(",") ? ";" : "," }
        return count(";") > 0 ? ";" : count("\t") > 0 ? "\t" : ","
    }

    /// How many cells all sheets of a workbook may have together.
    static let mostCells = 8_000_000
    static let tooBig = Converter.Failure(message: "This sheet is too big to open here")

    /// Cells by place → a full table. A single cell far away must not make a table of billions. `room` is how many more cells there may be.
    static func table(_ cells: [Int: [Int: String]], room: inout Int) throws -> DataDocs.Table {
        guard let lastRow = cells.keys.max(), let lastCol = cells.values.compactMap({ $0.keys.max() }).max() else { return [] }
        guard lastRow < 1_048_576, lastCol < 16_384, (lastRow + 1) * (lastCol + 1) <= room else { throw tooBig }
        room -= (lastRow + 1) * (lastCol + 1)
        let blank = Array(repeating: "", count: lastCol + 1)      // one for all the empty rows
        return (0...lastRow).map { r in
            guard let row = cells[r] else { return blank }
            return (0...lastCol).map { row[$0] ?? "" }
        }
    }

    /// What was typed into a cell, the way a workbook keeps it. "1,5" is a number where people write it so, and sums would leave it out as a word.
    static func typed(_ text: String, date: Bool, locale: Locale = .current) -> String {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return text }
        if date {
            if serial(t, date1904: false) != nil { return t }
            for style in [DateFormatter.Style.short, .medium, .long] {
                for time in [DateFormatter.Style.none, .short, .medium] {
                    let f = DateFormatter()
                    f.locale = locale; f.timeZone = TimeZone(identifier: "UTC"); f.isLenient = false
                    f.dateStyle = style; f.timeStyle = time
                    if let d = f.date(from: t) { return formatter(time == .none ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm:ss").string(from: d) }
                }
            }
        }
        if DataDocs.isNumber(t), let d = Double(t) { return DataDocs.plain(d) }
        var s = t, share = false
        if s.hasSuffix("%") { share = true; s = s.dropLast().trimmingCharacters(in: .whitespaces) }
        let point = locale.decimalSeparator ?? ".", group = locale.groupingSeparator ?? ","
        func safe(_ s: String) -> String { NSRegularExpression.escapedPattern(for: s) }
        let space = group.allSatisfy(\.isWhitespace) ? "[ \u{A0}\u{202F}]" : group == "’" ? "[’']" : safe(group)
        if s.range(of: "^-?[1-9][0-9]{0,2}(\(space)[0-9]{3})+(\(safe(point))[0-9]+)?$", options: .regularExpression) != nil {
            s = s.replacingOccurrences(of: space, with: "", options: .regularExpression).replacingOccurrences(of: point, with: ".")
        } else if s.range(of: "^-?(0|[1-9][0-9]*)\(safe(point))[0-9]+$", options: .regularExpression) != nil { s = s.replacingOccurrences(of: point, with: ".") }
        guard DataDocs.isNumber(s), let d = Double(s) else { return text }
        return DataDocs.plain(share ? d / 100 : d)
    }

    // MARK: Dates

    private static let day = 86_400.0
    private static func formatter(_ f: String) -> DateFormatter {
        let d = DateFormatter()
        d.locale = Locale(identifier: "en_US_POSIX"); d.timeZone = TimeZone(identifier: "UTC"); d.dateFormat = f
        return d
    }

    /// Excel counts days from 1900 (or 1904 in old Mac files).
    static func date(_ serial: Double, date1904: Bool) -> String? {
        guard serial.isFinite, serial >= 0, serial < 2_958_466 else { return nil }
        if serial < 1 { return formatter("HH:mm:ss").string(from: Date(timeIntervalSince1970: (serial * day).rounded())) }
        // Excel thinks 1900 was a leap year, so days before 1 March 1900 are off by one.
        let days = date1904 ? serial - 24_107 : serial - 25_569 + (serial < 60 ? 1 : 0)
        let d = Date(timeIntervalSince1970: (days * day).rounded())
        return formatter(serial == serial.rounded(.down) ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm:ss").string(from: d)
    }

    static func serial(_ text: String, date1904: Bool) -> Double? {
        for f in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            if let d = formatter(f).date(from: text) {
                let days = d.timeIntervalSince1970 / day + (date1904 ? 24_107 : 25_569)
                return !date1904 && days < 61 ? days - 1 : days
            }
        }
        for f in ["HH:mm:ss", "HH:mm"] {
            if let d = formatter(f).date(from: "\(text)") { return (d.timeIntervalSince1970 / day).truncatingRemainder(dividingBy: 1).magnitude }
        }
        return nil
    }

    /// Whether a number format shows a date: a d, m, y, h or s outside quotes, brackets and escapes.
    static func isDate(format: String) -> Bool {
        var plain = format.replacingOccurrences(of: #""[^"]*"|\[[^\]]*\]|\\.|_."#, with: "", options: .regularExpression)
        plain = plain.replacingOccurrences(of: "General", with: "", options: .caseInsensitive)
        return plain.lowercased().contains { "dmyhs".contains($0) }
    }

    // MARK: .xlsx

    /// Numbers as people write them. Excel stores 0.1 + 0.2 with all its digits.
    static func number(_ s: String) -> String {
        guard s.count > 15 || s.contains("E") || s.contains("e"), let d = Double(s), d.isFinite, d.magnitude < 1e15, d == 0 || d.magnitude > 1e-9 else { return s }
        return DataDocs.plain(d)
    }

    static func readExcel(_ data: Data) throws -> Workbook {
        let zip = try ZipFile(data: data)
        func parse(_ name: String, _ delegate: XMLParserDelegate) throws -> Bool {
            guard let data = try zip.data(name) else { return false }
            let p = XMLParser(data: data)
            p.delegate = delegate
            return p.parse()
        }
        let shared = SharedStrings(), list = SheetList(), styles = Styles()
        _ = try parse("xl/sharedStrings.xml", shared)
        _ = try parse("xl/styles.xml", styles)
        guard try parse("xl/workbook.xml", list) else { throw Converter.Failure(message: "Not a readable Excel workbook") }
        _ = try parse("xl/_rels/workbook.xml.rels", list)
        var out: [Sheet] = [], room = mostCells, seen: Set<String> = []
        for (i, s) in list.sheets.enumerated() {
            var path = list.rels[s.rid] ?? "worksheets/sheet\(i + 1).xml"
            if path.hasPrefix("/") { path.removeFirst() } else { path = "xl/" + path }
            guard seen.insert(path).inserted else { continue }
            let sp = SheetParser(shared: shared.items, styles: styles, date1904: list.date1904)
            guard try parse(path, sp), sp.hasCells else { continue }      // a sheet can also be nothing but a chart
            var sheet = Sheet(name: s.name, rows: try table(sp.cells, room: &room), formulas: sp.formulas, dates: sp.dates, words: sp.words, path: path)
            let parts = path.split(separator: "/"), rels = SheetList()
            _ = try parse(parts.dropLast().joined(separator: "/") + "/_rels/" + (parts.last ?? "") + ".rels", rels)
            for t in rels.rels.values where t.contains("/tables/") {
                guard let xml = try zip.text("xl/tables/" + (t as NSString).lastPathComponent), let tag = xml.range(of: "<([A-Za-z0-9]+:)?table\\b[^>]*>", options: .regularExpression),
                      let ref = xml[tag].range(of: #" ref="[A-Z0-9:]+""#, options: .regularExpression), !xml[tag].contains("headerRowCount=\"0\"") else { continue }
                let ends = xml[ref].dropFirst(6).dropLast().split(separator: ":").compactMap { cell(String($0)) }
                if let a = ends.first, let b = ends.last, a.col <= b.col { for c in a.col...b.col { sheet.headers.insert(Cell(row: a.row, col: c)) } }
            }
            out.append(sheet)
        }
        guard !out.isEmpty else { throw Converter.Failure(message: "The workbook has no data") }
        return Workbook(sheets: out, date1904: list.date1904)
    }

    private final class SharedStrings: NSObject, XMLParserDelegate {
        var items: [String] = []
        private var current = "", inT = false, inPhonetic = false
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String]) {
            switch local(e) { case "si": current = ""; case "rPh": inPhonetic = true; case "t": inT = true; default: break }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { if inT, !inPhonetic { current += s } }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName q: String?) {
            switch local(e) { case "t": inT = false; case "rPh": inPhonetic = false; case "si": items.append(current); default: break }
        }
    }

    private final class Styles: NSObject, XMLParserDelegate {
        var dates: Set<Int> = [], words: Set<Int> = []
        private var custom: [Int: String] = [:], inCells = false, n = 0
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String]) {
            switch local(e) {
            case "numFmt": if let id = a["numFmtId"].flatMap(Int.init) { custom[id] = a["formatCode"] }
            case "cellXfs": inCells = true
            case "xf" where inCells:
                let id = a["numFmtId"].flatMap(Int.init) ?? 0
                if (14...22).contains(id) || (45...47).contains(id) || custom[id].map(Workbook.isDate) == true { dates.insert(n) }
                if id == 49 || custom[id] == "@" { words.insert(n) }
                n += 1
            default: break
            }
        }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName q: String?) { if local(e) == "cellXfs" { inCells = false } }
    }

    private final class SheetParser: NSObject, XMLParserDelegate {
        let shared: [String], dateStyles: Set<Int>, wordStyles: Set<Int>, date1904: Bool
        var cells: [Int: [Int: String]] = [:], formulas: [Cell: String] = [:], dates: Set<Cell> = [], words: Set<Cell> = [], hasCells = false
        private var at = Cell(row: -1, col: -1), type = "", style = 0, text = "", formula: String?, inside = ""
        init(shared: [String], styles: Styles, date1904: Bool) { self.shared = shared; dateStyles = styles.dates; wordStyles = styles.words; self.date1904 = date1904 }

        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String]) {
            switch local(e) {
            case "sheetData": hasCells = true
            case "row": at = Cell(row: a["r"].flatMap(Int.init).map { min(max($0, 1), 1 << 30) - 1 } ?? at.row + 1, col: -1)
            case "c":
                at = a["r"].flatMap(Workbook.cell) ?? Cell(row: max(at.row, 0), col: at.col + 1)      // a place is optional
                type = a["t"] ?? "n"; style = a["s"].flatMap(Int.init) ?? 0; text = ""; formula = nil
            case "f": inside = "f"; formula = ""
            case "v", "t": inside = "v"
            default: break
            }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { if inside == "v" { text += s } else if inside == "f" { formula? += s } }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName q: String?) {
            switch local(e) {
            case "v", "t", "f": inside = ""
            case "c":
                var value = text
                switch type {
                case "s": value = Int(text).flatMap { shared.indices.contains($0) ? shared[$0] : nil } ?? ""
                case "b": value = text == "1" ? "TRUE" : "FALSE"
                case "n" where !text.isEmpty:
                    if dateStyles.contains(style), let d = Double(text).flatMap({ Workbook.date($0, date1904: date1904) }) { value = d; dates.insert(at) }
                    else { value = Workbook.number(text) }
                default: break
                }
                if dateStyles.contains(style) { dates.insert(at) }
                if wordStyles.contains(style) || (["s", "str", "inlineStr"].contains(type) && formula == nil && DataDocs.isNumber(value)) { words.insert(at) }
                if let formula { formulas[at] = formula }
                if !value.isEmpty { cells[at.row, default: [:]][at.col] = value }
            default: break
            }
        }
    }

    private final class SheetList: NSObject, XMLParserDelegate {
        var sheets: [(name: String, rid: String)] = [], rels: [String: String] = [:], date1904 = false
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String]) {
            switch local(e) {
            case "sheet": if let n = a["name"], let r = a.first(where: { $0.key.hasSuffix(":id") })?.value { sheets.append((n, r)) }
            case "Relationship": if let id = a["Id"], let t = a["Target"] { rels[id] = t }
            case "workbookPr": date1904 = ["1", "true"].contains(a["date1904"] ?? "")
            default: break
            }
        }
    }

    /// "x:row" and "row" are the same element: some programs write the prefix.
    static func local(_ e: String) -> String { e.lastIndex(of: ":").map { String(e[e.index(after: $0)...]) } ?? e }

    /// "B7" → row 6, column 1. nil for anything that isn't a place in a sheet.
    static func cell(_ ref: String) -> Cell? {
        var col = 0, row = 0, digits = false
        for c in ref.utf8 {
            switch c {
            case 65...90 where !digits: col = col * 26 + Int(c) - 64
            case 97...122 where !digits: col = col * 26 + Int(c) - 96
            case 48...57: digits = true; row = row * 10 + Int(c) - 48
            default: return nil
            }
            if col > 16_384 || row > 1_048_576 { return nil }
        }
        return col > 0 && row > 0 ? Cell(row: row - 1, col: col - 1) : nil
    }

    static func column(_ i: Int) -> String {
        var n = i + 1, s = ""
        while n > 0 { s = String(UnicodeScalar(UInt8(65 + (n - 1) % 26))) + s; n = (n - 1) / 26 }
        return s
    }

    // MARK: Change cells in an .xlsx and leave everything else as it is

    /// Fonts, colours, charts, column widths and formulas all stay: only the changed cells are written anew.
    func saveChanges(_ changes: [Int: [Cell: String]], of original: Data, to out: URL) throws {
        let zip = try ZipFile(data: original)
        var new: [String: Data] = [:]
        for (i, cells) in changes where sheets.indices.contains(i) && !cells.isEmpty {
            guard let old = try zip.data(sheets[i].path) else { throw ZipFile.bad() }
            new[sheets[i].path] = try SheetPatch.apply(cells, to: old, dates: sheets[i].dates, words: sheets[i].words, date1904: date1904)
        }
        // Sums must follow the new numbers when Excel opens the file.
        if let old = try zip.data("xl/workbook.xml") { new["xl/workbook.xml"] = Data(Self.recalculating(String(decoding: old, as: UTF8.self)).utf8) }
        var w = ZipWriter()
        for e in zip.entries { if let d = new[e.name] { w.add(e.name, d) } else { try w.copy(e, from: zip) } }
        try w.finish().write(to: out)
    }

    static func recalculating(_ workbook: String) -> String {
        var s = workbook
        let ask = " fullCalcOnLoad=\"1\"", found: String.CompareOptions = [.regularExpression]
        if let r = s.range(of: "<([A-Za-z0-9]+:)?calcPr\\b[^>]*>", options: found) {
            var tag = String(s[r]).replacingOccurrences(of: #" fullCalcOnLoad="[^"]*""#, with: "", options: .regularExpression)
            tag.insert(contentsOf: ask, at: tag.index(tag.firstIndex { $0 == " " || $0 == "/" || $0 == ">" }!, offsetBy: 0))
            s.replaceSubrange(r, with: tag)
            return s
        }
        // Its place in the file is fixed: after the sheets and the names.
        for name in ["definedNames", "externalReferences", "functionGroups", "sheets"] {
            if let r = s.range(of: "</([A-Za-z0-9]+:)?\(name)>", options: found) {
                let prefix = s[r].dropFirst(2).dropLast(name.count + 1)
                s.insert(contentsOf: "<\(prefix)calcPr\(ask)/>", at: r.upperBound)
                break
            }
        }
        return s
    }
}

/// A CSV or TSV file that is being changed. Rows that nobody touched are written back as they were, byte for byte: with their quotes, spaces and line breaks.
struct CSVFile {
    let rows: DataDocs.Table, delimiter: String
    private var newline = "\n", ends = true
    /// Columns whose words always stand in quotes: other programs then know that "00123" isn't a number.
    private var quoted: [Bool] = []
    /// Rows that Mac Hub would write in another way. Rows with the same words can differ in the file, so they are kept in their order.
    private var written: [[String]: [String]] = [:]
    /// Rows that mean the same only as long as nothing around them changes: with a quote that is never closed.
    private var loose: Set<[String]> = []

    init(_ text: String, ext: String) {
        delimiter = String(Workbook.delimiter(ext, text))
        var raw: [ArraySlice<UInt8>] = [], bare: [Bool] = [], some: [Bool] = []
        var marks: [[Bool]] = []
        rows = DataDocs.parseCSV(text, delimiter: Character(delimiter)) { raw.append($0); marks.append($1) }
        for (row, mark) in zip(rows, marks) {
            while bare.count < row.count { bare.append(false); some.append(false) }
            for i in row.indices { if mark[i] { some[i] = true } else if !row[i].isEmpty { bare[i] = true } }
        }
        quoted = zip(some, bare).map { $0 && !$1 }
        func ending(_ r: ArraySlice<UInt8>) -> String { r.last == 10 ? (r.dropLast().last == 13 ? "\r\n" : "\n") : r.last == 13 ? "\r" : "" }
        let endings = Dictionary(grouping: raw.map(ending)) { $0 }.mapValues(\.count).filter { !$0.key.isEmpty }
        newline = endings.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? "\n"
        ends = raw.last.map { !ending($0).isEmpty } ?? true
        // A line break of one half and one of the other make one together, when they come to stand side by side.
        let halves = endings["\r"] != nil && endings.count > 1
        for (row, mark) in zip(rows, marks) where halves || zip(row, mark).contains(where: { $0.utf8.first == 34 && !$1 }) { loose.insert(row) }
        func was(_ i: Int) -> String { String(decoding: raw[i], as: UTF8.self) + (i == raw.count - 1 && !ends ? newline : "") }
        for i in raw.indices where !was(i).utf8.elementsEqual(anew(rows[i]).utf8) { written[rows[i]] = [] }
        for i in raw.indices where written[rows[i]] != nil { written[rows[i]]!.append(was(i)) }
    }

    private func anew(_ row: [String]) -> String { DataDocs.csv(row: row, delimiter: delimiter, quoted: quoted) + newline }

    func text(_ new: DataDocs.Table) -> String {
        var used: [[String]: Int] = [:]
        let same = new == rows
        var out = Array(new.map { row -> String in
            guard let ways = written[row], same || !loose.contains(row) else { return anew(row) }
            let n = used[row, default: 0]
            used[row] = n + 1
            return ways[min(n, ways.count - 1)]
        }.joined().utf8)
        // An empty last row would be gone without its line break.
        if !ends, same || new.last?.count ?? 0 > 1 || new.last?.first?.isEmpty == false {
            if out.last == 10 { out.removeLast() }
            if out.last == 13 { out.removeLast() }
        }
        return String(decoding: out, as: UTF8.self)
    }
}

/// Writes changed cells into a sheet's XML. Everything between them is copied byte for byte.
private struct SheetPatch {
    private struct Tag { var start: Int, end: Int, name: String, closing: Bool, empty: Bool }
    private let b: [UInt8]
    private var i = 0

    static func apply(_ changes: [Workbook.Cell: String], to xml: Data, dates: Set<Workbook.Cell>, words: Set<Workbook.Cell>, date1904: Bool) throws -> Data {
        guard !xml.starts(with: [0xFF, 0xFE]), !xml.starts(with: [0xFE, 0xFF]) else { throw Converter.Failure(message: "This workbook can't be changed in place: save it as a copy") }
        var p = SheetPatch(b: [UInt8](xml))
        return try p.run(changes, dates, words, date1904)
    }
    private init(b: [UInt8]) { self.b = b }

    /// The next tag, from where the reader is.
    private mutating func next() -> Tag? {
        while i < b.count {
            guard b[i] == 0x3C else { i += 1; continue }
            let start = i
            if b[i...].starts(with: Array("<!--".utf8)) {
                i += 4
                while i < b.count, !b[i...].starts(with: Array("-->".utf8)) { i += 1 }
                i = min(i + 3, b.count)
                continue
            }
            var quote: UInt8 = 0
            i += 1
            while i < b.count, quote != 0 || b[i] != 0x3E {
                if quote != 0 { if b[i] == quote { quote = 0 } } else if b[i] == 0x22 || b[i] == 0x27 { quote = b[i] }
                i += 1
            }
            guard i < b.count else { return nil }
            i += 1
            let closing = b[start + 1] == 0x2F, from = start + (closing ? 2 : 1)
            let name = b[from..<max(from, i - 1)].prefix { !($0 == 0x20 || $0 == 0x2F || $0 == 0x0A || $0 == 0x0D || $0 == 0x09) }
            return Tag(start: start, end: i, name: String(decoding: name, as: UTF8.self), closing: closing, empty: b[i - 2] == 0x2F)
        }
        return nil
    }

    private func attribute(_ name: String, _ t: Tag) -> String? {
        let s = String(decoding: b[t.start..<t.end], as: UTF8.self)
        guard let r = s.range(of: "[ \\n\\t\\r]\(name)[ ]*=[ ]*(\"[^\"]*\"|'[^']*')", options: .regularExpression) else { return nil }
        return String(s[r].drop { $0 != "\"" && $0 != "'" }.dropFirst().dropLast())
    }

    private mutating func run(_ changes: [Workbook.Cell: String], _ dates: Set<Workbook.Cell>, _ words: Set<Workbook.Cell>, _ date1904: Bool) throws -> Data {
        var out: [UInt8] = [], copied = 0
        out.reserveCapacity(b.count + changes.count * 64)
        func add(_ s: String) { out += Array(s.utf8) }
        func copy(to end: Int) { if end > copied { out += b[copied..<end] }; copied = max(copied, end) }

        var rows = Dictionary(grouping: changes) { $0.key.row }.map { (row: $0.key, cells: $0.value.map { (col: $0.key.col, text: $0.value) }.sorted { $0.col < $1.col }) }.sorted { $0.row < $1.row }[...]
        /// The style number keeps the cell's look.
        func cell(_ row: Int, _ col: Int, _ text: String, _ p: String, style: String?) -> String {
            let open = "<\(p)c r=\"\(Workbook.column(col))\(row + 1)\"" + (style.map { " s=\"\(DataDocs.xmlEscape($0))\"" } ?? "")
            if text.isEmpty { return open + "/>" }
            let place = Workbook.Cell(row: row, col: col)
            if dates.contains(place), let d = Workbook.serial(text, date1904: date1904) { return open + "><\(p)v>\(DataDocs.plain(d))</\(p)v></\(p)c>" }
            if DataDocs.isNumber(text), !words.contains(place) { return open + "><\(p)v>\(text)</\(p)v></\(p)c>" }
            if text == "TRUE" || text == "FALSE" { return open + " t=\"b\"><\(p)v>\(text == "TRUE" ? 1 : 0)</\(p)v></\(p)c>" }
            return open + " t=\"inlineStr\"><\(p)is><\(p)t xml:space=\"preserve\">\(DataDocs.xmlEscape(text))</\(p)t></\(p)is></\(p)c>"
        }
        func newRow(_ r: (row: Int, cells: [(col: Int, text: String)]), _ p: String) {
            let filled = r.cells.filter { !$0.text.isEmpty }
            if !filled.isEmpty { add("<\(p)row r=\"\(r.row + 1)\">" + filled.map { cell(r.row, $0.col, $0.text, p, style: nil) }.joined() + "</\(p)row>") }
        }

        var p = "", inData = false, done = false, row = -1, col = -1, mine: ArraySlice<(col: Int, text: String)>?
        while !done, let t = next() {
            let name = Workbook.local(t.name)
            if !inData {
                if name == "dimension", !t.closing {      // the old size may be too small now
                    copy(to: t.start)
                    if !t.empty { while let n = next(), !(n.closing && n.name == t.name) {} }
                    copied = i
                } else if name == "sheetData", !t.closing {
                    p = String(t.name.dropLast(name.count))
                    if t.empty {
                        copy(to: t.start); copied = t.end
                        add("<\(p)sheetData>"); rows.forEach { newRow($0, p) }; add("</\(p)sheetData>")
                        rows = []; done = true
                    } else { inData = true }
                }
                continue
            }
            switch (name, t.closing) {
            case ("sheetData", true):
                copy(to: t.start)
                rows.forEach { newRow($0, p) }
                rows = []; done = true
            case ("row", false):
                row = attribute("r", t).flatMap(Int.init).map { $0 - 1 } ?? row + 1
                col = -1; mine = nil
                copy(to: t.start)
                while let r = rows.first, r.row < row { newRow(r, p); rows.removeFirst() }
                if let r = rows.first, r.row == row {
                    rows.removeFirst()
                    // The old row says from where to where it reaches: that may no longer be true.
                    var tag = String(decoding: b[t.start..<t.end], as: UTF8.self).replacingOccurrences(of: #" spans="[^"]*""#, with: "", options: .regularExpression)
                    copied = t.end
                    if t.empty {
                        tag = tag.replacingOccurrences(of: "/>$", with: ">", options: .regularExpression)
                        add(tag + r.cells.filter { !$0.text.isEmpty }.map { cell(row, $0.col, $0.text, p, style: nil) }.joined() + "</\(t.name)>")
                    } else { add(tag); mine = r.cells[...] }
                }
            case ("row", true):
                if let rest = mine { copy(to: t.start); for c in rest where !c.text.isEmpty { add(cell(row, c.col, c.text, p, style: nil)) } }
                mine = nil
            case ("c", false):
                col = attribute("r", t).flatMap(Workbook.cell)?.col ?? col + 1
                var end = t.end
                if !t.empty { while let n = next() { end = n.end; if n.closing && n.name == t.name { break } } }
                guard mine != nil else { continue }
                copy(to: t.start)
                while let c = mine?.first, c.col < col { mine?.removeFirst(); if !c.text.isEmpty { add(cell(row, c.col, c.text, p, style: nil)) } }
                if let c = mine?.first, c.col == col { mine?.removeFirst(); add(cell(row, col, c.text, p, style: attribute("s", t))); copied = end }
            default: break
            }
        }
        guard done else { throw ZipFile.bad() }
        copy(to: b.count)
        return Data(out)
    }
}

private func local(_ e: String) -> String { Workbook.local(e) }

/// OpenDocument spreadsheets, as LibreOffice writes them.
enum OpenSheet {
    private final class Reader: NSObject, XMLParserDelegate {
        var sheets: [(name: String, cells: [Int: [Int: String]])] = [], filled = 0
        private var row = 0, col = 0, rowRepeat = 1, colRepeat = 1, text = "", value: String?, inCell = false, inP = false, inNote = 0, line: [Int: String] = [:]
        private func count(_ s: String?) -> Int { min(max(s.flatMap(Int.init) ?? 1, 1), 1_048_576) }
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String]) {
            switch e {
            case "table:table": sheets.append((a["table:name"] ?? "Sheet\(sheets.count + 1)", [:])); row = 0
            case "table:table-row": rowRepeat = count(a["table:number-rows-repeated"]); col = 0; line = [:]
            case "table:table-cell", "table:covered-table-cell":
                colRepeat = count(a["table:number-columns-repeated"]); text = ""; inCell = true
                switch a["office:value-type"] {
                case "float", "currency", "percentage": value = a["office:value"].map(Workbook.number)
                case "boolean": value = a["office:boolean-value"] == "true" ? "TRUE" : "FALSE"
                case "date": value = a["office:date-value"].map { $0.replacingOccurrences(of: "T", with: " ") }
                default: value = nil
                }
            case "office:annotation": inNote += 1
            case "text:p": if inCell, inNote == 0 { if !text.isEmpty { text += "\n" }; inP = true }
            case "text:s": if inP, inNote == 0 { text += String(repeating: " ", count: min(count(a["text:c"]), 1000)) }
            case "text:tab": if inP, inNote == 0 { text += "\t" }
            case "text:line-break": if inP, inNote == 0 { text += "\n" }
            default: break
            }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { if inP, inNote == 0 { text += s } }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName q: String?) {
            switch e {
            case "office:annotation": inNote = max(0, inNote - 1)
            case "text:p": if inNote == 0 { inP = false }
            case "table:table-cell", "table:covered-table-cell":
                let v = value ?? text
                if !v.isEmpty, col < 16_384 { for c in col..<min(col + colRepeat, 16_384) { line[c] = v } }
                col = min(col + colRepeat, 1 << 30); inCell = false
            case "table:table-row":
                // The last row is often "repeated" to the end of the sheet, but then it is empty.
                if !line.isEmpty, !sheets.isEmpty, row < 1_048_576 {
                    let end = min(row + min(rowRepeat, 10_000), 1_048_576)
                    filled += end - row
                    if filled > Workbook.mostCells { p.abortParsing(); return }
                    for r in row..<end { sheets[sheets.count - 1].cells[r] = line }
                }
                row = min(row + rowRepeat, 1 << 30)
            default: break
            }
        }
    }

    static func read(_ url: URL) throws -> Workbook {
        guard let xml = try ZipFile(url).data("content.xml") else { throw Converter.Failure(message: "Not a readable OpenDocument file") }
        let r = Reader(), p = XMLParser(data: xml)
        p.delegate = r
        guard p.parse() else { throw r.filled > Workbook.mostCells ? Workbook.tooBig : ZipFile.bad() }
        var room = Workbook.mostCells
        return Workbook(sheets: try r.sheets.map { Workbook.Sheet(name: $0.name, rows: try Workbook.table($0.cells, room: &room)) })
    }

    static func write(_ sheets: [(name: String, rows: DataDocs.Table)]) -> Data {
        let esc = DataDocs.xmlEscape
        let body = sheets.enumerated().map { i, s in
            "<table:table table:name=\"\(esc(s.name.isEmpty ? "Sheet\(i + 1)" : s.name))\">" + s.rows.map { row in
                "<table:table-row>" + (row.isEmpty ? "<table:table-cell/>" : row.map { v in
                    if v.isEmpty { return "<table:table-cell/>" }
                    let text = v.split(separator: "\n", omittingEmptySubsequences: false).map { "<text:p>\(esc(String($0)))</text:p>" }.joined()
                    return DataDocs.isNumber(v) ? "<table:table-cell office:value-type=\"float\" office:value=\"\(v)\">\(text)</table:table-cell>"
                                                : "<table:table-cell office:value-type=\"string\">\(text)</table:table-cell>"
                }.joined()) + "</table:table-row>"
            }.joined() + "</table:table>"
        }.joined()
        let kind = "application/vnd.oasis.opendocument.spreadsheet"
        var w = ZipWriter()
        w.add("mimetype", kind, stored: true)
        w.add("content.xml", """
        <?xml version="1.0" encoding="UTF-8"?>
        <office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" office:version="1.2"><office:body><office:spreadsheet>\(body)</office:spreadsheet></office:body></office:document-content>
        """)
        w.add("META-INF/manifest.xml", """
        <?xml version="1.0" encoding="UTF-8"?>
        <manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.2"><manifest:file-entry manifest:full-path="/" manifest:media-type="\(kind)"/><manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/></manifest:manifest>
        """)
        return w.finish()
    }
}

/// Excel files from before 2007 (.xls): a small file system (OLE) with one stream of records (BIFF8) in it.
enum OldExcel {
    private static let failure = Converter.Failure(message: "Not a readable .xls workbook")

    /// The "Workbook" stream.
    static func stream(_ data: Data) throws -> Data {
        let b = Bytes(data)
        guard b.u32(0) == 0xE011_CFD0, b.u32(4) == 0xE11A_B1A1, let shift = b.u16(30), let miniShift = b.u16(32), (9...12).contains(shift), miniShift == 6,
              let fatCount = b.u32(44), let dirStart = b.u32(48), let cutoff = b.u32(56), let miniFatStart = b.u32(60) else { throw failure }
        let size = 1 << shift, sectors = b.count / size
        guard fatCount <= sectors else { throw failure }
        func at(_ sector: Int) -> Int { (sector + 1) * size }
        var fatSectors = (0..<109).compactMap { b.u32(76 + $0 * 4) }, next = b.u32(68) ?? 0xFFFF_FFFE, seen: Set<Int> = []
        while next < 0xFFFF_FFFA, fatSectors.count < fatCount, seen.insert(next).inserted {      // more of the list, in big files
            for i in 0..<(size / 4 - 1) { if let s = b.u32(at(next) + i * 4) { fatSectors.append(s) } }
            next = b.u32(at(next) + size - 4) ?? 0xFFFF_FFFE
        }
        var fat: [Int] = []
        for s in fatSectors.prefix(fatCount) where s < 0xFFFF_FFFA { for i in 0..<(size / 4) { fat.append(b.u32(at(s) + i * 4) ?? 0xFFFF_FFFF) } }
        func chain(_ start: Int, _ table: [Int], _ read: (Int) -> Data?) -> Data {
            var out = Data(), s = start, n = 0
            while s < 0xFFFF_FFFA, n <= table.count, let part = read(s) { out += part; n += 1; s = table.indices.contains(s) ? table[s] : 0xFFFF_FFFE }
            return out
        }
        func big(_ start: Int) -> Data { chain(start, fat) { b.slice(at($0), min(size, max(0, b.count - at($0)))) } }
        let dir = Bytes(big(dirStart))
        var found: (start: Int, size: Int)?, root = 0xFFFF_FFFE
        for i in 0..<(dir.count / 128) {
            guard let n = dir.u16(i * 128 + 64), n >= 2, n <= 64, let raw = dir.slice(i * 128, n - 2), let start = dir.u32(i * 128 + 116), let len = dir.u32(i * 128 + 120) else { continue }
            let name = String(data: raw, encoding: .utf16LittleEndian) ?? ""
            if dir.u8(i * 128 + 66) == 5 { root = start }
            if name == "Workbook" || (name == "Book" && found == nil) { found = (start, len) }
        }
        guard let found else { throw failure }
        if found.size >= cutoff { return big(found.start).prefix(found.size) }
        let mini = Bytes(big(root)), table = Bytes(big(miniFatStart))
        let miniFat = (0..<(table.count / 4)).map { table.u32($0 * 4) ?? 0xFFFF_FFFF }
        return chain(found.start, miniFat) { mini.slice($0 * 64, 64) }.prefix(found.size)
    }

    static func read(_ url: URL) throws -> Workbook {
        let raw = try Data(contentsOf: url)
        // Some programs save a web page or plain text and call it .xls.
        if !raw.starts(with: [0xD0, 0xCF]) {
            if raw.starts(with: [0x50, 0x4B]) { throw Converter.Failure(message: "This is a newer Excel file: rename it to .xlsx") }
            throw failure
        }
        let b = Bytes(Data(try stream(raw)))
        var records: [(id: Int, at: Int, size: Int)] = [], p = 0
        while let id = b.u16(p), let n = b.u16(p + 2), p + 4 + n <= b.count { records.append((id, p + 4, n)); p += 4 + n }
        guard let first = records.first, first.id == 0x809, b.u16(first.at) == 0x600 else { throw failure }
        guard !records.contains(where: { $0.id == 0x2F }) else { throw Converter.Failure(message: "This workbook is locked with a password") }

        var strings: [String] = [], names: [(String, Int)] = [], formats: [Int: String] = [:], dateStyles: Set<Int> = [], styles = 0, date1904 = false
        for (i, r) in records.enumerated() {
            switch r.id {
            case 0x22: date1904 = b.u16(r.at) == 1
            case 0x85:
                if let start = b.u32(r.at), let n = b.u8(r.at + 6), b.u8(r.at + 5) == 0, let wide = b.u8(r.at + 7),
                   let t = b.slice(r.at + 8, wide & 1 == 1 ? n * 2 : n) { names.append((text(t, wide & 1 == 1), start)) }
            case 0x41E: if let id = b.u16(r.at), let n = b.u16(r.at + 2), let wide = b.u8(r.at + 4), let t = b.slice(r.at + 5, wide & 1 == 1 ? n * 2 : n) { formats[id] = text(t, wide & 1 == 1) }
            case 0xE0:
                let id = b.u16(r.at + 2) ?? 0
                if (14...22).contains(id) || (45...47).contains(id) || formats[id].map(Workbook.isDate) == true { dateStyles.insert(styles) }
                styles += 1
            case 0xFC:
                var parts = [(r.at, r.size)]
                for c in records[(i + 1)...] { if c.id != 0x3C { break }; parts.append((c.at, c.size)) }
                strings = sharedStrings(b, parts)
            default: break
            }
        }
        var sheets: [Workbook.Sheet] = [], room = Workbook.mostCells
        var places = Dictionary(records.enumerated().map { ($0.element.at, $0.offset) }, uniquingKeysWith: { first, _ in first })
        for (name, start) in names {
            guard let from = places.removeValue(forKey: start + 4) else { continue }
            var cells: [Int: [Int: String]] = [:], pending: (Int, Int)?
            func put(_ r: Int, _ c: Int, _ v: String) { if !v.isEmpty { cells[r, default: [:]][c] = v } }
            func num(_ d: Double, _ style: Int) -> String {
                if dateStyles.contains(style), let t = Workbook.date(d, date1904: date1904) { return t }
                return DataDocs.plain(d)
            }
            for r in records[(from + 1)...] {
                if r.id == 0x0A { break }
                guard let row = b.u16(r.at), let col = b.u16(r.at + 2) else { continue }
                let style = b.u16(r.at + 4) ?? 0
                switch r.id {
                case 0xFD: if let i = b.u32(r.at + 6), strings.indices.contains(i) { put(row, col, strings[i]) }
                case 0x203: if let d = double(b, r.at + 6) { put(row, col, num(d, style)) }
                case 0x27E: if let v = b.u32(r.at + 6) { put(row, col, num(rk(v), style)) }
                case 0xBD:
                    for i in 0..<max(0, (r.size - 6) / 6) { if let s = b.u16(r.at + 4 + i * 6), let v = b.u32(r.at + 6 + i * 6) { put(row, col + i, num(rk(v), s)) } }
                case 0x205: if b.u8(r.at + 7) == 0 { put(row, col, b.u8(r.at + 6) == 1 ? "TRUE" : "FALSE") }
                case 0x204: if let n = b.u16(r.at + 6), let wide = b.u8(r.at + 8), let t = b.slice(r.at + 9, wide & 1 == 1 ? n * 2 : n) { put(row, col, text(t, wide & 1 == 1)) }
                case 0x06:
                    // A formula keeps its last value; words follow in a record of their own.
                    if b.u16(r.at + 12) == 0xFFFF {
                        if b.u8(r.at + 6) == 0 { pending = (row, col) } else if b.u8(r.at + 6) == 1 { put(row, col, b.u8(r.at + 8) == 1 ? "TRUE" : "FALSE") }
                    } else if let d = double(b, r.at + 6) { put(row, col, num(d, style)) }
                case 0x207:
                    if let (r0, c0) = pending, let wide = b.u8(r.at + 2), let t = b.slice(r.at + 3, wide & 1 == 1 ? row * 2 : row) { put(r0, c0, text(t, wide & 1 == 1)) }
                    pending = nil
                default: break
                }
            }
            sheets.append(Workbook.Sheet(name: name, rows: try Workbook.table(cells, room: &room)))
        }
        return Workbook(sheets: sheets, date1904: date1904)
    }

    private static func text(_ d: Data, _ wide: Bool) -> String { String(data: d, encoding: wide ? .utf16LittleEndian : .isoLatin1) ?? "" }
    private static func double(_ b: Bytes, _ at: Int) -> Double? {
        guard let lo = b.u32(at), let hi = b.u32(at + 4) else { return nil }
        return Double(bitPattern: UInt64(hi) << 32 | UInt64(lo))
    }
    /// Excel's short numbers: 30 bits of a whole number or of a fraction, maybe times 100.
    private static func rk(_ v: Int) -> Double {
        let d = v & 2 != 0 ? Double(Int32(truncatingIfNeeded: v) >> 2) : Double(bitPattern: UInt64(v & 0xFFFF_FFFC) << 32)
        return v & 1 != 0 ? d / 100 : d
    }

    /// All the workbook's words. They run on over several records, and each record starts by saying how wide its letters are.
    private static func sharedStrings(_ b: Bytes, _ parts: [(at: Int, size: Int)]) -> [String] {
        var part = 0, p = 0, out: [String] = []
        func left() -> Int { parts[part].size - p }
        func byte() -> Int? {
            while left() <= 0 { guard part + 1 < parts.count else { return nil }; part += 1; p = 0 }
            p += 1
            return b.u8(parts[part].at + p - 1)
        }
        func number(_ n: Int) -> Int? { var v = 0; for i in 0..<n { guard let x = byte() else { return nil }; v |= x << (8 * i) }; return v }
        guard number(4) != nil, let total = number(4) else { return [] }
        for _ in 0..<min(total, b.count) {
            guard let n = number(2), let flags = byte() else { break }
            let runs = flags & 8 != 0 ? number(2) ?? 0 : 0, extra = flags & 4 != 0 ? number(4) ?? 0 : 0
            var wide = flags & 1 == 1, units: [UInt16] = []
            for _ in 0..<n {
                if left() <= 0 {
                    guard part + 1 < parts.count else { break }
                    part += 1; p = 0
                    wide = (byte() ?? 0) & 1 == 1
                }
                guard let u = wide ? number(2) : byte() else { break }
                units.append(UInt16(u))
            }
            out.append(String(decoding: units, as: UTF16.self))
            for _ in 0..<min(runs * 4 + extra, b.count) { if byte() == nil { break } }
        }
        return out
    }
}
