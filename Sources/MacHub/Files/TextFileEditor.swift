import AppKit
import SwiftUI

/// How a text file was written, so that it is written the same way again.
struct TextStyle: Equatable {
    var encoding = String.Encoding.utf8
    /// The bytes in front of the text that tell its encoding, if there are any.
    var mark = Data()
    /// What ends a line. nil: the file mixes them, so they stay as they are.
    var newline: String? = "\n"

    static func read(_ data: Data) -> (text: String, style: TextStyle) {
        let (raw, encoding, mark) = TextFile.decode(data)
        var both = 0, feeds = 0, returns = 0, last: UInt16 = 0
        for c in raw.utf16 {
            if c == 10 { if last == 13 { both += 1; returns -= 1 } else { feeds += 1 } }
            if c == 13 { returns += 1 }
            last = c
        }
        var style = TextStyle(encoding: encoding, mark: mark)
        style.newline = [both, feeds, returns].filter { $0 > 0 }.count > 1 ? nil : both > 0 ? "\r\n" : returns > 0 ? "\r" : "\n"
        guard let end = style.newline, end != "\n" else { return (raw, style) }
        return (raw.replacingOccurrences(of: end, with: "\n"), style)
    }

    /// `same` is false when the old encoding has no room for a letter in it, and UTF-8 is used.
    func data(_ text: String) -> (data: Data, same: Bool) {
        var s = text
        if let newline {
            s = s.replacingOccurrences(of: "\r\n", with: "\n")
            if newline != "\n" { s = s.replacingOccurrences(of: "\n", with: newline) }
        }
        if let d = s.data(using: encoding) { return (mark + d, true) }
        return (Data(s.utf8), false)
    }
}

enum JSONText {
    /// New line breaks and indents. The order, the numbers and the words stay as they were written.
    static func tidy(_ text: String) -> String {
        var out = String.UnicodeScalarView(), depth = 0, quoted = false, escaped = false, i = 0
        let all = Array(text.unicodeScalars)
        func isSpace(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\n" || c == "\r" || c == "\t" }
        func line() { out.append("\n"); for _ in 0..<depth { out.append(" "); out.append(" ") } }
        while i < all.count {
            let c = all[i]
            i += 1
            if quoted {
                out.append(c)
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { quoted = false }
                continue
            }
            switch c {
            case "\"": quoted = true; out.append(c)
            case "{", "[":
                out.append(c)
                while i < all.count, isSpace(all[i]) { i += 1 }
                if i < all.count, all[i] == "}" || all[i] == "]" { out.append(all[i]); i += 1 } else { depth += 1; line() }
            case "}", "]": depth = max(0, depth - 1); line(); out.append(c)
            case ",": out.append(c); line()
            case ":": out.append(c); out.append(" ")
            default: if !isSpace(c) { out.append(c) }
            }
        }
        out.append("\n")
        return String(out)
    }
}

/// Text, code and Markdown, and RTF with its styles.
@MainActor @Observable
final class TextFileEditor: NSObject, FileEditor, NSTextViewDelegate {
    enum Loaded {
        case plain(String, TextStyle)
        /// `loses`: macOS leaves out parts of the file, so it may not be written over.
        case rich(NSAttributedString, [NSAttributedString.DocumentAttributeKey: Any], loses: Bool)
    }
    /// Text formats that keep everything when macOS writes them.
    nonisolated private static let keeps: Set<String> = ["rtf", "rtfd"]

    let ext: String
    let copyOnly: String?
    let isRich: Bool
    private(set) var version = 0
    private(set) var counts = ""
    private(set) var verdict: (ok: Bool, text: String)?

    @ObservationIgnored private let scroll: NSScrollView
    @ObservationIgnored let textView: NSTextView
    @ObservationIgnored private var style = TextStyle()
    @ObservationIgnored private var attributes: [NSAttributedString.DocumentAttributeKey: Any] = [:]
    @ObservationIgnored private var counting: DispatchWorkItem?
    /// Its own, or ⌘Z would go on into the file that was open before.
    @ObservationIgnored private let steps = UndoManager()

    var hasHistory: Bool { false }

