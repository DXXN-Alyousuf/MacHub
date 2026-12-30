import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Readers for the data files that Foundation doesn't know. All give what JSONSerialization gives:
/// [String: Any], [Any], String, NSNumber or NSNull.
enum DataFormats {
    static func fail(_ what: String, _ line: Int) -> Error { Converter.Failure(message: "\(what) on line \(line)") }

    /// Plain words and numbers, as YAML and INI write them.
    static func scalar(_ s: String) -> Any {
        switch s {
        case "", "~", "null", "Null", "NULL": return NSNull()
        case "true", "True", "TRUE": return true
        case "false", "False", "FALSE": return false
        default: break
        }
        if s.count < 19, let i = Int(s), String(i) == s { return i }
        if s.range(of: #"^[-+]?(\d+\.\d*|\.\d+|\d+(\.\d*)?[eE][-+]?\d+)$"#, options: .regularExpression) != nil, let d = Double(s), d.isFinite { return d }
        return s
    }

    /// One JSON value per line (.jsonl, .ndjson).
    static func jsonLines(_ text: String) throws -> Any {
        try text.split(whereSeparator: \.isNewline).enumerated().compactMap { i, line -> Any? in
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { return nil }
            guard let v = try? JSONSerialization.jsonObject(with: Data(t.utf8), options: [.fragmentsAllowed]) else { throw fail("Not valid JSON", i + 1) }
            return v
        } as [Any]
    }

    /// Contacts and calendars (.vcf, .ics): one record per card or event.
    static func cards(_ text: String) throws -> Any {
        // Long lines go on in the next line, after a space.
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n ", with: "").replacingOccurrences(of: "\n\t", with: "")
        var out: [[String: Any]] = [], now: [String: Any]?, depth = 0
        for line in lines.split(separator: "\n") {
            guard let colon = split(line) else { continue }
            let key = line[..<colon].split(separator: ";").first.map { $0.uppercased() } ?? "", value = String(line[line.index(after: colon)...])
            let name = key.split(separator: ".").last.map(String.init) ?? key      // "item1.EMAIL"
            if name == "BEGIN" {
                if ["VCARD", "VEVENT", "VTODO", "VJOURNAL"].contains(value.uppercased()) { now = [:]; depth = 0 } else if now != nil { depth += 1 }
            } else if name == "END" {
                if ["VCARD", "VEVENT", "VTODO", "VJOURNAL"].contains(value.uppercased()) { if let now { out.append(now) }; now = nil } else if now != nil { depth -= 1 }
            } else if now != nil, depth == 0, name != "PHOTO", name != "VERSION" {
                var v = value.replacingOccurrences(of: "\\n", with: "\n", options: .caseInsensitive).replacingOccurrences(of: "\\,", with: ",").replacingOccurrences(of: "\\;", with: ";")
                if name == "N" || name == "ADR" { v = value.split(separator: ";").map { $0.replacingOccurrences(of: "\\,", with: ",") }.joined(separator: " ") }
                now![name] = (now![name] as? String).map { $0 + "; " + v } ?? v
            }
        }
        guard !out.isEmpty else { throw Converter.Failure(message: "Nothing found in this file") }
        return out
    }
    /// The colon that ends the name: one inside quotes belongs to a parameter.
    private static func split(_ line: Substring) -> Substring.Index? {
        var quoted = false
        return line.indices.first { if line[$0] == "\"" { quoted.toggle() }; return line[$0] == ":" && !quoted }
    }

    static func ini(_ text: String) throws -> Any {
        var top: [String: Any] = [:], section: String?
        for line in text.split(whereSeparator: \.isNewline) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix(";") || t.hasPrefix("#") { continue }
            if t.hasPrefix("["), let end = t.lastIndex(of: "]") {
                section = String(t[t.index(after: t.startIndex)..<end])
                if top[section!] as? [String: Any] == nil { top[section!] = [String: Any]() }
                continue
            }
            let at = t.firstIndex { $0 == "=" || $0 == ":" }
            let key = (at.map { String(t[..<$0]) } ?? t).trimmingCharacters(in: .whitespaces)
            var raw = (at.map { String(t[t.index(after: $0)...]) } ?? "").trimmingCharacters(in: .whitespaces)
            let quoted = raw.count > 1 && raw.first == raw.last && (raw.first == "\"" || raw.first == "'")
            if quoted { raw = String(raw.dropFirst().dropLast()) }
            let value: Any = quoted ? raw : raw.isEmpty ? "" : scalar(raw)
            if let section { var d = top[section] as? [String: Any] ?? [:]; d[key] = value; top[section] = d } else { top[key] = value }
        }
        return top
    }

