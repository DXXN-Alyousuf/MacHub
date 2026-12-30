import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The window behind "Background Editor" (beta): shows the cut-out before it is saved. You choose the subjects, correct the
/// edge with a brush and put something else behind it. The original file is never changed.
@MainActor @Observable
final class BackgroundEditor: NSObject, NSWindowDelegate {
    static let shared = BackgroundEditor()

    enum Tool: Hashable { case select, erase, keep }
    enum Fill: Hashable { case none, colour, blur, picture }

    private(set) var file: URL?
    /// The picture as large as the screen needs it. The full size is only drawn to save, copy or drag it out.
    private(set) var small: CGImage?
    /// What is being worked on, or nil.
    private(set) var status: String?
    private(set) var subjects: [Int] = []
    private(set) var chosen = IndexSet()
    /// The subjects that `mask` shows. It follows `chosen` a moment later.
    private var masked = IndexSet()
    private(set) var strokes: [Stroke] = []
    private(set) var undone: [Stroke] = []
    /// Brush strokes that are in no saved, copied or dragged-out picture yet.
    private(set) var touched = false
    /// Goes up when the canvas has something new to draw.
    private(set) var revision = 0

    var tool = Tool.select
    /// In points on the screen, so zooming in makes it finer.
    var brush = 40.0
    private(set) var fill = Fill.none
    var colour = Color.white { didSet { refreshBackdrop() } }
    var blur = 0.4 { didSet { refreshBackdrop() } }
    private(set) var other: CGImage?
    private(set) var otherName = ""

    /// The mask with the brush strokes, and the new background, both as large as `small`.
    @ObservationIgnored private(set) var shown: CGImage?
    @ObservationIgnored private(set) var behind: CGImage?

    @ObservationIgnored private var cutout: Cutout?
    /// The mask of the chosen subjects at full size, without the brush strokes.
    @ObservationIgnored private var mask: CGImage?
    @ObservationIgnored private var paper: CGContext?
    @ObservationIgnored private var stroke: Stroke?
    @ObservationIgnored private var painting = false
    @ObservationIgnored private var paintAgain = false
    /// Goes up with every change by the brush.
    @ObservationIgnored private var edits = 0
    /// Goes up with every picture, so that late results for the one before are dropped.
    @ObservationIgnored private var visit = 0
    @ObservationIgnored private let queue = DispatchQueue(label: "local.machub.background-editor", qos: .userInitiated)
    @ObservationIgnored private var window: NSWindow?

    // MARK: Window

    func show(_ url: URL? = nil) {
        NSApp.activate(ignoringOtherApps: true)
        if window == nil {
            let w = makeWindow()
            w.delegate = self
            w.center()
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        if let url { open(url) }
    }

    func makeWindow() -> NSWindow {
        let w = Look.window("Background Editor", size: NSSize(width: 980, height: 680), BackgroundEditorView(editor: self))
        w.styleMask.insert(.resizable)
        w.contentMinSize = NSSize(width: 720, height: 480)
        return w
    }

    /// Nothing is being worked on, and the mask is the one that was asked for.
    var ready: Bool { status == nil && masked == chosen }

    func windowShouldClose(_ sender: NSWindow) -> Bool { mayDiscard() }

    func windowWillClose(_ notification: Notification) {
        // Photos are large, so nothing of them stays while the window is closed.
        reset()
        other = nil
        if fill == .picture { fill = .none }
        let w = window
        window = nil
        DispatchQueue.main.async { w?.contentViewController = nil }
    }

    /// Asks first when brush strokes would be lost.
    func mayDiscard() -> Bool {
        guard touched else { return true }
        let alert = NSAlert()
        alert.messageText = "Discard your brush strokes?"
        alert.informativeText = "This cut-out isn't saved yet."
        alert.addButton(withTitle: "Keep Editing")
        alert.addButton(withTitle: "Discard").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    // MARK: Pictures

    func open(_ url: URL) {
        guard Converter.kind(of: url) == .image else { return Toast.show("\(url.lastPathComponent) isn't a picture", ok: false) }
        guard mayDiscard() else { return }
        reset()
        file = url
        run("Finding the subject…") {
            let cutout = Cutout(try ImageTools.picture(url))
            try? cutout.findSubjects()      // without a subject the brush still works
            return (cutout, try cutout.small(2000), try cutout.mask(of: cutout.subjects))
        } then: { [self] result in
            guard let (cutout, small, mask) = result else { return reset() }
            self.cutout = cutout
            self.small = small
            self.mask = mask
            subjects = Array(cutout.subjects)
            chosen = cutout.subjects
            masked = chosen
            tool = subjects.isEmpty ? .keep : .select
            redraw()
        }
    }

    func choosePicture() {
        if let url = Self.askForPicture() { open(url) }
    }

    private static func askForPicture() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func reset() {
        visit += 1
        (file, small, cutout, mask, paper, shown, behind, status, stroke) = (nil, nil, nil, nil, nil, nil, nil, nil, nil)
        (subjects, chosen, masked, strokes, undone) = ([], [], [], [], [])
        (touched, painting, paintAgain) = (false, false, false)
        revision += 1
    }

    /// Does `job` after the ones before it, away from the main thread. `then` gets nil when it failed, after a message on screen,
    /// and isn't called when another picture has been opened since.
    private func run<T>(_ label: String? = nil, _ job: @escaping () throws -> T, then: @escaping (T?) -> Void) {
        let mine = visit
        if let label { status = label }
        ActionRunner.jobs += 1
        queue.async {
            let result = Result { try job() }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    ActionRunner.jobs -= 1
                    if case .failure(let error) = result { Toast.show(error.localizedDescription, ok: false) }
                    guard mine == self.visit else { return }
                    if label != nil { self.status = nil }
                    then(try? result.get())
                }
            }
        }
    }

