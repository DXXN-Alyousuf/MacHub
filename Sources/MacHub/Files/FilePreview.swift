import AppKit
import PDFKit
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

/// How a file is shown: by Quick Look where macOS knows it, and otherwise as something that macOS does know.
enum FilePreview {
    case look(URL)
    case text(NSAttributedString)
    case list([Archives.Item])

    private static let most = 2_000_000

    /// `work` is a folder for what has to be made for it. Gives a note when it isn't the whole file.
    static func make(_ url: URL, work: URL) throws -> (preview: FilePreview, note: String?) {
        let ext = url.pathExtension.lowercased()
        /// The file as another kind, made in the work folder and not beside the file.
        func changed(to target: String) throws -> FilePreview {
            let folder = work.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let link = folder.appendingPathComponent("preview" + (ext.isEmpty ? "" : "." + ext))
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
            guard let made = try Converter.convert(link, to: target).first else { throw Converter.Failure(message: "There is nothing to show") }
            return .look(made)
        }
        switch Converter.kind(of: url) {
        case .archive:
            let items = try Archives.list(url)
            return (.list(items), "\(items.count.formatted()) items. Convert can unpack them.")
        case .comic, .book: return (try changed(to: "pdf"), nil)
        case .model3D where ["3mf", "glb", "gltf"].contains(ext): return (try changed(to: "usdz"), nil)
        case .font where ext.hasPrefix("woff"): return (try changed(to: "ttf"), nil)
        case .spreadsheet where ["ods", "ots", "tsv", "tab"].contains(ext): return (try changed(to: "xlsx"), nil)
        case .svg where ext == "svgz": return (try changed(to: "png"), nil)
        case .markdown: return (.text(try Converter.onMain { try TextDocs.load(url) }), nil)
        case .richText where ["odt", "ott"].contains(ext): return (.text(try Converter.onMain { try TextDocs.load(url) }), nil)
        case .image where CGImageSourceCreateWithURL(url as CFURL, nil).map({ CGImageSourceGetCount($0) == 0 }) ?? true: return (try changed(to: "png"), nil)
        case .audio where !Media.apple.contains(ext): return (.look(try Media.playable(url, in: work)), nil)
        case .video where !Media.apple.contains(ext):
            let long = (try FFmpeg.info(url).seconds ?? 0) > 180
            return (.look(try Media.playable(url, in: work, first: 180)), long ? "macOS can't play this kind of file, so this may be only the first 3 minutes, in a smaller size." : nil)
        case .plainText, .data, .subtitle: return try words(url, or: .look(url))
        case .other where !url.hasDirectoryPath:
            // An app on this Mac may know it. What nobody knows is shown as text, or byte by byte.
            if let type = UTType(filenameExtension: ext), !type.isDynamic, !type.conforms(to: .text) { return (.look(url), nil) }
            return try words(url, or: nil)
        default: return (.look(url), nil)
        }
    }

