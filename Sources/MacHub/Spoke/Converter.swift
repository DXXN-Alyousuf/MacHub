import AppKit
import AVFoundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Built-in conversion engines. Output goes BESIDE the original as
/// "<name> (converted).<ext>" and never overwrites anything.
enum Converter {
    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    enum Kind: String {
        case image, svg, pdf, richText, plainText, markdown, spreadsheet, presentation, data, model3D, subtitle, archive, iwork
        case audio, video, other
    }

    static func imageType(for target: String) -> UTType? {
        switch target {
        case "png": return .png
        case "jpeg": return .jpeg
        case "heic": return .heic
        case "tiff": return .tiff
        case "gif": return .gif
        case "bmp": return .bmp
        case "ico": return .ico
        case "icns": return .icns
        case "avif": return UTType("public.avif")
        case "jp2": return UTType("public.jpeg-2000")
        case "tga": return UTType("com.truevision.tga-image")
        case "psd": return UTType("com.adobe.photoshop-image")
        case "exr": return UTType("com.ilm.openexr-image")
        default: return UTType(filenameExtension: target)
        }
    }

    /// Every format Spoke can produce, for the settings picker.
    static let allTargets = [
        "png", "jpeg", "heic", "tiff", "gif", "bmp", "avif", "jp2", "ico", "icns", "tga", "psd", "exr", "svg", "pdf",
        "txt", "md", "rtf", "rtfd", "html", "docx", "odt", "xlsx", "csv", "tsv", "json", "yaml", "plist", "xml",
        "obj", "stl", "ply", "usdc", "usda", "usdz", "abc", "dae",
        "m4a", "wav", "flac", "aiff", "caf", "aac", "alac", "m4r",
        "mp4", "mov", "m4v", "hevc", "720p", "1080p", "480p", "srt", "vtt", "extract",
    ]

    /// Names for the wheel; everything else is just the uppercase extension.
    static func displayTitle(_ target: String) -> String {
        switch target {
        case "md": return "Markdown"
        case "txt": return "Text"
        case "docx": return "Word"
        case "xlsx": return "Excel"
        case "720p": return "MP4 720p"
        case "1080p": return "MP4 1080p"
        case "480p": return "MP4 480p"
        case "hevc": return "HEVC"
        case "jp2": return "JPEG 2000"
        case "m4r": return "Ringtone"
        case "extract": return "Extract"
        case "rtfd": return "RTFD"
        default: return target.uppercased()
        }
    }

    static func normalize(_ target: String) -> String {
        let t = target.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        switch t {
        case "jpg": return "jpeg"
        case "htm": return "html"
        case "tif": return "tiff"
        case "markdown": return "md"
        case "yml": return "yaml"
        case "aif": return "aiff"
        case "text": return "txt"
        default: return t
        }
    }

    static let modelExtensions: Set<String> = ["obj", "stl", "ply", "usd", "usda", "usdc", "usdz", "abc", "dae", "scn"]

    // MARK: What can this file become?

    static func kind(of url: URL) -> Kind {
        if url.hasDirectoryPath { return .other }
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { return .other }
        switch ext {
        case "md", "markdown": return .markdown
        case "xlsx", "csv", "tsv": return .spreadsheet
        case "pptx": return .presentation
        case "json", "plist": return .data
        case "srt", "vtt": return .subtitle
        case "zip", "tar", "tgz", "gz": return .archive
        case "pages", "numbers", "key": return .iwork
        case "rtf", "rtfd", "doc", "docx", "odt", "html", "htm", "webarchive": return .richText
        default: break
        }
        if modelExtensions.contains(ext) { return .model3D }
        guard let ut = UTType(filenameExtension: ext) else { return .other }
        if ut.conforms(to: .svg) { return .svg }
        if ut.conforms(to: .pdf) { return .pdf }
        if ut.conforms(to: .image) { return .image }
        if ut.conforms(to: .plainText) { return .plainText }
        if ut.conforms(to: .movie) || ut.conforms(to: .video) { return .video }
        if ut.conforms(to: .audio) { return .audio }
        return .other
    }