    // MARK: Subjects

    func toggle(_ subject: Int) {
        guard let cutout, status == nil else { return }
        if chosen.contains(subject) { chosen.remove(subject) } else { chosen.insert(subject) }
        let wanted = chosen
        run { try cutout.mask(of: wanted) } then: { [self] result in
            guard wanted == chosen else { return }      // clicked again since
            guard let result else { chosen = masked; revision += 1; return }
            mask = result
            masked = wanted
            redraw()
        }
    }

    /// Takes a point of the picture from 0 to 1. A lone subject stays: without it there would be nothing left.
    func click(at point: CGPoint) {
        if subjects.count > 1, let subject = cutout?.subject(at: point) { toggle(subject) }
    }

    func middle(of subject: Int) -> CGPoint? { cutout?.middles[subject] }

    // MARK: Brush

    /// Points and widths are in pixels of the full picture.
    func beginStroke(at point: CGPoint, width: CGFloat) {
        guard paper != nil, status == nil else { return }
        stroke = Stroke(points: [point], width: width, keeps: tool == .keep)
        paint([point])
    }

    func continueStroke(to point: CGPoint) {
        guard let last = stroke?.points.last else { return }
        stroke?.points.append(point)
        paint([last, point])
    }

    func endStroke() {
        guard let done = stroke else { return }
        stroke = nil
        strokes.append(done)
        undone = []
        touched = true
        edits += 1
        refreshBackdrop()
    }

    private func paint(_ points: [CGPoint]) {
        guard let paper, let stroke else { return }
        Cutout.draw(Stroke(points: points, width: stroke.width, keeps: stroke.keeps), in: paper)
        shown = paper.makeImage()
    }

    func undo() {
        guard let last = strokes.popLast() else { return }
        undone.append(last)
        touched = !strokes.isEmpty
        edits += 1
        redraw()
    }

    func redo() {
        guard let next = undone.popLast() else { return }
        strokes.append(next)
        touched = true
        edits += 1
        redraw()
    }

    /// Draws the mask on the screen again from the chosen subjects and every stroke, the one being painted too.
    private func redraw() {
        guard let cutout, let small, let mask else { return }
        paper = try? cutout.touchedUp(mask, strokes + (stroke.map { [$0] } ?? []), width: small.width, height: small.height)
        shown = paper?.makeImage()
        revision += 1
        refreshBackdrop()
    }

    // MARK: Background

    func use(_ new: Fill) {
        if new == .picture, other == nil { return chooseOther() }
        fill = new
        refreshBackdrop()
    }