    private static func words(_ url: URL, or other: FilePreview?) throws -> (FilePreview, String?) {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let head = try file.read(upToCount: most) ?? Data(), look: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.labelColor]
        let more = head.count == most
        guard TextFile.looksLikeText(head.prefix(65_536)) else {
            if let other { return (other, nil) }
            return (.text(NSAttributedString(string: bytes(head.prefix(16_384)), attributes: look)), "Mac Hub doesn't know this kind of file. These are its first bytes.")
        }
        return (.text(NSAttributedString(string: TextFile.decode(head).text, attributes: look)), more ? "Only the first 2 MB are shown." : nil)
    }

    /// Sixteen bytes on a line, as numbers and as letters.
    static func bytes(_ data: Data) -> String {
        let all = [UInt8](data)
        return stride(from: 0, to: all.count, by: 16).map { at in
            let line = all[at..<min(at + 16, all.count)]
            let numbers = line.map { String(format: "%02x", $0) }.joined(separator: " ").padding(toLength: 47, withPad: " ", startingAt: 0)
            let letters = String(line.map { (32..<127).contains($0) ? Character(UnicodeScalar($0)) : "." })
            return String(format: "%08x  ", at) + numbers + "  " + letters
        }.joined(separator: "\n")
    }

    // MARK: Facts

    struct Fact: Identifiable { let name: String, value: String; var id: String { name } }

    /// What the panel says about a file.
    static func facts(_ url: URL) -> [Fact] {
        var out: [Fact] = []
        func add(_ name: String, _ value: String?) { if let value, !value.isEmpty { out.append(Fact(name: name, value: value)) } }
        let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .creationDateKey, .localizedTypeDescriptionKey])
        add("Kind", v?.localizedTypeDescription)
        add("Size", v?.fileSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) })
        switch Converter.kind(of: url) {
        case .image:
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { break }
            if let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int {
                let lying = ((p[kCGImagePropertyOrientation] as? Int) ?? 1) > 4      // the camera was held upright
                add("Pixels", lying ? "\(h) × \(w)" : "\(w) × \(h)")
            }
            add("Camera", (p[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String)
            // Cameras write 2024:05:06 07:08:09, without a time zone.
            let camera = DateFormatter()
            camera.locale = Locale(identifier: "en_US_POSIX"); camera.dateFormat = "yyyy:MM:dd HH:mm:ss"
            let taken = (p[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String
            add("Taken", taken.flatMap(camera.date(from:))?.formatted(date: .abbreviated, time: .shortened) ?? taken)
            if p[kCGImagePropertyGPSDictionary] != nil { add("Location", "Is in the photo") }
            if CGImageSourceGetCount(src) > 1 { add("Pictures", "\(CGImageSourceGetCount(src))") }
        case .pdf:
            guard let doc = PDFDocument(url: url) else { break }
            if doc.isLocked { add("Locked", "With a password"); break }
            add("Pages", "\(doc.pageCount)")
            add("Title", doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)
        case .audio, .video:
            guard let i = try? FFmpeg.info(url) else { break }
            add("Length", i.seconds.map { Duration.seconds($0).formatted(.time(pattern: .hourMinuteSecond)) })
            if i.video != nil, !i.cover { add("Picture", "\(Int(i.size.width)) × \(Int(i.size.height)), \(i.video!.uppercased())") }
            add("Sound", i.audio?.uppercased())
        case .spreadsheet:
            // Counting the rows means reading all of them.
            if v?.fileSize ?? 0 < 30_000_000, let book = try? Workbook.read(url) {
                if book.sheets.count > 1 { add("Sheets", "\(book.sheets.count)") }
                add("Rows", book.sheets.map(\.rows.count).reduce(0, +).formatted())
            }
        default: break
        }
        add("Changed", v?.contentModificationDate?.formatted(date: .abbreviated, time: .shortened))
        add("Made", v?.creationDate?.formatted(date: .abbreviated, time: .shortened))
        return out
    }
}

/// Quick Look inside a window.
struct LookView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        let host = NSView()
        show(url, in: host)
        return host
    }
    func updateNSView(_ host: NSView, context: Context) {
        if (host.subviews.first as? QLPreviewView)?.previewItem?.previewItemURL != url { show(url, in: host) }
    }
    static func dismantleNSView(_ host: NSView, coordinator: ()) { clear(host) }

    private static func clear(_ host: NSView) {
        for view in host.subviews {
            (view as? QLPreviewView)?.close()      // it plays on otherwise
            view.removeFromSuperview()
        }
    }

    private func show(_ url: URL, in host: NSView) {
        Self.clear(host)
        guard let view = QLPreviewView(frame: host.bounds, style: .normal) else { return }
        view.autoresizingMask = [.width, .height]
        view.shouldCloseWithWindow = false      // `clear` does it
        view.previewItem = url as NSURL
        host.addSubview(view)
    }
}

/// Text that can be read, selected and searched, but not changed.
struct ReadOnlyText: NSViewRepresentable {
    let text: NSAttributedString

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView(), view = scroll.documentView as! NSTextView
        view.useOwnListMarks()
        view.isEditable = false
        view.usesFindBar = true
        view.usesAdaptiveColorMappingForDarkAppearance = true
        view.textContainerInset = NSSize(width: 16, height: 16)
        view.textStorage?.setAttributedString(text)
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, !view.attributedString().isEqual(to: text) else { return }
        view.textStorage?.setAttributedString(text)
    }
}