    static func ini(from v: Any) throws -> String {
        guard let d = v as? [String: Any] else { throw Converter.Failure(message: "INI needs named values") }
        func line(_ k: String, _ v: Any) -> String { "\(k) = \(Structured.cell(v).replacingOccurrences(of: "\n", with: " "))\n" }
        let plain = d.filter { !($0.value is [String: Any]) }.sorted { $0.key < $1.key }.map { line($0.key, $0.value) }.joined()
        let parts = d.compactMap { k, v in (v as? [String: Any]).map { (k, $0) } }.sorted { $0.0 < $1.0 }
            .map { k, v in "[\(k)]\n" + v.sorted { $0.key < $1.key }.map { line($0.key, $0.value) }.joined() }
        return ([plain] + parts).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // MARK: XML

    private final class Tree: NSObject, XMLParserDelegate {
        final class Node { var name = "", fields: [(String, Any)] = [], text = "" }
        var stack: [Node] = [Node()], deep = false
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String]) {
            let n = Node(); n.name = e
            n.fields = a.sorted { $0.key < $1.key }.map { ("@" + $0.key, scalar($0.value)) }
            stack.append(n)
            if stack.count > 200 { deep = true; p.abortParsing() }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { stack.last?.text += s }
        func parser(_ p: XMLParser, foundCDATA d: Data) { stack.last?.text += String(decoding: d, as: UTF8.self) }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName q: String?) {
            let n = stack.removeLast(), text = n.text.trimmingCharacters(in: .whitespacesAndNewlines)
            var value: Any = n.fields.isEmpty ? (text.isEmpty ? "" : scalar(text)) : object(n.fields)
            if !n.fields.isEmpty, !text.isEmpty, var d = value as? [String: Any] { d["#text"] = text; value = d }
            stack.last?.fields.append((n.name, value))
        }
        func object(_ f: [(String, Any)]) -> [String: Any] {
            Dictionary(grouping: f, by: \.0).mapValues { $0.count == 1 ? $0[0].1 : $0.map(\.1) }
        }
    }

    /// Elements that repeat become a list, attributes get an @.
    static func xml(_ data: Data) throws -> Any {
        let t = Tree(), p = XMLParser(data: data)
        p.delegate = t
        guard p.parse(), let root = t.stack.first?.fields.first?.1 else {
            throw Converter.Failure(message: t.deep ? "This XML is nested too deeply" : "Not valid XML, line \(p.lineNumber)")
        }
        return root
    }
}

/// YAML: maps, lists, quotes, text blocks and { } [ ]. Anchors, tags and more than one document are refused, not guessed.
struct YAML {
    private struct Line { let indent: Int, text: String, number: Int }
    private let raw: [String]
    private var lines: [Line] = [], at = 0, depth = 0

    static func parse(_ text: String) throws -> Any {
        var y = YAML(text)
        guard !y.lines.isEmpty else { return NSNull() }
        let v = try y.block(y.lines[0].indent)
        guard y.at >= y.lines.count else { throw DataFormats.fail("This YAML doesn't line up", y.lines[y.at].number) }
        return v
    }

    private init(_ text: String) {
        raw = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        for (i, l) in raw.enumerated() {
            let body = l.drop { $0 == " " }, t = Self.uncommented(String(body)).trimmingCharacters(in: .whitespaces)
            if i == 0 || lines.isEmpty, t == "---" || t.hasPrefix("%") { continue }
            if t == "..." || (t == "---" && !lines.isEmpty) { break }
            if !t.isEmpty { lines.append(Line(indent: l.count - body.count, text: t, number: i + 1)) }
        }
    }

