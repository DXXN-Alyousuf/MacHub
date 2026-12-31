import AppKit
import PDFKit
import SwiftUI

/// Blacked-out parts of a PDF. A black box over words hides nothing: they are still in the file. So a page with one becomes a picture.
enum BlackOut {
    static let name = "machub-black-out"

    static func box(_ bounds: CGRect) -> PDFAnnotation {
        let a = PDFAnnotation(bounds: bounds, forType: .square, withProperties: nil)
        a.color = .black
        a.interiorColor = .black
        a.userName = name
        return a
    }

    static func isOne(_ a: PDFAnnotation) -> Bool { a.userName == name }

    /// The page as it looks, with the boxes drawn over everything.
    static func picture(of page: PDFPage) throws -> CGImage {
        guard let (box, scale) = Converter.pageSize(page, wanted: 200 / 72) else { throw Converter.Failure(message: "A page has no size") }
        let turned = page.rotation % 180 != 0, w = Int((turned ? box.height : box.width) * scale), h = Int((turned ? box.width : box.height) * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw PhotoEdit.failure }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        ctx.saveGState()
        page.draw(with: .cropBox, to: ctx)
        ctx.restoreGState()
        // Once more by hand, so that it doesn't depend on how boxes are drawn.
        ctx.concatenate(page.transform(for: .cropBox))
        ctx.setFillColor(gray: 0, alpha: 1)
        for a in page.annotations where isOne(a) { ctx.fill(a.bounds) }
        guard let made = ctx.makeImage() else { throw PhotoEdit.failure }
        return made
    }

    /// The document as it should be saved, or only `some` of its pages. With black boxes, or `clean`, it is built anew, so that nothing of the old pages is left in the file.
    static func finished(_ doc: PDFDocument, pages some: [PDFPage]? = nil, clean: Bool) throws -> Data {
        let pages = some ?? (0..<doc.pageCount).compactMap { doc.page(at: $0) }, hidden = Set(pages.filter { $0.annotations.contains(where: isOne) }.map(ObjectIdentifier.init))
        let failure = Converter.Failure(message: "Couldn't write the PDF")
        guard clean || some != nil || !hidden.isEmpty else {
            guard let data = doc.dataRepresentation() else { throw failure }
            return data
        }
        let new = PDFDocument()
        var places: [ObjectIdentifier: PDFPage] = [:]
        for page in pages {
            let next: PDFPage?
            if hidden.contains(ObjectIdentifier(page)) {
                let cg = try picture(of: page), box = page.bounds(for: .cropBox), turned = page.rotation % 180 != 0
                next = PDFPage(image: NSImage(cgImage: cg, size: turned ? NSSize(width: box.height, height: box.width) : box.size))
            } else { next = page.copy() as? PDFPage }
            guard let next else { throw failure }
            new.insert(next, at: new.pageCount)
            places[ObjectIdentifier(page)] = next
        }
        /// The same place in the new document. A page that became a picture has another corner to count from, so there it is the top.
        func moved(_ d: PDFDestination?) -> PDFDestination? {
            guard let d, let old = d.page, let page = places[ObjectIdentifier(old)] else { return nil }
            let new = PDFDestination(page: page, at: hidden.contains(ObjectIdentifier(old)) ? CGPoint(x: 0, y: page.bounds(for: .cropBox).maxY) : d.point)
            new.zoom = d.zoom
            return new
        }
        // A copied link still holds on to the old page, with everything on it. Where it leads is only sure in the old document.
        for page in pages where !hidden.contains(ObjectIdentifier(page)) {
            guard let next = places[ObjectIdentifier(page)] else { continue }
            func goal(_ a: PDFAnnotation) -> PDFDestination? { a.type == "Link" ? (a.action as? PDFActionGoTo)?.destination ?? a.destination : nil }
            let inside = page.annotations.compactMap { a in goal(a).map { (box: a.bounds, to: $0) } }
            for link in next.annotations where link.type == "Link" && (goal(link) != nil || link.action is PDFActionGoTo || inside.contains { $0.box == link.bounds }) { next.removeAnnotation(link) }
            for link in inside {
                guard let to = moved(link.to) else { continue }
                let fresh = PDFAnnotation(bounds: link.box, forType: .link, withProperties: nil)
                fresh.action = PDFActionGoTo(destination: to)
                next.addAnnotation(fresh)
            }
        }
        /// Bookmarks to a hidden page go: their names are often its words.
        var left = 20_000
        func bookmark(_ old: PDFOutline, _ depth: Int) -> PDFOutline? {
            left -= 1
            guard left > 0, depth < 40 else { return nil }
            let mark = PDFOutline(), target = old.destination ?? (old.action as? PDFActionGoTo)?.destination
            if let page = target?.page, hidden.contains(ObjectIdentifier(page)) { return nil }
            mark.label = old.label
            if let to = moved(target) { mark.destination = to } else if let web = old.action as? PDFActionURL { mark.action = web }
            for i in 0..<old.numberOfChildren { if let child = old.child(at: i).flatMap({ bookmark($0, depth + 1) }) { mark.insertChild(child, at: mark.numberOfChildren) } }
            mark.isOpen = old.isOpen
            return target != nil && mark.destination == nil && mark.numberOfChildren == 0 ? nil : mark
        }
        if let root = doc.outlineRoot, let marks = bookmark(root, 0), marks.numberOfChildren > 0 { new.outlineRoot = marks }
        // A title can name what is hidden.
        if hidden.isEmpty { new.documentAttributes = doc.documentAttributes }
        guard let data = new.dataRepresentation() else { throw failure }
        return data
    }
}