    func chooseOther() {
        guard let url = Self.askForPicture() else { revision += 1; return }      // the control goes back to what it was
        run("Opening…") { try ImageTools.picture(url) } then: { [self] picture in
            guard let picture else { return }
            other = picture
            otherName = url.lastPathComponent
            fill = .picture
            refreshBackdrop()
        }
    }

    private var backdrop: Backdrop {
        switch fill {
        case .none: .transparent
        case .colour: .colour((NSColor(colour).usingColorSpace(.sRGB) ?? .white).cgColor)
        case .blur: .blur(blur)
        case .picture: other.map(Backdrop.picture) ?? .transparent
        }
    }

    /// One at a time: a slider asks for many more than can be drawn, and only the last one matters.
    private func refreshBackdrop() {
        guard let cutout, let shown else { return }
        if painting { paintAgain = true; return }
        painting = true
        let wanted = backdrop
        run { try cutout.backdrop(wanted, mask: shown) } then: { [self] result in
            painting = false
            behind = result ?? nil
            revision += 1
            if paintAgain { paintAgain = false; refreshBackdrop() }
        }
    }

    // MARK: Results

    /// Everything that the finished picture needs, so it can be drawn while the window goes on or closes.
    struct Output: @unchecked Sendable {
        let cutout: Cutout, mask: CGImage, strokes: [Stroke], backdrop: Backdrop, file: URL, edits: Int
        var clear: Bool { backdrop.isClear }
        var uti: String { BackgroundRemoval.format(clear: clear).uti }
        var name: String {
            BackgroundRemoval.name(file.deletingPathExtension().lastPathComponent, clear: clear) + "." + BackgroundRemoval.format(clear: clear).ext
        }

        func image() throws -> CGImage {
            let full = try cutout.touchedUp(mask, strokes, width: cutout.picture.width, height: cutout.picture.height)
            guard let mask = full.makeImage() else { throw Cutout.failure }
            return try cutout.render(mask: mask, on: backdrop)
        }
    }

    var output: Output? {
        guard let cutout, let mask, let file else { return nil }
        return Output(cutout: cutout, mask: mask, strokes: strokes, backdrop: backdrop, file: file, edits: edits)
    }

    func save() {
        guard let output, ready else { return }
        run("Saving…") {
            let url = try BackgroundRemoval.save(try output.image(), clear: output.clear, beside: output.file)
            Toast.show("Saved \(url.lastPathComponent)")      // here, so that it also comes when the window has been closed
        } then: { [self] done in if done != nil { delivered(output) } }
    }

    func copy() {
        guard let output, ready else { return }
        run("Copying…") {
            guard let png = NSBitmapImageRep(cgImage: try output.image()).representation(using: .png, properties: [:]) else { throw Cutout.failure }
            return png
        } then: { [self] png in
            guard let png else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setData(png, forType: .png)
            Toast.show("Cut-out copied")
            delivered(output)
        }
    }

    /// Strokes made while it was being saved still count as new.
    func delivered(_ output: Output) {
        if output.cutout === cutout, output.edits == edits { touched = false }
    }
}

/// Writes the picture when it is dropped somewhere, not when the drag begins.
nonisolated final class CutoutPromise: NSObject, NSFilePromiseProviderDelegate {
    private let output: BackgroundEditor.Output
    private let queue = OperationQueue()
    init(_ output: BackgroundEditor.Output) { self.output = output }

    /// The provider keeps its delegate only weakly, so it gets it as its user info too.
    static func provider(_ output: BackgroundEditor.Output) -> NSFilePromiseProvider {
        let promise = CutoutPromise(output), provider = NSFilePromiseProvider(fileType: output.uti, delegate: promise)
        provider.userInfo = promise
        return provider
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { output.name }
    func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { queue }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        let output = output
        DispatchQueue.main.async { ActionRunner.jobs += 1 }
        let result = Result { try ImageTools.encode(try output.image(), uti: output.uti, to: url, quality: 0.92) }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                ActionRunner.jobs -= 1
                switch result {
                case .success: BackgroundEditor.shared.delivered(output)
                case .failure(let error): Toast.show(error.localizedDescription, ok: false)
                }
            }
        }
        if case .failure(let error) = result { completionHandler(error) } else { completionHandler(nil) }
    }
}