    /// Ordered by usefulness: the wheel shows the first few, "More formats" shows the rest.
    static func targets(for kind: Kind, ext: String = "") -> [String] {
        switch kind {
        case .image: return ["png", "jpeg", "heic", "pdf", "tiff", "gif", "bmp", "avif", "jp2", "ico", "icns", "tga", "psd", "exr", "svg", "txt"]
        case .svg: return ["png", "jpeg", "pdf", "heic", "tiff", "gif", "bmp", "avif", "jp2", "ico", "icns", "tga", "psd"]
        case .pdf: return ["png", "jpeg", "txt", "tiff", "heic", "rtf", "docx", "html", "md", "gif", "bmp"]
        case .richText: return ["pdf", "docx", "rtf", "txt", "html", "md", "odt", "rtfd", "png"]
        case .plainText: return ["pdf", "docx", "rtf", "html", "md", "odt", "rtfd"]
        case .markdown: return ["html", "pdf", "docx", "rtf", "txt", "odt"]
        case .spreadsheet:
            if ext == "xlsx" { return ["csv", "tsv", "json", "html", "md", "xml", "yaml", "txt", "png"] }
            return ["xlsx", ext == "csv" ? "tsv" : "csv", "json", "html", "md", "xml", "yaml"]
        case .presentation: return ["txt", "md", "html", "json", "png"]
        case .data: return ext == "plist" ? ["json", "yaml", "xml", "txt"] : ["yaml", "plist", "csv", "tsv", "xml", "txt"]
        case .model3D: return ["obj", "stl", "ply", "usdc", "usda", "usdz", "abc", "dae", "png"]
        case .subtitle: return [ext == "srt" ? "vtt" : "srt", "txt"]
        case .archive: return ["extract"]
        case .iwork: return ["pdf", "png", "jpeg"]
        case .audio: return ["m4a", "wav", "flac", "aiff", "caf", "aac", "alac", "m4r"]
        case .video: return ["mp4", "mov", "m4v", "hevc", "720p", "1080p", "480p", "gif", "png", "m4a", "wav", "flac", "aiff", "caf", "aac"]
        case .other: return []
        }
    }

    static func targets(for url: URL) -> [String] {
        let ext = url.pathExtension.lowercased()
        let own = normalize(ext)
        return targets(for: kind(of: url), ext: ext).filter { $0 != own && !(own == "usd" && $0 == "usdc") }
    }

    /// Targets every file in the list can be converted to (empty if none / no files).
    static func commonTargets(for urls: [URL]) -> [String] {
        guard var common = urls.first.map(targets(for:)) else { return [] }
        for u in urls.dropFirst() {
            let t = Set(targets(for: u))
            common = common.filter { t.contains($0) }
        }
        return common
    }

    // MARK: Convert

    static func convert(_ input: URL, to rawTarget: String) throws -> [URL] {
        let target = normalize(rawTarget)
        let k = kind(of: input)
        guard targets(for: k, ext: input.pathExtension.lowercased()).contains(target) else {
            throw Failure(message: "\(input.lastPathComponent) can't become \(displayTitle(target))")
        }
        switch k {
        case .image:
            if target == "pdf" { return [try imageToPDF(input)] }
            if target == "svg" { return [try imageToSVG(input)] }
            if target == "txt" { return [try ocr(input)] }
            return [try imageToImage(input, target)]
        case .svg:
            guard let img = NSImage(contentsOf: input) else { throw Failure(message: "Can't read SVG \(input.lastPathComponent)") }
            let cg = try rasterize(img, opaque: target == "jpeg")
            if target == "pdf" { return [try cgToPDF(cg, input)] }
            if target == "ico" || target == "icns" { return [try imageToImage(try writeTemp(cg, input), target, original: input)] }
            guard let type = imageType(for: target) else { throw Failure(message: "Unknown format “\(target)”") }
            return [try write(cg, type: type, to: outputURL(for: input, ext: target))]
        case .pdf:
            guard let doc = PDFDocument(url: input) else { throw Failure(message: "Can't open PDF \(input.lastPathComponent)") }
            if target == "txt" {
                let out = outputURL(for: input, ext: "txt")
                try (doc.string ?? "").write(to: out, atomically: true, encoding: .utf8)
                return [out]
            }
            if ["rtf", "docx", "html", "md"].contains(target) {
                let out = outputURL(for: input, ext: target)
                let text = NSAttributedString(string: doc.string ?? "", attributes: [.font: NSFont.systemFont(ofSize: 12)])
                try onMain { try TextDocs.write(text, as: target, to: out) }
                return [out]
            }
            guard let type = imageType(for: target) else { throw Failure(message: "Unknown format “\(target)”") }
            return try renderPages(doc, of: input, as: type, ext: target)
        case .richText, .plainText, .markdown:
            if target == "png" { return [try MediaDocs.previewPNG(input)] }
            return [try textDocument(input, target)]
        case .spreadsheet:
            if target == "png" { return [try MediaDocs.previewPNG(input)] }
            return try DataDocs.convertSheet(input, target)
        case .presentation:
            if target == "png" { return [try MediaDocs.previewPNG(input)] }
            return [try DataDocs.convertSlides(input, target)]
        case .data:
            return [try Structured.convert(input, target)]
        case .model3D:
            return [try MediaDocs.convert3D(input, target)]
        case .subtitle:
            return [try DataDocs.convertSubtitle(input, target)]
        case .archive:
            return [try DataDocs.extract(input)]
        case .iwork:
            return [try MediaDocs.convertIWork(input, target)]
        case .audio:
            if target == "m4a" { return [try MediaDocs.convertVideo(input, "m4a")] }
            return [try MediaDocs.convertAudio(input, target)]
        case .video:
            return [try MediaDocs.convertVideo(input, target)]
        case .other:
            throw Failure(message: "Unsupported file")
        }
    }