/// Pages, marks, forms and signatures of a PDF.
@MainActor @Observable
final class PDFEditor: NSObject, FileEditor {
    enum Tool: Hashable { case select, highlight, pen, text, sign, blackOut, erase }
    struct Row: Identifiable { let page: PDFPage, number: Int; var id: ObjectIdentifier { ObjectIdentifier(page) } }

    let copyOnly: String?
    let ext = "pdf"
    var tool = Tool.select { didSet { view.window?.invalidateCursorRects(for: view) } }
    var colour = Color.red
    var thickness = 2.0
    var words = ""
    /// Lines of the signature, from 0 to 1 of the pad. It is kept only while Mac Hub is open.
    var signature: [[CGPoint]] = PDFEditor.lastSignature { didSet { Self.lastSignature = signature } }
    var selected: Set<ObjectIdentifier> = []
    private(set) var rows: [Row] = []
    /// Goes up when a small picture of a page must be drawn again.
    private(set) var look = 0
    private var history = History<(back: () -> Void, forth: () -> Void)>()
    /// Changes in the fields of a form, which PDFKit makes itself.
    private var typed = 0

    private static var lastSignature: [[CGPoint]] = []
    @ObservationIgnored let doc: PDFDocument
    @ObservationIgnored private let clean: Bool
    @ObservationIgnored fileprivate lazy var view = EditablePDFView(self)
    @ObservationIgnored private var fields: [String] = []
    @ObservationIgnored private var typing: [NSObjectProtocol] = []

    var version: Int { history.version &+ typed &* 1_000_000 }
    var canUndo: Bool { history.canUndo }
    var canRedo: Bool { history.canRedo }

    /// Asks for the password of a locked file.
    static func load(_ url: URL) throws -> PDFDocument {
        guard let doc = PDFDocument(url: url) else { throw Converter.Failure(message: "\(url.lastPathComponent) isn't a PDF that can be read") }
        let name = url.lastPathComponent
        while doc.isLocked || (doc.isEncrypted && !doc.allowsDocumentChanges && doc.permissionsStatus != .owner) {
            let alert = NSAlert(), field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
            alert.messageText = doc.isLocked ? "“\(name)” needs a password" : "“\(name)” is protected against changes"
            alert.informativeText = doc.isLocked ? "" : "Its owner's password is needed to edit it."
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            alert.addButton(withTitle: "Unlock")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { throw Converter.Failure(message: "\(name) is protected with a password") }
            if !doc.unlock(withPassword: field.stringValue) { NSSound.beep() }
        }
        guard doc.pageCount > 0 else { throw Converter.Failure(message: "\(name) has no pages") }
        return doc
    }