    /// A # starts a comment after a space, unless it is in quotes.
    private static func uncommented(_ s: String) -> String {
        var quote: Character?, last: Character = " ", skip = false
        for i in s.indices {
            let c = s[i]
            if skip { skip = false } else if let q = quote { if c == "\\", q == "\"" { skip = true } else if c == q { quote = nil } }
            else if (c == "\"" || c == "'") && " [{,:-".contains(last) { quote = c }
            else if c == "#", last == " " || last == "\t" { return String(s[..<i]) }
            last = c
        }
        return s
    }

    private func fail(_ why: String = "Not valid YAML") -> Error { DataFormats.fail(why, at < lines.count ? lines[at].number : raw.count) }

    /// "key: value" → where the colon is. nil when the line isn't a pair.
    private static func colon(_ s: String) -> String.Index? {
        var quote: Character?, level = 0, skip = false
        for i in s.indices {
            let c = s[i]
            if skip { skip = false; continue }
            if let q = quote { if c == "\\", q == "\"" { skip = true } else if c == q { quote = nil }; continue }
            if (c == "\"" || c == "'") && i == s.startIndex { quote = c; continue }
            if i == s.startIndex, c == "{" || c == "[" { level += 1; continue }
            if level > 0 { if "{[".contains(c) { level += 1 } else if "}]".contains(c) { level -= 1 }; continue }
            if c == ":" { let n = s.index(after: i); if n == s.endIndex || s[n] == " " || s[n] == "\t" { return i } }
        }
        return nil
    }

    private mutating func block(_ indent: Int) throws -> Any {
        depth += 1; defer { depth -= 1 }
        guard depth < 100 else { throw fail("This YAML is nested too deeply") }
        guard at < lines.count else { return NSNull() }
        let first = lines[at]
        if first.text == "-" || first.text.hasPrefix("- ") {
            var list: [Any] = []
            while at < lines.count, lines[at].indent == indent, lines[at].text == "-" || lines[at].text.hasPrefix("- ") {
                let l = lines[at], rest = l.text.dropFirst().drop { $0 == " " }, inner = indent + l.text.count - rest.count
                if rest.isEmpty {
                    at += 1
                    list.append(at < lines.count && lines[at].indent > indent ? try block(lines[at].indent) : NSNull())
                } else if Self.colon(String(rest)) != nil && !"{[".contains(rest.first!) || rest == "-" || rest.hasPrefix("- ") {
                    lines[at] = Line(indent: inner, text: String(rest), number: l.number)      // "- a: 1" opens a map right there
                    list.append(try block(inner))
                } else { list.append(try value(String(rest), indent)) }
            }
            return list
        }
        guard Self.colon(first.text) != nil else { return try value(first.text, indent - 1) }
        var map: [String: Any] = [:]
        while at < lines.count, lines[at].indent == indent {
            let l = lines[at]
            guard let c = Self.colon(l.text) else { throw fail() }
            let name = l.text[..<c].trimmingCharacters(in: .whitespaces), key = name.first == "\"" || name.first == "'" ? try quoted(name) : name
            guard name != "<<", !name.hasPrefix("? ") else { throw fail("This YAML uses features Mac Hub can't read") }
            let rest = l.text[l.text.index(after: c)...].trimmingCharacters(in: .whitespaces)
            if rest.isEmpty {
                at += 1
                // A list may stand under its name without being moved in.
                if at < lines.count, lines[at].indent > indent || (lines[at].indent == indent && (lines[at].text == "-" || lines[at].text.hasPrefix("- "))) {
                    map[key] = try block(lines[at].indent)
                } else { map[key] = NSNull() }
            } else { map[key] = try value(rest, indent) }
        }
        return map
    }

    /// A value that starts on this line. Moves on to the line after it.
    private mutating func value(_ s: String, _ indent: Int) throws -> Any {
        guard let c = s.first else { return NSNull() }
        if c == "&" || c == "*" || c == "!" { throw fail("This YAML uses features Mac Hub can't read") }
        if (c == "|" || c == ">"), s.dropFirst().allSatisfy({ "+-0123456789".contains($0) }) { return textBlock(s, indent) }
        var all = s
        if c == "{" || c == "[" || c == "\"" || c == "'" {
            var open = Open(c)
            open.read(s.dropFirst())
            while !open.closed {
                at += 1
                guard at < lines.count else { at -= 1; throw fail("A bracket or quote isn't closed") }
                all += " " + lines[at].text
                open.read(" " + lines[at].text)
            }
            var f = Flow(all)
            let v = try f.value(0)
            f.space()
            guard f.i >= f.c.count else { throw fail() }
            at += 1
            return v
        }
        at += 1
        // Plain text goes on in lines that are further in.
        while at < lines.count, lines[at].indent > indent, Self.colon(lines[at].text) == nil || !all.isEmpty && lines[at].indent > indent + 1 && Self.colon(lines[at].text) == nil {
            all += " " + lines[at].text; at += 1
        }
        return DataFormats.scalar(all)
    }