    /// Pictures, headers, footnotes, comments, changes and columns in an RTF: macOS reads the text around them and drops the rest.
    nonisolated static func hasMore(_ rtf: Data) -> Bool {
        String(decoding: rtf, as: UTF8.self).range(of: #"\\(pict|object|shp|header[lrf]?|footer[lrf]?|footnote|annotation|revised|deleted|cols[2-9])(?![a-z])"#, options: .regularExpression) != nil
    }

    nonisolated static func load(_ url: URL, kind: Converter.Kind) throws -> Loaded {
        let ext = url.pathExtension.lowercased()
        if kind == .richText, !["html", "htm", "xhtml"].contains(ext) {
            guard keeps.contains(ext) else { return .rich(try TextDocs.loadSafely(url), [:], loses: false) }
            try TextDocs.check(url)
            var found: NSDictionary?
            let text = try NSAttributedString(url: url, options: [:], documentAttributes: &found)
            let raw = try? Data(contentsOf: url.hasDirectoryPath ? url.appendingPathComponent("TXT.rtf") : url)
            return .rich(text, found as? [NSAttributedString.DocumentAttributeKey: Any] ?? [:], loses: raw.map(hasMore) ?? false)
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= 30_000_000 else { throw Converter.Failure(message: "\(url.lastPathComponent) is too big to edit here") }
        let data = try Data(contentsOf: url)
        guard TextFile.looksLikeText(data.prefix(65_536)) else { throw Converter.Failure(message: "\(url.lastPathComponent) isn't text, so it can't be edited here") }
        let (text, style) = TextStyle.read(data)
        return .plain(text, style)
    }

    init(_ loaded: Loaded, ext: String) {
        let scroll = NSTextView.scrollableTextView(), textView = scroll.documentView as! NSTextView
        self.scroll = scroll
        self.textView = textView
        textView.useOlderEngine()
        switch loaded {
        case .plain(let text, let style):
            self.style = style
            isRich = false
            self.ext = ext
            copyOnly = nil
            textView.isRichText = false
            textView.textColor = .textColor
            textView.string = text
        case .rich(let text, let attributes, let loses):
            self.attributes = attributes
            isRich = true
            let own = Self.keeps.contains(ext)
            self.ext = own ? ext : ["docx", "odt", "doc"].contains(ext) ? ext : "docx"
            copyOnly = own && !loses ? nil : "This \(own ? "document holds" : "kind of document can hold") more than Mac Hub knows, such as pictures, comments or headers. So the original stays as it is, and your changes go into a copy."
            textView.isRichText = true
            textView.importsGraphics = ext == "rtfd"
            textView.usesAdaptiveColorMappingForDarkAppearance = true
            textView.textStorage?.setAttributedString(text)
        }
        super.init()
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.textContainerInset = NSSize(width: 12, height: 12)
        // A file must hold what was typed, not what a word processor would make of it.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.delegate = self
        useTextSize()
        count()
    }

    /// For plain text and code. A document with styles has sizes of its own, and they are saved.
    func useTextSize() {
        guard !isRich else { return }
        let size = FileSettings.shared.textSize
        textView.font = ["", "txt", "text", "md", "markdown"].contains(ext) ? .systemFont(ofSize: size) : .monospacedSystemFont(ofSize: size - 1, weight: .regular)
    }

    func undoManager(for view: NSTextView) -> UndoManager? { steps }

    func textDidChange(_ notification: Notification) {
        version += 1
        verdict = nil
        counting?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.count() } }
        counting = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func count() {
        let text = textView.string
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var lines = text.isEmpty ? 0 : 1, words = 0, inWord = false
            for c in text.unicodeScalars {
                if c == "\n" { lines += 1 }
                let space = c.properties.isWhitespace
                if !space, !inWord { words += 1 }
                inWord = !space
            }
            let result = "\(lines.formatted()) line\(lines == 1 ? "" : "s"), \(words.formatted()) word\(words == 1 ? "" : "s")"
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.counts = result } }
        }
    }

    // MARK: Saving

    func output() throws -> (URL) throws -> Void {
        if isRich {
            let text = NSAttributedString(attributedString: textView.attributedString()), ext = ext
            var attributes = attributes
            attributes[.documentType] = ext == "rtfd" ? NSAttributedString.DocumentType.rtfd : .rtf
            return { out in
                let all = NSRange(location: 0, length: text.length)
                switch ext {
                case "rtf": try text.data(from: all, documentAttributes: attributes).write(to: out)
                case "rtfd": try text.fileWrapper(from: all, documentAttributes: attributes).write(to: out, options: .atomic, originalContentsURL: nil)
                default: try TextDocs.write(text, as: ext, to: out)
                }
            }
        }
        let (data, same) = style.data(textView.string)
        if !same {
            style = TextStyle(encoding: .utf8, newline: style.newline)
            Toast.show("Saved as UTF-8: the old encoding doesn't have all of these letters")
        }
        return { try data.write(to: $0) }
    }

    func close() { textView.delegate = nil }

    // MARK: Tools

    private func find(_ action: NSTextFinder.Action) {
        textView.window?.makeFirstResponder(textView)
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        textView.performTextFinderAction(sender)
    }

    /// Whether the text follows the rules of its format.
    private var checks: Bool { !isRich && ["json", "geojson", "yaml", "yml", "toml", "plist", "xml", "jsonl", "ndjson"].contains(ext) }

    private func check() {
        let text = textView.string, ext = ext
        verdict = nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result: (Bool, String)
            do {
                let dir = try DataDocs.tempDir(), file = dir.appendingPathComponent("text." + ext)
                defer { try? FileManager.default.removeItem(at: dir) }
                try text.write(to: file, atomically: false, encoding: .utf8)
                _ = try Structured.load(file)
                result = (true, "No mistakes found")
            } catch {
                result = (false, (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? error.localizedDescription)
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.verdict = result } }
        }
    }

    private func tidy() {
        let text = textView.string
        guard (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)) != nil else { return check() }
        replaceAll(JSONText.tidy(text))
        verdict = (true, "Tidied up")
    }

    /// As if it were typed, so that it can be undone.
    private func replaceAll(_ new: String) {
        let all = NSRange(location: 0, length: (textView.string as NSString).length)
        guard new != textView.string, textView.shouldChangeText(in: all, replacementString: new) else { return }
        textView.textStorage?.replaceCharacters(in: all, with: new)
        textView.didChangeText()
    }

    private func toggle(_ trait: NSFontTraitMask) {
        guard let storage = textView.textStorage else { return }
        let manager = NSFontManager.shared, range = textView.selectedRange(), plain = NSFont.systemFont(ofSize: 12)
        func has(_ font: NSFont) -> Bool { manager.traits(of: font).contains(trait) }
        func changed(_ font: NSFont, _ on: Bool) -> NSFont { on ? manager.convert(font, toHaveTrait: trait) : manager.convert(font, toNotHaveTrait: trait) }
        textView.window?.makeFirstResponder(textView)
        guard range.length > 0 else {
            let font = textView.typingAttributes[.font] as? NSFont ?? plain
            textView.typingAttributes[.font] = changed(font, !has(font))
            return
        }
        guard textView.shouldChangeText(in: range, replacementString: nil) else { return }
        let on = !has(storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont ?? plain)
        var fonts: [(NSRange, NSFont)] = []
        storage.enumerateAttribute(.font, in: range) { value, part, _ in fonts.append((part, changed(value as? NSFont ?? plain, on))) }
        storage.beginEditing()
        for (part, font) in fonts { storage.addAttribute(.font, value: font, range: part) }
        storage.endEditing()
        textView.didChangeText()
    }

    // MARK: Views

    var canvas: AnyView { AnyView(HostedView(view: scroll)) }
    var panel: AnyView { AnyView(Panel(editor: self)) }

    private struct Panel: View {
        let editor: TextFileEditor

        var body: some View {
            Card(title: "Text", symbol: "text.alignleft") {
                Hint(editor.counts)
                HStack {
                    Button("Find") { editor.find(.showFindInterface) }.keyboardShortcut("f")
                    Button("Replace") { editor.find(.showReplaceInterface) }.keyboardShortcut("f", modifiers: [.command, .option])
                }
            }
            if editor.isRich {
                Card(title: "Style", symbol: "textformat") {
                    HStack {
                        Button { editor.toggle(.boldFontMask) } label: { Image(systemName: "bold") }.keyboardShortcut("b").accessibilityLabel("Bold")
                        Button { editor.toggle(.italicFontMask) } label: { Image(systemName: "italic") }.keyboardShortcut("i").accessibilityLabel("Italic")
                        Button { editor.textView.underline(nil) } label: { Image(systemName: "underline") }.keyboardShortcut("u").accessibilityLabel("Underline")
                        Spacer()
                        Button { editor.textView.alignLeft(nil) } label: { Image(systemName: "text.alignleft") }.accessibilityLabel("Align left")
                        Button { editor.textView.alignCenter(nil) } label: { Image(systemName: "text.aligncenter") }.accessibilityLabel("Centre")
                        Button { editor.textView.alignRight(nil) } label: { Image(systemName: "text.alignright") }.accessibilityLabel("Align right")
                    }
                    HStack {
                        Button("Fonts…") { focus(); NSFontManager.shared.orderFrontFontPanel(nil) }
                        Button("Colours…") { focus(); NSApp.orderFrontColorPanel(nil) }
                    }
                    Hint("Select text first, then choose its style.")
                }
            }
            if editor.checks {
                Card(title: editor.ext.uppercased(), symbol: "checkmark.seal") {
                    HStack {
                        Button("Check") { editor.check() }
                        if editor.ext == "json" || editor.ext == "geojson" { Button("Tidy Up") { editor.tidy() } }
                    }
                    if let verdict = editor.verdict {
                        Label(verdict.text, systemImage: verdict.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(verdict.ok ? .green : .orange)
                    }
                }
            }
        }

        private func focus() { editor.textView.window?.makeFirstResponder(editor.textView) }
    }
}