// MARK: - Canvas

/// Draws the cut-out and takes the brush. Dragging with the Select tool drags the finished picture out.
final class BackgroundCanvas: NSView, NSDraggingSource {
    private let editor: BackgroundEditor
    private var small: CGImage?
    private var zoom: CGFloat = 1, pan = CGPoint.zero
    private var pressed: CGPoint?

    init(_ editor: BackgroundEditor) {
        self.editor = editor
        super.init(frame: .zero)
        clipsToBounds = true      // zoomed in, the picture is larger than the canvas
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Cut-out")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    /// The editor has something new, or another tool.
    func update() {
        if small !== editor.small { small = editor.small; zoom = 1; pan = .zero }
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    // MARK: Where things are

    private var area: CGRect { bounds.insetBy(dx: min(20, bounds.width / 4), dy: min(20, bounds.height / 4)) }

    /// Where the picture is on the canvas.
    private var place: CGRect {
        guard let small, area.width > 0, area.height > 0 else { return .zero }
        let scale = min(area.width / CGFloat(small.width), area.height / CGFloat(small.height)) * zoom
        let w = CGFloat(small.width) * scale, h = CGFloat(small.height) * scale
        return CGRect(x: area.midX + pan.x - w / 2, y: area.midY + pan.y - h / 2, width: w, height: h)
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    /// A point of the canvas as a place in the picture, from 0 to 1.
    private func share(_ p: CGPoint) -> CGPoint {
        let place = place
        return CGPoint(x: (p.x - place.minX) / place.width, y: (p.y - place.minY) / place.height)
    }

    /// A point of the canvas in pixels of the full picture.
    private func pixel(_ p: CGPoint, _ size: CGSize) -> CGPoint {
        let s = share(p)
        return CGPoint(x: s.x * size.width, y: s.y * size.height)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let small, let shown = editor.shown else { return }
        let place = place
        ctx.saveGState()
        ctx.clip(to: place)
        if let behind = editor.behind { ctx.draw(behind, in: place) } else { Self.checkers(ctx, dirtyRect.intersection(place)) }
        if editor.tool == .keep {
            // What can be brought back.
            ctx.setAlpha(0.35)
            ctx.draw(small, in: place)
            ctx.setAlpha(1)
        }
        ctx.clip(to: place, mask: shown)
        ctx.draw(small, in: place)
        ctx.restoreGState()
        if editor.tool == .select, editor.subjects.count > 1 { drawNumbers(place) }
    }

    /// The usual sign for see-through.
    private static func checkers(_ ctx: CGContext, _ rect: CGRect) {
        guard !rect.isEmpty else { return }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(rect)
        ctx.setFillColor(gray: 0.86, alpha: 1)
        let side: CGFloat = 10
        for row in Int((rect.minY / side).rounded(.down))...Int((rect.maxY / side).rounded(.down)) {
            for column in Int((rect.minX / side).rounded(.down))...Int((rect.maxX / side).rounded(.down)) where (row + column).isMultiple(of: 2) {
                ctx.fill(CGRect(x: CGFloat(column) * side, y: CGFloat(row) * side, width: side, height: side).intersection(rect))
            }
        }
    }

    /// The same numbers as in the panel: blue is kept, grey is left out.
    private func drawNumbers(_ place: CGRect) {
        for subject in editor.subjects {
            guard let middle = editor.middle(of: subject) else { continue }
            let dot = CGRect(x: place.minX + middle.x * place.width - 13, y: place.minY + middle.y * place.height - 13, width: 26, height: 26)
            (editor.chosen.contains(subject) ? NSColor.controlAccentColor : NSColor(white: 0.35, alpha: 1)).setFill()
            let circle = NSBezierPath(ovalIn: dot)
            circle.fill()
            NSColor.white.setStroke()
            circle.lineWidth = 2
            circle.stroke()
            let text = NSAttributedString(string: "\(subject)", attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .bold), .foregroundColor: NSColor.white])
            text.draw(at: CGPoint(x: dot.midX - text.size().width / 2, y: dot.midY - text.size().height / 2))
        }
    }

    // MARK: Mouse

    override func resetCursorRects() {
        guard small != nil, editor.tool != .select else { return }
        // A ring as large as the brush, black and white so that it shows on anything.
        let size = editor.brush + 4
        let ring = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            for (inset, colour) in [(1.0, NSColor.black), (2.0, NSColor.white)] {
                colour.setStroke()
                NSBezierPath(ovalIn: rect.insetBy(dx: inset, dy: inset)).stroke()
            }
            return true
        }
        addCursorRect(bounds, cursor: NSCursor(image: ring, hotSpot: NSPoint(x: size / 2, y: size / 2)))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard small != nil, let size = editor.output?.cutout.size else { return }
        let p = point(event)
        pressed = p
        guard editor.tool != .select else { return }
        editor.beginStroke(at: pixel(p, size), width: editor.brush * size.width / place.width)
        redraw(p, p)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let from = pressed, let size = editor.output?.cutout.size else { return }
        let p = point(event)
        if editor.tool == .select {
            guard hypot(p.x - from.x, p.y - from.y) > 4, place.contains(from) else { return }
            pressed = nil
            dragOut(event, at: p)
        } else {
            pressed = p
            editor.continueStroke(to: pixel(p, size))
            redraw(from, p)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let from = pressed else { return }
        pressed = nil
        if editor.tool == .select { editor.click(at: share(from)) } else { editor.endStroke() }
    }

    private func redraw(_ a: CGPoint, _ b: CGPoint) {
        let edge = -(editor.brush / 2 + 2)
        setNeedsDisplay(CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)).insetBy(dx: edge, dy: edge))
    }

    // MARK: Zoom

    override func magnify(with event: NSEvent) { zoom(to: zoom * (1 + event.magnification), at: point(event)) }
    override func smartMagnify(with event: NSEvent) { zoom(to: zoom > 1 ? 1 : 3, at: point(event)) }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) { return zoom(to: zoom * (1 + event.scrollingDeltaY / 100), at: point(event)) }
        pan.x += event.scrollingDeltaX
        pan.y -= event.scrollingDeltaY
        stayInside()
    }

    /// The place under the pointer stays under it.
    private func zoom(to wanted: CGFloat, at p: CGPoint) {
        let new = min(max(wanted, 1), 8), ratio = new / zoom
        pan = CGPoint(x: p.x + (area.midX + pan.x - p.x) * ratio - area.midX, y: p.y + (area.midY + pan.y - p.y) * ratio - area.midY)
        zoom = new
        stayInside()
    }

    private func stayInside() {
        let x = max(0, (place.width - area.width) / 2), y = max(0, (place.height - area.height) / 2)
        pan = CGPoint(x: min(max(pan.x, -x), x), y: min(max(pan.y, -y), y))
        needsDisplay = true
    }

    // MARK: Dragging out

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    private func dragOut(_ event: NSEvent, at p: CGPoint) {
        guard editor.ready, let output = editor.output, let small, let shown = editor.shown else { return }
        let scale = 180 / CGFloat(max(small.width, small.height)), behind = editor.behind
        let size = NSSize(width: CGFloat(small.width) * scale, height: CGFloat(small.height) * scale)
        let picture = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            if let behind { ctx.draw(behind, in: rect) }
            ctx.clip(to: rect, mask: shown)
            ctx.draw(small, in: rect)
            return true
        }
        let item = NSDraggingItem(pasteboardWriter: CutoutPromise.provider(output))
        item.setDraggingFrame(CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height), contents: picture)
        beginDraggingSession(with: [item], event: event, source: self)
    }
}