    /// Follows a bracket or a quote over as many lines as it takes. Each line is read once.
    private struct Open {
        private let first: Character
        private var level = 1, quote: Character?, last: Character = " ", skip = false, maybe = false
        private(set) var closed = false
        init(_ c: Character) { first = c; last = c }

        mutating func read(_ t: some StringProtocol) {
            if first == "\"" || first == "'" {
                for c in t where !closed {
                    if skip { skip = false } else if maybe { if c == "'" { maybe = false } else { closed = true } }
                    else if c == "\\", first == "\"" { skip = true }
                    else if c == first { if c == "'" { maybe = true } else { closed = true } }      // '' stands for one ' inside
                }
                closed = closed || maybe
                return
            }
            for c in t {
                if skip { skip = false; continue }
                if let q = quote { if c == "\\", q == "\"" { skip = true } else if c == q { quote = nil } }
                else if (c == "\"" || c == "'") && " [{,:".contains(last) { quote = c }
                else if c == "{" || c == "[" { level += 1 } else if c == "}" || c == "]" { level -= 1 }
                last = c
            }
            closed = level <= 0
        }
    }
    private func quoted(_ s: String) throws -> String { var f = Flow(s); return try f.value(0) as? String ?? s }

    private mutating func textBlock(_ head: String, _ indent: Int) -> String {
        var n = lines[at].number, rows: [String] = [], inner: Int?
        if let d = head.first(where: \.isNumber)?.wholeNumberValue, d > 0 { inner = max(indent, 0) + d }
        while n < raw.count {
            let l = raw[n], lead = l.prefix { $0 == " " }.count, blank = l.allSatisfy { $0 == " " }
            if !blank { if inner == nil, lead > indent { inner = lead }; if lead < (inner ?? indent + 1) { break } }
            rows.append(blank ? "" : String(l.dropFirst(inner ?? 0))); n += 1
        }
        while at < lines.count, lines[at].number <= n { at += 1 }
        let tail = rows.reversed().prefix { $0.isEmpty }.count
        let body = rows.dropLast(tail)
        var text = ""
        if head.hasPrefix(">") {
            for (i, r) in body.enumerated() {
                if i == 0 { text = r; continue }
                let before = body[body.startIndex + i - 1]
                if r.isEmpty { text += "\n" } else if before.isEmpty { text += r } else { text += (r.hasPrefix(" ") || before.hasPrefix(" ") ? "\n" : " ") + r }
            }
        } else { text = body.joined(separator: "\n") }
        if head.contains("-") { return text }
        return text + (head.contains("+") ? String(repeating: "\n", count: tail + 1) : body.isEmpty ? "" : "\n")
    }