    /// Runs `work` on the main thread (AppKit's HTML and text engines need it) and waits.
    static func onMain<T>(_ work: @escaping () throws -> T) throws -> T {
        var result: Result<T, Error>!
        let run = { result = Result { try work() } }
        if Thread.isMainThread { run() } else { DispatchQueue.main.sync(execute: run) }
        return try result.get()
    }

    private static func writeTemp(_ cg: CGImage, _ original: URL) throws -> URL {
        let dir = try DataDocs.tempDir()
        return try write(cg, type: .png, to: dir.appendingPathComponent(original.deletingPathExtension().lastPathComponent + ".png"))
    }

    // MARK: Images

    private static func imageToImage(_ input: URL, _ target: String, original: URL? = nil) throws -> URL {
        guard let type = imageType(for: target) else { throw Failure(message: "Unknown format “\(target)”") }
        guard let src = CGImageSourceCreateWithURL(input as CFURL, nil), CGImageSourceGetCount(src) > 0 else {
            throw Failure(message: "\(input.lastPathComponent) isn't a readable image")
        }
        let out = outputURL(for: original ?? input, ext: target)
        if let side = ["ico": 256, "icns": 512][target] {
            // Icon formats want a square canvas of a standard size: fit the picture inside it, centred.
            let opts = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts),
                  let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw Failure(message: "Couldn't read the image")
            }
            let w = CGFloat(thumb.width), h = CGFloat(thumb.height)
            let k = CGFloat(side) / max(w, h)
            ctx.draw(thumb, in: CGRect(x: (CGFloat(side) - w * k) / 2, y: (CGFloat(side) - h * k) / 2, width: w * k, height: h * k))
            guard let square = ctx.makeImage() else { throw Failure(message: "Couldn't render the icon") }
            return try write(square, type: type, to: out)
        }
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, type.identifier as CFString, 1, nil) else {
            throw Failure(message: "This Mac can't write \(displayTitle(target))")
        }
        CGImageDestinationAddImageFromSource(dest, src, 0, nil)
        guard CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: out)
            throw Failure(message: "Conversion to \(displayTitle(target)) failed")
        }
        return out
    }

    static func write(_ cg: CGImage, type: UTType, to out: URL) throws -> URL {
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, type.identifier as CFString, 1, nil) else {
            throw Failure(message: "This Mac can't write \(type.preferredFilenameExtension ?? "that format")")
        }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { throw Failure(message: "Couldn't write image") }
        return out
    }

    private static func imageToPDF(_ input: URL) throws -> URL {
        guard let img = NSImage(contentsOf: input), let page = PDFPage(image: img) else {
            throw Failure(message: "\(input.lastPathComponent) isn't a readable image")
        }
        let doc = PDFDocument()
        doc.insert(page, at: 0)
        let out = outputURL(for: input, ext: "pdf")
        guard doc.write(to: out) else { throw Failure(message: "Couldn't write PDF") }
        return out
    }

    private static func cgToPDF(_ cg: CGImage, _ input: URL) throws -> URL {
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        guard let page = PDFPage(image: img) else { throw Failure(message: "Couldn't build PDF") }
        let doc = PDFDocument()
        doc.insert(page, at: 0)
        let out = outputURL(for: input, ext: "pdf")
        guard doc.write(to: out) else { throw Failure(message: "Couldn't write PDF") }
        return out
    }

    /// Wraps the bitmap in an SVG container (it is NOT vectorised).
    private static func imageToSVG(_ input: URL) throws -> URL {
        guard let src = CGImageSourceCreateWithURL(input as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw Failure(message: "\(input.lastPathComponent) isn't a readable image")
        }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw Failure(message: "Couldn't encode image")
        }
        CGImageDestinationAddImage(dest, cg, nil)
        CGImageDestinationFinalize(dest)
        let w = cg.width, h = cg.height
        let svg = """
        <?xml version="1.0" encoding="UTF-8"?>
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="\(w)" height="\(h)" viewBox="0 0 \(w) \(h)">
          <image width="\(w)" height="\(h)" xlink:href="data:image/png;base64,\((data as Data).base64EncodedString())"/>
        </svg>
        """
        let out = outputURL(for: input, ext: "svg")
        try svg.write(to: out, atomically: true, encoding: .utf8)
        return out
    }

    private static func rasterize(_ img: NSImage, opaque: Bool) throws -> CGImage {
        var size = img.size
        guard size.width > 0, size.height > 0 else { throw Failure(message: "Image has no size") }
        let longest = max(size.width, size.height)
        let k = longest < 1024 ? 1024 / longest : 1
        size = NSSize(width: size.width * k, height: size.height * k)
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw Failure(message: "Couldn't allocate bitmap")
        }
        if opaque {
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        img.draw(in: CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        guard let cg = ctx.makeImage() else { throw Failure(message: "Couldn't render image") }
        return cg
    }

    /// Recognised text of an image, via Vision (on-device).
    private static func ocr(_ input: URL) throws -> URL {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        try VNImageRequestHandler(url: input).perform([req])
        let text = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        guard !text.isEmpty else { throw Failure(message: "No text found in \(input.lastPathComponent)") }
        let out = outputURL(for: input, ext: "txt")
        try text.write(to: out, atomically: true, encoding: .utf8)
        return out
    }

    // MARK: PDF

    private static func renderPages(_ doc: PDFDocument, of input: URL, as type: UTType, ext: String) throws -> [URL] {
        var outs: [URL] = []
        let scale: CGFloat = 2
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            let box = page.bounds(for: .mediaBox)
            let w = Int(box.width * scale), h = Int(box.height * scale)
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.scaleBy(x: scale, y: scale)
            page.draw(with: .mediaBox, to: ctx)
            guard let cg = ctx.makeImage() else { continue }
            let out = outputURL(for: input, ext: ext, suffix: doc.pageCount > 1 ? " p\(i + 1)" : "")
            if (try? write(cg, type: type, to: out)) != nil { outs.append(out) }
        }
        if outs.isEmpty { throw Failure(message: "Couldn't render \(input.lastPathComponent)") }
        return outs
    }

    /// One PDF from PDFs and images, in the order given. Saved beside the first file.
    static func mergePDF(_ urls: [URL]) throws -> URL {
        let doc = PDFDocument()
        for u in urls {
            if let d = PDFDocument(url: u) {
                for i in 0..<d.pageCount { if let p = d.page(at: i) { doc.insert(p, at: doc.pageCount) } }
            } else if let img = NSImage(contentsOf: u), let p = PDFPage(image: img) {
                doc.insert(p, at: doc.pageCount)
            }
        }
        guard doc.pageCount > 0, let first = urls.first else { throw Failure(message: "Nothing to merge") }
        let out = uniqueURL(dir: first.deletingLastPathComponent(),
                            base: first.deletingPathExtension().lastPathComponent + " (merged)", ext: "pdf")
        guard doc.write(to: out) else { throw Failure(message: "Couldn't write merged PDF") }
        return out
    }

    // MARK: Rich / plain text / Markdown (AppKit text engine; HTML import must run on the main thread)

    private static func textDocument(_ input: URL, _ target: String) throws -> URL {
        try onMain {
            let out = outputURL(for: input, ext: target)
            let ext = input.pathExtension.lowercased()
            if (ext == "md" || ext == "markdown") && target == "html" {
                let md = try String(contentsOf: input, encoding: .utf8)
                try Markdown.html(md, title: input.deletingPathExtension().lastPathComponent).write(to: out, atomically: true, encoding: .utf8)
            } else {
                try TextDocs.write(try TextDocs.load(input), as: target, to: out)
            }
            return out
        }
    }

    // MARK: Output naming

    static func outputURL(for input: URL, ext: String, suffix: String = "") -> URL {
        uniqueURL(dir: input.deletingLastPathComponent(),
                  base: input.deletingPathExtension().lastPathComponent + " (converted)" + suffix, ext: ext)
    }

    static func uniqueURL(dir: URL, base: String, ext: String) -> URL {
        let fm = FileManager.default
        func make(_ b: String) -> URL { ext.isEmpty ? dir.appendingPathComponent(b) : dir.appendingPathComponent(b).appendingPathExtension(ext) }
        var url = make(base)
        var n = 2
        while fm.fileExists(atPath: url.path) { url = make("\(base) \(n)"); n += 1 }
        return url
    }
}
