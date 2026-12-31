import AppKit
import SwiftUI

/// What the file window needs from an editor. The window does the saving, so that every kind of file is saved with the same care.
@MainActor protocol FileEditor: AnyObject {
    /// A number for the state of the work. The same number means the same state, so going back to what was saved counts as saved.
    var version: Int { get }
    /// Why the file itself can't be written and only a copy can, or nil.
    var copyOnly: String? { get }
    /// The ending of what it writes.
    var ext: String { get }
    /// What the name of a copy gets.
    var added: String { get }
    /// What it is working on, or nil. Nothing is saved meanwhile.
    var status: String? { get }
    /// Text has its own way back, with the Edit menu.
    var hasHistory: Bool { get }
    var canUndo: Bool { get }
    var canRedo: Bool { get }
    func undo()
    func redo()
    /// Takes everything that is needed now, and gives the work that writes it. That runs away from the main thread.
    func output() throws -> (URL) throws -> Void
    /// `over`: the file itself now holds what the last `output` gave.
    func saved(over: Bool)
    func close()
    var canvas: AnyView { get }
    var panel: AnyView { get }
}

extension FileEditor {
    var added: String { " (edited)" }
    var status: String? { nil }
    var hasHistory: Bool { true }
    var canUndo: Bool { false }
    var canRedo: Bool { false }
    func undo() {}
    func redo() {}
    func saved(over: Bool) {}
    func close() {}
}

/// The steps back and forward.
struct History<Step> {
    private var done: [(step: Step, version: Int)] = []
    private var undone: [(step: Step, version: Int)] = []
    private var counter = 0, base = 0

    var version: Int { done.last?.version ?? base }
    var canUndo: Bool { !done.isEmpty }
    var canRedo: Bool { !undone.isEmpty }

    mutating func add(_ step: Step) {
        counter += 1
        done.append((step, counter))
        undone = []
        if done.count > 300 { base = done.removeFirst().version }
    }

    mutating func undo() -> Step? {
        guard let last = done.popLast() else { return nil }
        undone.append(last)
        return last.step
    }

    mutating func redo() -> Step? {
        guard let next = undone.popLast() else { return nil }
        done.append(next)
        return next.step
    }
}

/// Writes over a file without ever leaving it half written.
enum SafeSave {
    /// `write` fills a new file first. Only when that is complete does it take the place of the old one, and `backup` puts the version before in the Trash.
    /// Gives the place of that copy.
    @discardableResult
    static func replace(_ file: URL, backup: Bool, write: (URL) throws -> Void) throws -> URL? {
        let fm = FileManager.default, file = file.resolvingSymlinksInPath()      // or a link would be replaced, and not the file
        guard fm.isWritableFile(atPath: file.path) else { throw Converter.Failure(message: "\(file.lastPathComponent) is read-only. Use Save a Copy") }
        // On the same disk, so that changing places is one step.
        let dir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: file, create: true)
        defer { try? fm.removeItem(at: dir) }
        let new = dir.appendingPathComponent(file.pathExtension.isEmpty ? "new" : "new." + file.pathExtension)      // short: macOS can't write a picture to the longest names
        try write(new)
        guard fm.fileExists(atPath: new.path) else { throw Converter.Failure(message: "Couldn't write \(file.lastPathComponent)") }
        var kept: NSURL?
        if backup {
            let ending = file.pathExtension.isEmpty ? "" : "." + file.pathExtension
            let old = dir.appendingPathComponent(Converter.fitting(file.deletingPathExtension().lastPathComponent + " (before editing)", file.pathExtension) + ending)
            try fm.copyItem(at: file, to: old)
            do { try fm.trashItem(at: old, resultingItemURL: &kept) } catch {
                throw Converter.Failure(message: "The version before can't be put in the Trash here, so nothing was changed. Use Save a Copy")
            }
        }
        _ = try fm.replaceItemAt(file, withItemAt: new)
        return kept as URL?
    }

    /// A new file, which stands at its place only when it is complete.
    static func create(_ file: URL, write: (URL) throws -> Void) throws {
        let dir = try DataDocs.tempDir(beside: file), new = dir.appendingPathComponent(file.lastPathComponent)
        defer { try? FileManager.default.removeItem(at: dir) }
        try write(new)
        try FileManager.default.moveItem(at: new, to: file)
    }

    /// Changes when another app writes the file.
    static func stamp(_ file: URL) -> [String] {
        let a = try? FileManager.default.attributesOfItem(atPath: file.resolvingSymlinksInPath().path)
        return ["\(a?[.size] ?? "")", "\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)", "\(a?[.systemFileNumber] ?? "")"]
    }
}

extension NSTextView {
    /// Asking for its layout manager switches to the older text engine. The newer one draws the dots and numbers of lists a second time, and a line of
    /// two million letters stopped it for a minute on macOS 26, where the older one took a second.
    func useOlderEngine() { layoutManager?.allowsNonContiguousLayout = true }
}

struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// An AppKit view that already exists, inside SwiftUI.
struct HostedView: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// A slider with its name. `editing` tells when it is taken and let go, so that one drag is one step back.
struct Amount: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var editing: (Bool) -> Void = { _ in }

    var body: some View {
        HStack {
            Text(title).frame(width: 78, alignment: .leading).accessibilityHidden(true)
            Slider(value: $value, in: range, onEditingChanged: editing).accessibilityLabel(title)
        }
    }
}

/// A picture that can be zoomed and moved: pinch or ⌘-scroll to zoom, scroll to move.
class PictureCanvas: NSView {
    /// The size of the picture on show. Zero while there is none.
    var pictureSize: CGSize { .zero }
    private(set) var zoom: CGFloat = 1
    private var pan = CGPoint.zero

    override var acceptsFirstResponder: Bool { true }

    func resetZoom() { zoom = 1; pan = .zero }

    private var area: CGRect { bounds.insetBy(dx: min(20, bounds.width / 4), dy: min(20, bounds.height / 4)) }

    /// Where the picture is on the canvas.
    var place: CGRect {
        guard pictureSize.width > 0, pictureSize.height > 0, area.width > 0, area.height > 0 else { return .zero }
        let scale = min(area.width / pictureSize.width, area.height / pictureSize.height) * zoom
        let w = pictureSize.width * scale, h = pictureSize.height * scale
        return CGRect(x: area.midX + pan.x - w / 2, y: area.midY + pan.y - h / 2, width: w, height: h)
    }

    func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    /// A point of the canvas as a place in the picture, from 0 to 1.
    func share(_ p: CGPoint) -> CGPoint {
        let place = place
        guard place.width > 0, place.height > 0 else { return .zero }
        return CGPoint(x: (p.x - place.minX) / place.width, y: (p.y - place.minY) / place.height)
    }

    /// The usual sign for see-through.
    static func checkers(_ ctx: CGContext, _ rect: CGRect) {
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
}