    init(_ doc: PDFDocument, ext: String) {
        self.doc = doc
        clean = doc.isEncrypted
        copyOnly = clean ? "This PDF has a password. Your changes go into a copy, which has none."
            : ext == "pdf" ? nil : "This is an Illustrator file. Your changes go into a new PDF."
        super.init()
        fields = values()
        refresh()
        let center = NotificationCenter.default
        typing = [center.addObserver(forName: NSText.didEndEditingNotification, object: nil, queue: .main) { [weak self] _ in
            // The field takes the new text a moment later.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.checkForm() } }
        }, center.addObserver(forName: NSText.didChangeNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                // A field that is being filled in counts as a change, too.
                if let self, let field = note.object as? NSView, field.isDescendant(of: self.view) { self.typed += 1 }
            }
        }]
    }

    func close() {
        typing.forEach(NotificationCenter.default.removeObserver)
        view.document = nil
    }

    // MARK: Steps

    private func step(_ forth: @escaping () -> Void, back: @escaping () -> Void) {
        forth()
        history.add((back, forth))
        refresh()
    }

    func undo() { if let s = history.undo() { s.back(); refresh() } }
    func redo() { if let s = history.redo() { s.forth(); refresh() } }

    private func refresh() {
        rows = (0..<doc.pageCount).compactMap { i in doc.page(at: i).map { Row(page: $0, number: i + 1) } }
        look += 1
        if view.document == nil { view.document = doc }
        view.layoutDocumentView()
        view.needsDisplay = true
    }

    private func values() -> [String] {
        (0..<doc.pageCount).flatMap { doc.page(at: $0)?.annotations ?? [] }.filter { $0.type == "Widget" }
            .map { "\($0.widgetStringValue ?? "")|\($0.buttonWidgetState.rawValue)" }
    }

    /// Fields that were filled in since the last look.
    func checkForm() {
        let now = values()
        if now != fields { fields = now; typed += 1 }
    }

    // MARK: Pages

    private var chosen: [Row] {
        let some = rows.filter { selected.contains($0.id) }
        if !some.isEmpty { return some }
        return view.currentPage.flatMap { page in rows.first { $0.page === page } }.map { [$0] } ?? []
    }

    /// Puts the pages in a new order, which may leave some out or have new ones.
    private func arrange(_ new: [PDFPage]) {
        let old = rows.map(\.page), doc = doc
        func put(_ pages: [PDFPage]) {
            while doc.pageCount > 0 { doc.removePage(at: doc.pageCount - 1) }
            for page in pages { doc.insert(page, at: doc.pageCount) }
        }
        step({ put(new) }, back: { put(old) })
    }

    func move(_ from: IndexSet, _ to: Int) {
        var pages = rows.map(\.page)
        pages.move(fromOffsets: from, toOffset: to)
        if pages != rows.map(\.page) { arrange(pages) }
    }

    func turn(_ by: Int) {
        let pages = chosen.map(\.page)
        func turn(_ n: Int) { for p in pages { p.rotation = (p.rotation + n + 360) % 360 } }
        if !pages.isEmpty { step({ turn(by) }, back: { turn(-by) }) }
    }

    func delete() {
        let gone = Set(chosen.map(\.id))
        guard gone.count < rows.count else { return Toast.show("A PDF needs at least one page", ok: false) }
        arrange(rows.filter { !gone.contains($0.id) }.map(\.page))
        selected = []
    }

    func addPages() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, .image]
        panel.allowsMultipleSelection = true
        panel.message = "Choose PDFs or pictures to add"
        guard panel.runModal() == .OK else { return }
        var new: [PDFPage] = []
        for url in panel.urls {
            if Converter.kind(of: url) == .pdf {
                guard let other = PDFDocument(url: url), !other.isLocked else { Toast.show("Can't open \(url.lastPathComponent)", ok: false); continue }
                new += (0..<other.pageCount).compactMap { other.page(at: $0)?.copy() as? PDFPage }
            } else if let cg = try? ImageTools.picture(url) {
                // As large as a sheet of paper, whatever the picture's size.
                let k = 792 / CGFloat(max(cg.width, cg.height))
                if let page = PDFPage(image: NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) * k, height: CGFloat(cg.height) * k))) { new.append(page) }
            } else { Toast.show("Can't open \(url.lastPathComponent)", ok: false) }
        }
        guard !new.isEmpty else { return }
        let at = chosen.last?.number ?? rows.count
        var pages = rows.map(\.page)
        pages.insert(contentsOf: new, at: at)
        arrange(pages)
    }

    /// The chosen pages as a file of their own, beside this one.
    func extract(_ source: URL) {
        let pages = chosen
        guard !pages.isEmpty else { return }
        do {
            let out = Converter.uniqueURL(dir: source.deletingLastPathComponent(), base: source.deletingPathExtension().lastPathComponent + " (pages)", ext: "pdf")
            try BlackOut.finished(doc, pages: pages.map(\.page), clean: false).write(to: out)
            Toast.show("Saved \(out.lastPathComponent)")
        } catch { Toast.show(error.localizedDescription, ok: false) }
    }

    func show(_ page: PDFPage) { view.go(to: page) }

    // MARK: Marks

    func add(_ a: PDFAnnotation, to page: PDFPage) { step({ page.addAnnotation(a) }, back: { page.removeAnnotation(a) }) }

    func erase(at p: CGPoint, on page: PDFPage) {
        // Links and form fields belong to the document.
        guard let a = page.annotation(at: p), !["Widget", "Link"].contains(a.type) else { return }
        step({ page.removeAnnotation(a) }, back: { page.addAnnotation(a) })
    }

    func highlight() {
        guard let selection = view.currentSelection else { return Toast.show("Select some words first", ok: false) }
        let new = selection.selectionsByLine().flatMap { line in
            line.pages.map { page -> (PDFPage, PDFAnnotation) in
                let a = PDFAnnotation(bounds: line.bounds(for: page), forType: .highlight, withProperties: nil)
                a.color = NSColor.systemYellow.withAlphaComponent(0.6)
                return (page, a)
            }
        }
        view.clearSelection()
        guard !new.isEmpty else { return }
        step({ for (page, a) in new { page.addAnnotation(a) } }, back: { for (page, a) in new { page.removeAnnotation(a) } })
    }

    /// Lines as a mark. The points of its path count from its own corner.
    static func ink(_ lines: [[CGPoint]], colour: NSColor, width: CGFloat) -> PDFAnnotation {
        let all = lines.flatMap { $0 }, x = all.map(\.x), y = all.map(\.y)
        let box = CGRect(x: x.min() ?? 0, y: y.min() ?? 0, width: (x.max() ?? 0) - (x.min() ?? 0), height: (y.max() ?? 0) - (y.min() ?? 0)).insetBy(dx: -width * 2, dy: -width * 2)
        let a = PDFAnnotation(bounds: box, forType: .ink, withProperties: nil)
        for line in lines {
            guard let first = line.first else { continue }
            let path = NSBezierPath()
            path.move(to: CGPoint(x: first.x - box.minX, y: first.y - box.minY))
            for p in line.dropFirst() { path.line(to: CGPoint(x: p.x - box.minX, y: p.y - box.minY)) }
            if line.count == 1 { path.line(to: CGPoint(x: first.x - box.minX + 0.1, y: first.y - box.minY)) }
            a.add(path)
        }
        a.color = colour
        let border = PDFBorder()
        border.lineWidth = width
        a.border = border
        return a
    }

    var ink: NSColor { NSColor(colour).usingColorSpace(.sRGB) ?? .red }

    func click(at p: CGPoint, on page: PDFPage) {
        switch tool {
        case .text:
            guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return Toast.show("Write the text in the panel first", ok: false) }
            let font = NSFont.systemFont(ofSize: 8 + thickness * 3), size = (words as NSString).size(withAttributes: [.font: font])
            let a = PDFAnnotation(bounds: CGRect(x: p.x, y: p.y - size.height, width: size.width + 10, height: size.height + 4), forType: .freeText, withProperties: nil)
            a.contents = words
            a.font = font
            a.fontColor = ink
            a.color = .clear
            add(a, to: page)
        case .sign:
            guard !signature.isEmpty else { return Toast.show("Write your signature in the panel first", ok: false) }
            let w: CGFloat = 170, h = w * SignaturePad.shape
            add(Self.ink(signature.map { $0.map { CGPoint(x: p.x + ($0.x - 0.5) * w, y: p.y + ($0.y - 0.5) * h) } }, colour: .black, width: 1.6), to: page)
        case .erase: erase(at: p, on: page)
        default: break
        }
    }

    // MARK: Saving

    func output() throws -> (URL) throws -> Void {
        if let field = view.window?.firstResponder as? NSText, field.isDescendant(of: view) {
            view.window?.makeFirstResponder(nil)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))      // until the form has the text
            fields = values()
        }
        // PDFKit wants its document on the main thread.
        let data = try BlackOut.finished(doc, clean: clean)
        return { try data.write(to: $0) }
    }

    // MARK: Views

    var canvas: AnyView { AnyView(Canvas(editor: self)) }
    var panel: AnyView { AnyView(Panel(editor: self)) }

    private struct Canvas: View {
        @Bindable var editor: PDFEditor

        var body: some View {
            HStack(spacing: 0) {
                List(selection: $editor.selected) {
                    ForEach(editor.rows) { row in
                        VStack(spacing: 4) {
                            Image(nsImage: small(row.page)).resizable().scaledToFit().frame(width: 84, height: 108)
                            Text("\(row.number)").font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                        .simultaneousGesture(TapGesture().onEnded { editor.show(row.page) })
                        .accessibilityElement(children: .ignore).accessibilityLabel("Page \(row.number)")
                    }
                    .onMove { editor.move($0, $1) }
                }
                .scrollContentBackground(.hidden)
                .frame(width: 136)
                HostedView(view: editor.view)
            }
        }

        private func small(_ page: PDFPage) -> NSImage {
            _ = editor.look      // drawn again after a change
            return page.thumbnail(of: CGSize(width: 168, height: 216), for: .cropBox)
        }
    }

    private struct Panel: View {
        @Bindable var editor: PDFEditor

        var body: some View {
            Card(title: "Pages", symbol: "doc.on.doc") {
                HStack {
                    Button { editor.turn(-90) } label: { Image(systemName: "rotate.left") }.help("Turn left").accessibilityLabel("Turn left")
                    Button { editor.turn(90) } label: { Image(systemName: "rotate.right") }.help("Turn right").accessibilityLabel("Turn right")
                    Button { editor.delete() } label: { Image(systemName: "trash") }.help("Delete pages").accessibilityLabel("Delete pages")
                    Spacer()
                    Button("Add…") { editor.addPages() }
                }
                Button("Save These Pages as a New PDF") { if let file = FileDesk.shared.current?.url { editor.extract(file) } }
                Hint("Drag pages in the list to move them. Hold ⌘ to choose more than one.")
            }
            Card(title: "Mark", symbol: "highlighter") {
                HStack(spacing: 6) {
                    ForEach([(Tool.select, "cursorarrow", "Select"), (.highlight, "highlighter", "Highlight"), (.pen, "scribble", "Pen"), (.text, "textformat", "Text"),
                             (.sign, "signature", "Sign"), (.erase, "eraser", "Remove a mark")], id: \.0) { tool, icon, name in
                        Toggle(isOn: Binding(get: { editor.tool == tool }, set: { _ in editor.tool = tool })) { Image(systemName: icon) }
                            .toggleStyle(.button).help(name).accessibilityLabel(name)
                    }
                }
                switch editor.tool {
                case .select: Hint("Click a field of a form to fill it in.")
                case .highlight: Hint("Drag over words to highlight them.")
                case .pen, .blackOut: EmptyView()
                case .text:
                    TextField("Text", text: $editor.words, prompt: Text("Your text"), axis: .vertical).textFieldStyle(.roundedBorder)
                    Hint("Write here, then click the place on the page.")
                case .sign:
                    SignatureField(lines: $editor.signature).frame(height: 250 * SignaturePad.shape)
                    HStack { Hint("Sign here, then click the place on the page. Mac Hub forgets it when you quit."); Spacer(); Button("Clear") { editor.signature = [] } }
                case .erase: Hint("Click a mark to remove it.")
                }
                if editor.tool == .pen || editor.tool == .text {
                    ColorPicker("Colour", selection: $editor.colour, supportsOpacity: false)
                    Amount(title: "Size", value: $editor.thickness, range: 0.5...12)
                }
            }
            Card(title: "Hide", symbol: "eye.slash") {
                Toggle(isOn: Binding(get: { editor.tool == .blackOut }, set: { editor.tool = $0 ? .blackOut : .select })) { Text("Black Out") }.toggleStyle(.button)
                Hint("Drag over what nobody should see. When you save, that page becomes a picture, so the words under the box are really gone from the file. The bookmarks to that page, and the title and author of the PDF, go too. " + (FileDesk.shared.copies ? "Your changes go into a copy: the original still has the words in it." : "The version before goes to the Trash with the words still in it: empty the Trash if nobody should find it."))
            }
        }
    }
}

