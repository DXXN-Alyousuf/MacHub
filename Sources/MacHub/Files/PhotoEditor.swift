import AppKit
import SwiftUI
import Vision

/// Crop, turn, adjust, draw on and hide parts of a photo.
@MainActor @Observable
final class PhotoEditor: FileEditor {
    struct Loaded: @unchecked Sendable {
        let full: CGImage, small: CGImage
        /// Why only a copy can be written, and the ending of it.
        let copyOnly: String?, ext: String
    }

    enum Tool: Hashable { case none, crop, mark(PhotoMark.Kind) }
    enum Ratio: String, CaseIterable {
        case free = "Free", original = "Original", square = "1:1", four = "4:3", three = "3:2", wide = "16:9"
        func value(_ size: CGSize) -> CGFloat? {
            switch self {
            case .free: nil
            case .original: size.width / size.height
            case .square: 1
            case .four: 4 / 3
            case .three: 3 / 2
            case .wide: 16 / 9
            }
        }
    }

    let copyOnly: String?
    let ext: String
    private(set) var edit = PhotoEdit()
    var tool = Tool.none { didSet { if (tool == .crop) != (oldValue == .crop) { draw() }; revision += 1 } }
    var ratio = Ratio.free { didSet { if ratio != .free { change { $0.crop = fitted($0.crop) } } } }
    var colour = Color.red
    /// In thousandths of the longer side.
    var thickness = 5.0
    var words = ""
    private(set) var shown: CGImage?
    private(set) var searching = false
    /// Goes up when the canvas has something new to draw.
    private(set) var revision = 0
    private var history = History<(old: PhotoEdit, new: PhotoEdit)>()

    @ObservationIgnored private let loaded: Loaded
    @ObservationIgnored private let source: URL
    /// As it was when a slider was taken.
    @ObservationIgnored private var before: PhotoEdit?
    @ObservationIgnored private var drawing = false
    @ObservationIgnored private var drawAgain = false
    @ObservationIgnored private let queue = DispatchQueue(label: "local.machub.photo-editor", qos: .userInitiated)
    @ObservationIgnored private lazy var view = PhotoCanvas(self)

    var size: CGSize { CGSize(width: loaded.full.width, height: loaded.full.height) }
    var version: Int { history.version }
    var canUndo: Bool { history.canUndo }
    var canRedo: Bool { history.canRedo }