    /// { } and [ ] and quotes, on one line.
    private struct Flow {
        let c: [Character]; var i = 0
        init(_ s: String) { c = Array(s) }
        mutating func space() { while i < c.count, c[i] == " " || c[i] == "\t" || c[i] == "\n" { i += 1 } }
        private var bad: Error { Converter.Failure(message: "Not valid YAML") }
        mutating func value(_ depth: Int) throws -> Any {
            space()
            guard i < c.count, depth < 100 else { throw bad }
            switch c[i] {
            case "[":
                i += 1; var out: [Any] = []
                while true {
                    space(); guard i < c.count else { throw bad }
                    if c[i] == "]" { i += 1; return out }
                    out.append(try value(depth + 1)); space()
                    guard i < c.count, c[i] == "," || c[i] == "]" else { throw bad }
                    if c[i] == "," { i += 1 }
                }
            case "{":
                i += 1; var out: [String: Any] = [:]
                while true {
                    space(); guard i < c.count else { throw bad }
                    if c[i] == "}" { i += 1; return out }
                    let k = c[i] == "\"" || c[i] == "'" ? try string() : plain(":"); space()
                    guard i < c.count else { throw bad }
                    if c[i] == ":" { i += 1; space(); out[k] = i < c.count && (c[i] == "," || c[i] == "}") ? NSNull() : try value(depth + 1) } else { out[k] = NSNull() }
                    space()
                    guard i < c.count, c[i] == "," || c[i] == "}" else { throw bad }
                    if c[i] == "," { i += 1 }
                }
            case "\"", "'": return try string()
            case "&", "*", "!": throw Converter.Failure(message: "This YAML uses features Mac Hub can't read")
            default:
                let start = i, p = plain("")
                guard i > start else { throw bad }
                return DataFormats.scalar(p)
            }
        }
        private mutating func plain(_ stop: String) -> String {
            var s = ""
            while i < c.count, !",]}[{".contains(c[i]), !(c[i] == ":" && (!stop.isEmpty || i + 1 >= c.count || c[i + 1] == " ")) { s.append(c[i]); i += 1 }
            return s.trimmingCharacters(in: .whitespaces)
        }
        private mutating func string() throws -> String {
            let q = c[i]; i += 1; var s = ""
            while i < c.count {
                let x = c[i]; i += 1
                if x == q { if q == "'", i < c.count, c[i] == "'" { s.append("'"); i += 1; continue }; return s }
                guard x == "\\", q == "\"" else { s.append(x); continue }
                guard i < c.count else { break }
                let e = c[i]; i += 1
                switch e {
                case "n": s += "\n"; case "t": s += "\t"; case "r": s += "\r"; case "0": s += "\0"; case "e": s += "\u{1B}"
                case "x", "u", "U":
                    let n = e == "x" ? 2 : e == "u" ? 4 : 8
                    guard i + n <= c.count, var v = UInt32(String(c[i..<i + n]), radix: 16) else { throw bad }
                    i += n
                    // Emoji are often written as two halves, as in JSON.
                    if (0xD800..<0xDC00).contains(v), i + 6 <= c.count, c[i] == "\\", c[i + 1] == "u", let low = UInt32(String(c[i + 2..<i + 6]), radix: 16), (0xDC00..<0xE000).contains(low) {
                        v = 0x10000 + (v - 0xD800) << 10 + (low - 0xDC00); i += 6
                    }
                    s.unicodeScalars.append(UnicodeScalar(v) ?? "\u{FFFD}")
                default: s.append(e)
                }
            }
            throw bad
        }
    }
}

/// TOML, the format of Cargo.toml and pyproject.toml. Dates stay text.
struct TOML {
    private final class Table { var values: [String: Any] = [:]; var closed = false }
    private final class List { var items: [Table] = [] }
    private let c: [Character]; private var i = 0

    static func parse(_ text: String) throws -> Any {
        var t = TOML(c: Array(text.replacingOccurrences(of: "\r\n", with: "\n")))
        return plain(try t.document())
    }
    private init(c: [Character]) { self.c = c }

    private static func plain(_ v: Any) -> Any {
        if let t = v as? Table { return t.values.mapValues(plain) }
        if let l = v as? List { return l.items.map { plain($0) } }
        if let a = v as? [Any] { return a.map(plain) }
        return v
    }
    private func fail(_ why: String = "Not valid TOML") -> Error { DataFormats.fail(why, c[..<min(i, c.count)].filter { $0 == "\n" }.count + 1) }
    private var now: Character? { i < c.count ? c[i] : nil }
    private func ahead(_ s: String) -> Bool { i + s.count <= c.count && String(c[i..<i + s.count]) == s }

    private mutating func space(lines: Bool = false) {
        while let x = now {
            if x == " " || x == "\t" || (lines && x == "\n") { i += 1 }
            else if x == "#", lines || true { while let y = now, y != "\n" { _ = y; i += 1 } }
            else { return }
        }
    }