/// Takes the pointer while a tool is chosen; otherwise it is an ordinary PDF view.
final class EditablePDFView: PDFView {
    private unowned let editor: PDFEditor
    private var page: PDFPage?, line: [CGPoint] = [], shown: PDFAnnotation?

    init(_ editor: PDFEditor) {
        self.editor = editor
        super.init(frame: .zero)
        autoScales = true
        displayMode = .singlePageContinuous
        backgroundColor = .clear
    }
    required init?(coder: NSCoder) { fatalError() }

    private var takesPointer: Bool { ![.select, .highlight].contains(editor.tool) }

    private func spot(_ event: NSEvent) -> (PDFPage, CGPoint)? {
        let p = convert(event.locationInWindow, from: nil)
        guard let on = page ?? self.page(for: p, nearest: false) else { return nil }
        return (on, convert(p, to: on))
    }

    override func mouseDown(with event: NSEvent) {
        guard takesPointer else {
            super.mouseDown(with: event)
            // It comes back when the button is up.
            if editor.tool == .highlight, currentSelection != nil { editor.highlight() }
            return editor.checkForm()
        }
        guard let (on, p) = spot(event) else { return }
        if editor.tool == .pen || editor.tool == .blackOut { page = on; line = [p] } else { editor.click(at: p, on: on) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard takesPointer else { return super.mouseDragged(with: event) }
        guard let page, let (_, p) = spot(event) else { return }
        line.append(p)
        if let shown { page.removeAnnotation(shown) }
        let new = mark()
        page.addAnnotation(new)
        shown = new
    }

    override func mouseUp(with event: NSEvent) {
        guard takesPointer else {
            super.mouseUp(with: event)
            if editor.tool == .highlight, currentSelection != nil { editor.highlight() }
            return editor.checkForm()
        }
        guard let page else { return }
        if let shown { page.removeAnnotation(shown) }
        let new = mark()
        if editor.tool == .pen || (new.bounds.width > 2 && new.bounds.height > 2) { editor.add(new, to: page) }
        (self.page, line, shown) = (nil, [], nil)
    }

    private func mark() -> PDFAnnotation {
        guard editor.tool == .blackOut, let a = line.first, let b = line.last else { return PDFEditor.ink([line], colour: editor.ink, width: editor.thickness) }
        return BlackOut.box(CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)))
    }

    override func setCursorFor(_ area: PDFAreaOfInterest) { if takesPointer { NSCursor.crosshair.set() } else { super.setCursorFor(area) } }
}