/// Takes the values that change its look, so that SwiftUI updates it when they do.
private struct CanvasView: NSViewRepresentable {
    let editor: BackgroundEditor
    let revision: Int, tool: BackgroundEditor.Tool, brush: Double

    func makeNSView(context: Context) -> BackgroundCanvas { BackgroundCanvas(editor) }
    func updateNSView(_ view: BackgroundCanvas, context: Context) { view.update() }
}

// MARK: - Panel

struct BackgroundEditorView: View {
    @Bindable var editor: BackgroundEditor

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                CanvasView(editor: editor, revision: editor.revision, tool: editor.tool, brush: editor.brush)
                if let status = editor.status {
                    ProgressView(status).padding(20)
                        .background(RoundedRectangle(cornerRadius: Look.corner, style: .continuous).fill(.regularMaterial))
                } else if editor.small == nil { empty }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if editor.small != nil { panel.frame(width: 290) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: \.isFileURL) else { return false }
            editor.open(url)
            return true
        }
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Image(systemName: "person.and.background.dotted").font(.system(size: 44)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text("Drop a picture here").font(.title3.bold())
            Button("Choose a Picture…") { editor.choosePicture() }.keyboardShortcut("o")
        }
    }

    private var panel: some View {
        VStack(spacing: 14) {
            ScrollView {
                VStack(spacing: 14) {
                    header
                    if editor.subjects.count > 1 { subjects }
                    touchUp
                    background
                }
                .padding(.trailing, 16)
            }
            results.padding(.trailing, 16)
        }
        .padding(.bottom, 16)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Background Editor").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Text("Beta").font(.caption.bold()).padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentColor.opacity(0.2)))
            }
            HStack {
                Text(editor.file?.lastPathComponent ?? "").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Open…") { editor.choosePicture() }.keyboardShortcut("o")
            }
        }
    }

    private var subjects: some View {
        Card(title: "Subjects", symbol: "person.2") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 34), alignment: .leading)], alignment: .leading) {
                ForEach(editor.subjects, id: \.self) { subject in
                    Toggle(isOn: Binding(get: { editor.chosen.contains(subject) }, set: { _ in editor.toggle(subject) })) { Text("\(subject)") }
                        .toggleStyle(.button).accessibilityLabel("Subject \(subject)")
                }
            }
            hint("Click a number, or the subject in the picture, to keep it or leave it out.")
        }
    }

    private var touchUp: some View {
        Card(title: "Touch up", symbol: "paintbrush.pointed") {
            Picker("Tool", selection: $editor.tool) {
                Text("Select").tag(BackgroundEditor.Tool.select)
                Text("Erase").tag(BackgroundEditor.Tool.erase)
                Text("Keep").tag(BackgroundEditor.Tool.keep)
            }
            .pickerStyle(.segmented).labelsHidden()
            if editor.tool != .select {
                HStack {
                    Text("Brush").accessibilityHidden(true)
                    Slider(value: $editor.brush, in: 6...150).accessibilityLabel("Brush size")
                }
            }
            switch editor.tool {
            case .select: hint("Drag the picture out of the window to put it in a folder or another app.")
            case .erase: hint("Paint over what should go. Pinch or ⌘-scroll to zoom in.")
            case .keep: hint((editor.subjects.isEmpty ? "No subject found. " : "") + "Paint over what should come back. Pinch or ⌘-scroll to zoom in.")
            }
            HStack {
                Button("Undo") { editor.undo() }.keyboardShortcut("z").disabled(editor.strokes.isEmpty)
                Button("Redo") { editor.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(editor.undone.isEmpty)
            }
        }
    }

    private var background: some View {
        Card(title: "Background", symbol: "photo") {
            Picker("Background", selection: Binding(get: { editor.fill }, set: { editor.use($0) })) {
                Text("None").tag(BackgroundEditor.Fill.none)
                Text("Colour").tag(BackgroundEditor.Fill.colour)
                Text("Blur").tag(BackgroundEditor.Fill.blur)
                Text("Picture").tag(BackgroundEditor.Fill.picture)
            }
            .pickerStyle(.segmented).labelsHidden()
            switch editor.fill {
            case .none: hint("See-through. The squares are only a sign for that.")
            case .colour: ColorPicker("Colour", selection: $editor.colour, supportsOpacity: false)
            case .blur:
                HStack {
                    Text("Amount").accessibilityHidden(true)
                    Slider(value: $editor.blur, in: 0...1).accessibilityLabel("Amount of blur")
                }
            case .picture:
                HStack {
                    Text(editor.otherName).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Change…") { editor.chooseOther() }
                }
            }
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button { editor.copy() } label: { Text("Copy").frame(maxWidth: .infinity) }.keyboardShortcut("c")
                Button { editor.save() } label: { Text("Save").frame(maxWidth: .infinity) }.keyboardShortcut("s").buttonStyle(.borderedProminent)
            }
            .controlSize(.large).disabled(!editor.ready)
            hint("Save puts a new file beside the original, which stays as it is.")
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