    private mutating func document() throws -> Table {
        let root = Table(); var here = root, level = 0      // how deep `here` can be
        while true {
            space(lines: true)
            guard let x = now else { return root }
            if x == "[" {
                let many = ahead("[["); i += many ? 2 : 1
                let path = try keys()
                guard ahead(many ? "]]" : "]") else { throw fail() }
                i += many ? 2 : 1
                level = path.count * 2
                let parent = try walk(root, path.dropLast()), name = path.last!
                if many {
                    let list = parent.values[name] as? List ?? List()
                    guard parent.values[name] == nil || parent.values[name] is List else { throw fail("“\(name)” is there twice") }
                    here = Table(); list.items.append(here); parent.values[name] = list
                } else {
                    here = try walk(parent, [name])
                    guard !here.closed else { throw fail("“\(name)” is there twice") }
                    here.closed = true
                }
            } else {
                let path = try keys()
                guard now == "=" else { throw fail() }
                i += 1
                let v = try value(level + path.count), t = try walk(here, path.dropLast())
                guard t.values[path.last!] == nil else { throw fail("“\(path.last!)” is there twice") }
                t.values[path.last!] = v
            }
            space()
            guard now == nil || now == "\n" else { throw fail() }
        }
    }

    private func walk(_ from: Table, _ path: some Sequence<String>) throws -> Table {
        var t = from
        for k in path {
            if let next = t.values[k] as? Table { t = next } else if let l = t.values[k] as? List, let last = l.items.last { t = last }
            else if t.values[k] == nil { let n = Table(); t.values[k] = n; t = n } else { throw fail("“\(k)” is there twice") }
        }
        return t
    }

    private mutating func keys() throws -> [String] {
        var out: [String] = []
        while true {
            space()
            if now == "\"" || now == "'" { out.append(try string()) } else {
                let start = i
                while let x = now, x.isLetter || x.isNumber || x == "_" || x == "-" { i += 1 }
                guard i > start else { throw fail() }
                out.append(String(c[start..<i]))
            }
            space()
            guard out.count < 100 else { throw fail() }
            if now == "." { i += 1 } else { return out }
        }
    }

    private mutating func string() throws -> String {
        let q = c[i], long = ahead(String(repeating: q, count: 3)), end = String(repeating: q, count: long ? 3 : 1)
        i += end.count
        if long, now == "\n" { i += 1 }
        var s = ""
        while let x = now {
            if ahead(end) {
                i += end.count
                while long, now == q { s.append(q); i += 1 }      // up to two quotes may stand before the end
                return s
            }
            if x == "\n", !long { break }
            i += 1
            guard x == "\\", q == "\"" else { s.append(x); continue }
            guard let e = now else { break }
            i += 1
            switch e {
            case "n": s += "\n"; case "t": s += "\t"; case "r": s += "\r"; case "b": s += "\u{8}"; case "f": s += "\u{C}"; case "e": s += "\u{1B}"
            case "u", "U", "x":
                let n = e == "x" ? 2 : e == "u" ? 4 : 8
                guard i + n <= c.count, let v = UInt32(String(c[i..<i + n]), radix: 16).flatMap(UnicodeScalar.init) else { throw fail() }
                s.unicodeScalars.append(v); i += n
            case "\n", " ", "\t": while let y = now, y == "\n" || y == " " || y == "\t" { _ = y; i += 1 }
            default: s.append(e)
            }
        }
        throw fail("A quote isn't closed")
    }