/// A small sheet to write a signature on.
final class SignaturePad: NSView {
    /// Height by width.
    static let shape: CGFloat = 0.4
    var lines: [[CGPoint]] = [] { didSet { needsDisplay = true } }
    var changed: ([[CGPoint]]) -> Void = { _ in }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        NSColor.black.setStroke()
        for line in lines {
            let path = NSBezierPath()
            path.lineWidth = 2
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            for (i, p) in line.enumerated() {
                let q = CGPoint(x: p.x * bounds.width, y: p.y * bounds.height)
                if i == 0 { path.move(to: q) } else { path.line(to: q) }
            }
            path.stroke()
        }
    }

    private func place(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(max(p.x / max(bounds.width, 1), 0), 1), y: min(max(p.y / max(bounds.height, 1), 0), 1))
    }
    override func mouseDown(with event: NSEvent) { lines.append([place(event)]) }
    override func mouseDragged(with event: NSEvent) { if !lines.isEmpty { lines[lines.count - 1].append(place(event)) } }
    override func mouseUp(with event: NSEvent) { changed(lines) }
}

private struct SignatureField: NSViewRepresentable {
    @Binding var lines: [[CGPoint]]

    func makeNSView(context: Context) -> SignaturePad {
        let pad = SignaturePad()
        pad.setAccessibilityElement(true)
        pad.setAccessibilityLabel("Signature")
        return pad
    }
    func updateNSView(_ pad: SignaturePad, context: Context) {
        if pad.lines != lines { pad.lines = lines }
        pad.changed = { lines = $0 }
    }
}