    nonisolated static func load(_ url: URL) throws -> Loaded {
        var fine = false
        let full = try Converter.withReadablePicture(url) { file in
            guard let src = CGImageSourceCreateWithURL(file as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return try ImageTools.picture(file) }
            // Each million pixels takes 4 MB, several times over.
            if let w = p[kCGImagePropertyPixelWidth] as? Double, let h = p[kCGImagePropertyPixelHeight] as? Double, w * h > 250_000_000 { throw PhotoEdit.failure }
            fine = (p[kCGImagePropertyDepth] as? Int ?? 8) > 8 || !["RGB", "Gray"].contains(p[kCGImagePropertyColorModel] as? String ?? "RGB")
            return try ImageTools.picture(file)
        }
        let side = max(full.width, full.height), k = min(1, 1800 / CGFloat(side))
        var small = full
        if k < 1 {
            let w = max(1, Int(CGFloat(full.width) * k)), h = max(1, Int(CGFloat(full.height) * k))
            let alpha: CGImageAlphaInfo = PhotoEdit.hasAlpha(full) ? .premultipliedLast : .noneSkipLast
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: alpha.rawValue) else { throw PhotoEdit.failure }
            ctx.interpolationQuality = .high
            ctx.draw(full, in: CGRect(x: 0, y: 0, width: w, height: h))
            small = ctx.makeImage() ?? full
        }
        let own = Converter.normalize(url.pathExtension), other = PhotoEdit.hasAlpha(full) ? "png" : "jpg"
        guard Converter.canWrite(own) else { return Loaded(full: full, small: small, copyOnly: "Mac Hub can't write this kind of picture, so your changes go into a copy.", ext: other) }
        if Converter.isAnimated(url) || ["ico", "icns"].contains(own) {
            return Loaded(full: full, small: small, copyOnly: "This file has more than one picture in it. You are editing the first, and it goes into a new file.", ext: other)
        }
        if ["psd", "exr"].contains(own) { return Loaded(full: full, small: small, copyOnly: "Mac Hub sees this file as one flat picture, without its layers. Your changes go into a copy.", ext: other) }
        if fine { return Loaded(full: full, small: small, copyOnly: "This picture has finer colours than Mac Hub can write, so your changes go into a copy.", ext: url.pathExtension) }
        return Loaded(full: full, small: small, copyOnly: nil, ext: url.pathExtension)
    }

    init(_ loaded: Loaded, source: URL) {
        self.loaded = loaded
        self.source = source
        copyOnly = loaded.copyOnly
        ext = loaded.ext
        shown = loaded.small
    }

    // MARK: Changes

    /// One step, which can be taken back.
    func change(_ how: (inout PhotoEdit) -> Void) {
        let old = edit
        how(&edit)
        if edit != old { history.add((old, edit)); draw() }
    }

    func undo() { if let step = history.undo() { edit = step.old; draw() } }
    func redo() { if let step = history.redo() { edit = step.new; draw() } }

    /// While a slider moves, only the picture follows. Letting go makes one step of it.
    func slide(_ on: Bool) {
        if on { before = before ?? edit; return }
        guard let old = before else { return }
        before = nil
        if edit != old { history.add((old, edit)) }
    }

    func binding(_ path: WritableKeyPath<PhotoEdit, Double>) -> Binding<Double> {
        Binding(get: { self.edit[keyPath: path] }, set: { new in
            // The keyboard and VoiceOver move a slider without taking it.
            if self.before == nil { self.change { $0[keyPath: path] = new } } else { self.edit[keyPath: path] = new; self.draw() }
        })
    }

    /// One at a time: a slider asks for many more pictures than can be drawn, and only the last one matters.
    private func draw() {
        if drawing { drawAgain = true; return }
        drawing = true
        let edit = edit, loaded = loaded, size = size, cropped = tool != .crop
        queue.async { [weak self] in
            let made = try? edit.render(loaded.small, full: size, cropped: cropped)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.drawing = false
                    if let made { self.shown = made }
                    self.shownCrop = cropped ? edit.crop : PhotoEdit.whole
                    self.revision += 1
                    if self.drawAgain { self.drawAgain = false; self.draw() }
                }
            }
        }
    }
    /// The part of the picture that `shown` has.
    @ObservationIgnored private(set) var shownCrop = PhotoEdit.whole

    // MARK: Crop

    /// The largest part with the chosen shape, around the same middle.
    func fitted(_ crop: CGRect) -> CGRect {
        let view = edit.geometry(size).size
        guard let wanted = ratio.value(view) else { return crop }
        let share = wanted * view.height / view.width      // width by height, where both go from 0 to 1
        var w = crop.width, h = w / share
        if h > crop.height { h = crop.height; w = h * share }
        return CGRect(x: crop.midX - w / 2, y: crop.midY - h / 2, width: w, height: h)
    }

    /// Moves the crop without a step of its own; the drag makes one when it ends.
    func setCrop(_ crop: CGRect) { edit.crop = crop; revision += 1 }

    // MARK: Marks

    /// A mark that starts at a point of the view, in pixels of the full picture.
    func newMark(_ kind: PhotoMark.Kind, at p: CGPoint) -> PhotoMark {
        let c = NSColor(colour).usingColorSpace(.sRGB) ?? .red
        return PhotoMark(kind: kind, points: [p], place: edit.geometry(size).map.inverted(), colour: [c.redComponent, c.greenComponent, c.blueComponent],
                         width: max(1, thickness / 1000 * max(size.width, size.height)), text: kind == .text ? words : "")
    }

    func add(_ mark: PhotoMark) {
        if mark.kind == .text, mark.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return Toast.show("Write the text in the panel first", ok: false) }
        if [.box, .oval, .cover, .blocks, .arrow].contains(mark.kind), max(mark.box.width, mark.box.height) < 2 { return }
        change { $0.marks.append(mark) }
    }

    func hide(_ what: String) {
        guard !searching else { return }
        searching = true
        let picture = loaded.full, size = size
        queue.async { [weak self] in
            let request: VNImageBasedRequest = what == "faces" ? VNDetectFaceRectanglesRequest() : VNRecognizeTextRequest()
            let found = Result { try PhotoEdit.find(request, in: picture, full: size, as: what == "faces" ? .blocks : .cover) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.searching = false
                    switch found {
                    case .success(let marks) where !marks.isEmpty: self.change { $0.marks += marks }
                    case .success: Toast.show("No \(what) found", ok: false)
                    case .failure(let error): Toast.show(error.localizedDescription, ok: false)
                    }
                }
            }
        }
    }

    func output() throws -> (URL) throws -> Void {
        let edit = edit, loaded = loaded, size = size, source = source
        return { try PhotoEdit.write(try edit.render(loaded.full, full: size), like: source, to: $0) }
    }

    // MARK: Views

    var canvas: AnyView { AnyView(CanvasView(view: view, revision: revision, tool: tool)) }
    var panel: AnyView { AnyView(Panel(editor: self)) }

    private struct CanvasView: NSViewRepresentable {
        let view: PhotoCanvas, revision: Int, tool: Tool
        func makeNSView(context: Context) -> PhotoCanvas { view }
        func updateNSView(_ view: PhotoCanvas, context: Context) { view.update() }
    }

    private struct Panel: View {
        @Bindable var editor: PhotoEditor

        var body: some View {
            Card(title: "Crop and turn", symbol: "crop") {
                HStack {
                    Toggle(isOn: toggle(.crop)) { Text("Crop") }.toggleStyle(.button)
                    Spacer()
                    Button { editor.change { $0.turnLeft() } } label: { Image(systemName: "rotate.left") }.help("Turn left").accessibilityLabel("Turn left")
                    Button { editor.change { $0.turnRight() } } label: { Image(systemName: "rotate.right") }.help("Turn right").accessibilityLabel("Turn right")
                    Button { editor.change { $0.mirror() } } label: { Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right") }.help("Mirror").accessibilityLabel("Mirror")
                }
                if editor.tool == .crop {
                    Choice(title: "Shape", selection: $editor.ratio) { ForEach(PhotoEditor.Ratio.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    Hint("Drag the corners, or the part itself. Click Crop again to see the result.")
                }
                Amount(title: "Straighten", value: editor.binding(\.angle), range: -20...20, editing: editor.slide)
            }
            Card(title: "Adjust", symbol: "slider.horizontal.3") {
                Amount(title: "Light", value: editor.binding(\.light), range: -1...1, editing: editor.slide)
                Amount(title: "Contrast", value: editor.binding(\.contrast), range: -1...1, editing: editor.slide)
                Amount(title: "Shadows", value: editor.binding(\.shadows), range: -1...1, editing: editor.slide)
                Amount(title: "Colour", value: editor.binding(\.colour), range: -1...1, editing: editor.slide)
                Amount(title: "Warmth", value: editor.binding(\.warmth), range: -1...1, editing: editor.slide)
                Amount(title: "Sharpness", value: editor.binding(\.sharpness), range: 0...1, editing: editor.slide)
                HStack {
                    Choice(title: "Filter", selection: Binding(get: { editor.edit.filter }, set: { new in editor.change { $0.filter = new } })) {
                        ForEach(PhotoEdit.Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
                Button("Reset") {
                    editor.change { e in (e.light, e.contrast, e.shadows, e.colour, e.warmth, e.sharpness, e.filter) = (0, 0, 0, 0, 0, 0, .none) }
                }
            }
            Card(title: "Draw", symbol: "pencil.tip.crop.circle") {
                HStack(spacing: 6) {
                    ForEach([(PhotoMark.Kind.pen, "scribble", "Pen"), (.highlight, "highlighter", "Highlighter"), (.arrow, "arrow.up.right", "Arrow"),
                             (.box, "rectangle", "Box"), (.oval, "circle", "Oval"), (.text, "textformat", "Text")], id: \.0) { kind, icon, name in
                        Toggle(isOn: toggle(.mark(kind))) { Image(systemName: icon) }.toggleStyle(.button).help(name).accessibilityLabel(name)
                    }
                }
                if editor.tool == .mark(.text) {
                    TextField("Text", text: $editor.words, prompt: Text("Your text"), axis: .vertical).textFieldStyle(.roundedBorder)
                    Hint("Write here, then click the place in the picture.")
                }
                ColorPicker("Colour", selection: $editor.colour, supportsOpacity: false)
                Amount(title: "Size", value: $editor.thickness, range: 1...25)
            }
            Card(title: "Hide", symbol: "eye.slash") {
                HStack {
                    Toggle(isOn: toggle(.mark(.cover))) { Text("Black Out") }.toggleStyle(.button)
                    Toggle(isOn: toggle(.mark(.blocks))) { Text("Blocks") }.toggleStyle(.button)
                }
                HStack {
                    Button("Hide Faces") { editor.hide("faces") }
                    Button("Hide Text") { editor.hide("text") }
                    if editor.searching { ProgressView().controlSize(.small) }
                }
                Hint("Drag over what nobody should see. Black Out is the safe choice for passwords and numbers. Look over the result: finding faces and text can miss some. The photo from before goes to the Trash.")
            }
        }

        /// A button that stays pressed while its tool is in use.
        private func toggle(_ tool: Tool) -> Binding<Bool> { Binding(get: { editor.tool == tool }, set: { editor.tool = $0 ? tool : .none }) }
    }
}

/// Shows the photo, and takes the pointer for cropping and drawing.
final class PhotoCanvas: PictureCanvas {
    private unowned let editor: PhotoEditor
    private var mark: PhotoMark?
    private var grip: (x: Int, y: Int, start: CGPoint, crop: CGRect)?

    init(_ editor: PhotoEditor) {
        self.editor = editor
        super.init(frame: .zero)
        clipsToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Photo")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var pictureSize: CGSize { editor.shown.map { CGSize(width: $0.width, height: $0.height) } ?? .zero }

    func update() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() { if editor.tool != .none { addCursorRect(bounds, cursor: .crosshair) } }

    /// From the canvas to pixels of the view of the full picture.
    private func pixel(_ p: CGPoint) -> CGPoint {
        let s = share(p), crop = editor.shownCrop, size = editor.edit.geometry(editor.size).size
        return CGPoint(x: (crop.minX + s.x * crop.width) * size.width, y: (crop.minY + s.y * crop.height) * size.height)
    }

    private func cropOnCanvas(_ crop: CGRect) -> CGRect {
        let place = place
        return CGRect(x: place.minX + crop.minX * place.width, y: place.minY + crop.minY * place.height, width: crop.width * place.width, height: crop.height * place.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let shown = editor.shown else { return }
        let place = place
        if PhotoEdit.hasAlpha(shown) { Self.checkers(ctx, dirtyRect.intersection(place)) }
        ctx.interpolationQuality = .medium
        ctx.draw(shown, in: place)
        if let mark { preview(mark, ctx, place) }
        if editor.tool == .crop, editor.shownCrop == PhotoEdit.whole { drawCrop(ctx, place) }
    }

    /// The mark while it is being drawn.
    private func preview(_ mark: PhotoMark, _ ctx: CGContext, _ place: CGRect) {
        let crop = editor.shownCrop, size = editor.edit.geometry(editor.size).size, scale = place.width / (crop.width * size.width)
        var here = mark
        here.place = .identity
        if here.kind == .blocks { here.kind = .cover }
        ctx.saveGState()
        ctx.clip(to: place)
        ctx.translateBy(x: place.minX - crop.minX * size.width * scale, y: place.minY - crop.minY * size.height * scale)
        ctx.scaleBy(x: scale, y: scale)
        if mark.kind == .blocks { ctx.setAlpha(0.5) }
        here.draw(in: ctx, over: nil, scale: 1)
        ctx.restoreGState()
    }

    private func drawCrop(_ ctx: CGContext, _ place: CGRect) {
        let box = cropOnCanvas(editor.edit.crop)
        ctx.setFillColor(gray: 0, alpha: 0.55)
        ctx.addRect(place)
        ctx.addRect(box)
        ctx.fillPath(using: .evenOdd)
        ctx.setStrokeColor(gray: 1, alpha: 0.5)
        ctx.setLineWidth(0.5)
        for i in [1.0, 2.0] {
            ctx.move(to: CGPoint(x: box.minX + box.width * i / 3, y: box.minY)); ctx.addLine(to: CGPoint(x: box.minX + box.width * i / 3, y: box.maxY))
            ctx.move(to: CGPoint(x: box.minX, y: box.minY + box.height * i / 3)); ctx.addLine(to: CGPoint(x: box.maxX, y: box.minY + box.height * i / 3))
        }
        ctx.strokePath()
        ctx.setStrokeColor(gray: 1, alpha: 1)
        ctx.setLineWidth(1.5)
        ctx.stroke(box)
        ctx.setFillColor(gray: 1, alpha: 1)
        for x in [box.minX, box.maxX] { for y in [box.minY, box.maxY] { ctx.fillEllipse(in: CGRect(x: x - 5, y: y - 5, width: 10, height: 10)) } }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard editor.shown != nil else { return }
        let p = point(event)
        switch editor.tool {
        case .none: break
        case .crop:
            guard editor.shownCrop == PhotoEdit.whole else { return }
            let box = cropOnCanvas(editor.edit.crop), near: CGFloat = 14
            guard box.insetBy(dx: -near, dy: -near).contains(p) else { return }
            // -1 and 1 are the edges, 0 is neither.
            let x = abs(p.x - box.minX) < near ? -1 : abs(p.x - box.maxX) < near ? 1 : 0, y = abs(p.y - box.minY) < near ? -1 : abs(p.y - box.maxY) < near ? 1 : 0
            editor.slide(true)
            grip = (x, y, share(p), editor.edit.crop)
        case .mark(let kind):
            let new = editor.newMark(kind, at: pixel(p))
            if kind == .text { return editor.add(new) }
            mark = new
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = point(event)
        if let grip { return dragCrop(grip, to: share(p)) }
        guard var moving = mark else { return }
        if moving.kind == .pen || moving.kind == .highlight { moving.points.append(pixel(p)) } else { moving.points = [moving.points[0], pixel(p)] }
        mark = moving
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if grip != nil { grip = nil; return editor.slide(false) }
        guard let done = mark else { return }
        mark = nil
        editor.add(done)
        needsDisplay = true
    }

    private func dragCrop(_ grip: (x: Int, y: Int, start: CGPoint, crop: CGRect), to p: CGPoint) {
        let dx = p.x - grip.start.x, dy = p.y - grip.start.y, old = grip.crop, least: CGFloat = 0.03
        func held(_ v: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { min(max(v, low), high) }
        if grip.x == 0, grip.y == 0 {
            return editor.setCrop(CGRect(x: held(old.minX + dx, 0, 1 - old.width), y: held(old.minY + dy, 0, 1 - old.height), width: old.width, height: old.height))
        }
        let left = grip.x < 0 ? held(old.minX + dx, 0, old.maxX - least) : old.minX, right = grip.x > 0 ? held(old.maxX + dx, old.minX + least, 1) : old.maxX
        let bottom = grip.y < 0 ? held(old.minY + dy, 0, old.maxY - least) : old.minY, top = grip.y > 0 ? held(old.maxY + dy, old.minY + least, 1) : old.maxY
        var new = CGRect(x: left, y: bottom, width: right - left, height: top - bottom)
        if editor.ratio != .free {
            // The opposite side stays where it is.
            let shape = editor.fitted(new)
            new = CGRect(x: grip.x < 0 ? new.maxX - shape.width : grip.x > 0 ? new.minX : shape.minX, y: grip.y < 0 ? new.maxY - shape.height : grip.y > 0 ? new.minY : shape.minY, width: shape.width, height: shape.height)
        }
        editor.setCrop(new)
    }
}