    private mutating func value(_ depth: Int) throws -> Any {
        space()
        guard let x = now, depth < 100 else { throw fail() }
        if x == "\"" || x == "'" { return try string() }
        if x == "[" {
            i += 1; var out: [Any] = []
            while true {
                space(lines: true)
                if now == "]" { i += 1; return out }
                out.append(try value(depth + 1)); space(lines: true)
                if now == "," { i += 1 } else if now != "]" { throw fail() }
            }
        }
        if x == "{" {
            i += 1; let t = Table()
            while true {
                space(lines: true)
                if now == "}" { i += 1; return t }
                let path = try keys()
                guard now == "=" else { throw fail() }
                i += 1
                try walk(t, path.dropLast()).values[path.last!] = value(depth + path.count); space(lines: true)
                if now == "," { i += 1 } else if now != "}" { throw fail() }
            }
        }
        let start = i
        while let y = now, !",]}#\n".contains(y) { i += 1 }
        let s = String(c[start..<i]).trimmingCharacters(in: .whitespaces)
        if s == "true" { return true }; if s == "false" { return false }
        let n = s.replacingOccurrences(of: "_", with: "")
        for (mark, base) in [("0x", 16), ("0o", 8), ("0b", 2)] where n.hasPrefix(mark) { if let v = Int(n.dropFirst(2), radix: base) { return v } }
        if n.range(of: #"^[-+]?\d+$"#, options: .regularExpression) != nil, let v = Int(n) { return v }
        if n.range(of: #"^[-+]?\d+(\.\d+)?([eE][-+]?\d+)?$"#, options: .regularExpression) != nil, let v = Double(n), v.isFinite { return v }
        // Dates, times, inf and nan have no place in JSON: they stay as they are written.
        if s.range(of: #"^(\d{4}-\d\d-\d\d([T ]\d\d:\d\d(:\d\d(\.\d+)?)?(Z|[-+]\d\d:\d\d)?)?|\d\d:\d\d(:\d\d(\.\d+)?)?|[-+]?(inf|nan))$"#, options: [.regularExpression, .caseInsensitive]) != nil { return s }
        throw fail()
    }

    static func write(_ v: Any) throws -> String {
        guard let d = Structured.stripNulls(v) as? [String: Any] else { throw Converter.Failure(message: "TOML needs named values, and this file is a list") }
        func quote(_ s: String) -> String { Structured.quote(s) }
        func key(_ k: String) -> String { !k.isEmpty && k.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") } ? k : quote(k) }
        func inline(_ v: Any) -> String {
            switch v {
            case let d as [String: Any]: return "{ " + d.sorted { $0.key < $1.key }.map { "\(key($0.key)) = \(inline($0.value))" }.joined(separator: ", ") + " }"
            case let a as [Any]: return "[" + a.map(inline).joined(separator: ", ") + "]"
            case let s as String: return quote(s)
            default: return Structured.cell(v)
            }
        }
        func table(_ d: [String: Any], _ path: [String]) -> String {
            var out = "", later = ""
            for (k, v) in d.sorted(by: { $0.key < $1.key }) {
                let p = path + [key(k)]
                if let sub = v as? [String: Any], !sub.isEmpty { later += "\n[\(p.joined(separator: "."))]\n" + table(sub, p) }
                else if let list = v as? [Any], !list.isEmpty, list.allSatisfy({ $0 is [String: Any] }) {
                    for case let item as [String: Any] in list { later += "\n[[\(p.joined(separator: "."))]]\n" + table(item, p) }
                } else { out += "\(key(k)) = \(v is [String: Any] ? "{}" : inline(v))\n" }
            }
            return out + later
        }
        let s = table(d, [])
        return s.hasPrefix("\n") ? String(s.dropFirst()) : s
    }
}

// MARK: - Subtitles

/// Subtitles as lines with a start and an end in milliseconds.
struct Subtitles {
    struct Cue { var start: Int, end: Int, text: String }
    var cues: [Cue]

    static let extensions: Set<String> = ["srt", "vtt", "ass", "ssa", "sbv", "lrc"]

    /// "1:02:03,456", "02:03.4" and "1:02:03.45" → milliseconds.
    static func time(_ s: some StringProtocol) -> Int? {
        let halves = s.trimmingCharacters(in: .whitespaces).split(whereSeparator: { $0 == "," || $0 == "." })
        guard (1...2).contains(halves.count) else { return nil }
        let parts = halves[0].split(separator: ":", omittingEmptySubsequences: false).map { $0.count <= 6 ? Int($0) : nil }
        guard (2...3).contains(parts.count), !parts.contains(where: { $0 == nil || $0! < 0 }) else { return nil }
        let ms = halves.count == 2 ? Int(halves[1].prefix(3).padding(toLength: 3, withPad: "0", startingAt: 0)) : 0
        return ms.map { parts.reduce(0) { $0 * 60 + $1! } * 1000 + $0 }
    }

    private static func clock(_ ms: Int, _ mark: String, digits: Int = 3, hours: Int = 2) -> String {
        let f = digits == 3 ? ms % 1000 : ms % 1000 / 10
        return String(format: "%0\(hours)d:%02d:%02d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60) + mark + String(format: "%0\(digits)d", f)
    }

    init(_ raw: String, ext: String) throws {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        cues = []
        switch ext {
        case "ass", "ssa":
            var order: [String] = []
            for line in text.split(separator: "\n") {
                if line.hasPrefix("Format:") { order = line.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() } }
                guard line.hasPrefix("Dialogue:"), let s = order.firstIndex(of: "start"), let e = order.firstIndex(of: "end") else { continue }
                let f = line.dropFirst(9).split(separator: ",", maxSplits: order.count - 1, omittingEmptySubsequences: false)
                guard f.count == order.count, let start = Self.time(f[s]), let end = Self.time(f[e]) else { continue }
                let words = String(f.last!).replacingOccurrences(of: #"\{[^}]*\}"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\h", with: " ")
                cues.append(Cue(start: start, end: end, text: words))
            }
            cues.sort { $0.start < $1.start }
        case "lrc":
            for line in text.split(separator: "\n") {
                var rest = line[...], times: [Int] = []
                while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                    if let t = Self.time(rest[rest.index(after: rest.startIndex)..<close]) { times.append(t) }
                    rest = rest[rest.index(after: close)...]
                }
                cues += times.map { Cue(start: $0, end: $0, text: rest.trimmingCharacters(in: .whitespaces)) }
            }
            cues.sort { $0.start < $1.start }
            // Lyrics only say when a line starts: it stays until the next one.
            for i in cues.indices { cues[i].end = i + 1 < cues.count ? cues[i + 1].start : cues[i].start + 5000 }
            cues.removeAll { $0.text.isEmpty }
        default:
            for block in text.components(separatedBy: "\n\n") {
                let lines = block.components(separatedBy: "\n").filter { !$0.isEmpty }
                for (i, l) in lines.enumerated() {
                    let ends = ext == "sbv" ? l.components(separatedBy: ",") : l.components(separatedBy: "-->")
                    guard ends.count == 2, let start = Self.time(ends[0]), let end = Self.time(ends[1].trimmingCharacters(in: .whitespaces).split(separator: " ").first ?? "") else { continue }
                    cues.append(Cue(start: start, end: end, text: lines[(i + 1)...].joined(separator: "\n")))
                    break
                }
            }
        }
        guard !cues.isEmpty else { throw Converter.Failure(message: "No subtitles found in this file") }
    }

    func write(_ target: String) throws -> String {
        /// Only SRT and VTT know <i> and <b>.
        func bare(_ s: String) -> String { s.replacingOccurrences(of: #"</?[A-Za-z][^>]*>"#, with: "", options: .regularExpression) }
        switch target {
        case "srt": return cues.enumerated().map { "\($0 + 1)\n\(Self.clock($1.start, ",")) --> \(Self.clock($1.end, ","))\n\($1.text)\n" }.joined(separator: "\n")
        case "vtt": return "WEBVTT\n\n" + cues.map { "\(Self.clock($0.start, ".")) --> \(Self.clock($0.end, "."))\n\($0.text)\n" }.joined(separator: "\n")
        case "sbv": return cues.map { "\(Self.clock($0.start, ".", hours: 1)),\(Self.clock($0.end, ".", hours: 1))\n\(bare($0.text))\n" }.joined(separator: "\n")
        case "lrc":
            return cues.map { String(format: "[%02d:%02d.%02d]", $0.start / 60_000, $0.start / 1000 % 60, $0.start % 1000 / 10) + bare($0.text).replacingOccurrences(of: "\n", with: " ") + "\n" }.joined()
        case "ass":
            return """
            [Script Info]
            ScriptType: v4.00+
            PlayResX: 1280
            PlayResY: 720

            [V4+ Styles]
            Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
            Style: Default,Helvetica,48,&H00FFFFFF,&H000000FF,&H00000000,&H64000000,0,0,0,0,100,100,0,0,1,2,1,2,40,40,40,1

            [Events]
            Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text

            """ + cues.map {
                "Dialogue: 0,\(Self.clock($0.start, ".", digits: 2, hours: 1)),\(Self.clock($0.end, ".", digits: 2, hours: 1)),Default,,0,0,0,,\(bare($0.text).replacingOccurrences(of: "\n", with: "\\N"))\n"
            }.joined()
        case "txt": return cues.map { bare($0.text).replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\n") + "\n"
        case "csv": return DataDocs.csv([["Start", "End", "Text"]] + cues.map { [Self.clock($0.start, "."), Self.clock($0.end, "."), bare($0.text)] }, delimiter: ",")
        default: throw Converter.Failure(message: "Can't make \(target.uppercased()) from subtitles")
        }
    }
}
