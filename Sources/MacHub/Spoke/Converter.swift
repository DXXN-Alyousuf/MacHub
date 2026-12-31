import AppKit
import AVFoundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Built-in conversion engines. Output goes BESIDE the original as
/// "<name> (converted).<ext>" and never overwrites anything.
enum Converter {
    /// How far the current file is, 0…1. Set by whoever wants to show it; long conversions report to it.
    @TaskLocal static var progress: (@Sendable (Double) -> Void)?

    /// Some files take two steps, with a file of our own in between. The result is still named after the file that was given.
    @TaskLocal static var original: URL?

    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    enum Kind: String {
        case image, svg, pdf, richText, plainText, markdown, spreadsheet, presentation, data, model3D, subtitle, archive, iwork
        case audio, video, book, comic, font, folder, other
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
        case "jxl": return UTType("public.jpeg-xl")
        default: return UTType(filenameExtension: target)
        }
    }

    /// Picture formats that ImageIO can write on this Mac.
    private static let imageIO = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
    static func canWrite(_ target: String) -> Bool { Media.writes.contains(target) || imageType(for: target).map { imageIO.contains($0.identifier) } ?? false }

    /// Every format Mac Hub can produce, for the settings picker.
    static let allTargets = [
        "png", "jpeg", "webp", "heic", "tiff", "gif", "bmp", "avif", "jp2", "jxl", "ico", "icns", "tga", "psd", "exr", "ppm", "qoi", "pcx", "svg", "pdf",
        "txt", "md", "rtf", "rtfd", "html", "docx", "doc", "odt", "epub", "webarchive", "xlsx", "ods", "csv", "tsv", "json", "jsonl", "yaml", "toml", "ini", "plist", "xml",
        "obj", "stl", "3mf", "glb", "ply", "usdc", "usda", "usdz", "abc", "dae",
        "mp3", "m4a", "wav", "flac", "aiff", "ogg", "opus", "wma", "ac3", "caf", "aac", "alac", "m4r",
        "mp4", "mov", "m4v", "webm", "mkv", "avi", "wmv", "mpg", "flv", "ts", "3gp", "hevc", "720p", "1080p", "480p",
        "srt", "vtt", "ass", "sbv", "lrc", "ttf", "otf", "woff", "cbz", "zip", "7z", "tgz", "txz", "extract",
    ]

    /// How many different files it can make: a video in another size is no other kind.
    static let fileKinds = Set(allTargets.map(Media.fileExtension)).subtracting(["extract"]).count

    /// Names for the wheel; everything else is just the uppercase extension.
    static func displayTitle(_ target: String) -> String {
        switch target {
        case "md": return "Markdown"
        case "txt": return "Text"
        case "docx": return "Word"
        case "xlsx": return "Excel"
        case "doc": return "Word 97"
        case "ods": return "OpenDocument"
        case "webp": return "WebP"
        case "webm": return "WebM"
        case "ogg": return "Ogg"
        case "opus": return "Opus"
        case "webarchive": return "Web Archive"
        case "tgz": return "TAR.GZ"
        case "txz": return "TAR.XZ"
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
        case "tif": return "tiff"
        case "markdown": return "md"
        case "yml": return "yaml"
        case "aif", "aifc": return "aiff"
        case "jfif", "jpe": return "jpeg"
        case "htm", "xhtml": return "html"
        case "ndjson": return "jsonl"
        case "cfg": return "ini"
        case "mpeg", "mpe": return "mpg"
        case "mts", "m2ts", "m2t": return "ts"
        case "oga": return "ogg"
        case "ssa": return "ass"
        case "tab": return "tsv"
        case "wave": return "wav"
        case "heif", "hif": return "heic"
        case "j2k", "jpf", "jpx": return "jp2"
        case "text": return "txt"
        default: return t
        }
    }

    static let modelExtensions: Set<String> = ["obj", "stl", "ply", "usd", "usda", "usdc", "usdz", "abc", "dae", "scn", "3mf", "glb", "gltf"]
    static let sheetExtensions: Set<String> = Workbook.excel.union(["xls", "xlt", "ods", "ots", "csv", "tsv", "tab"])
    static let slideExtensions: Set<String> = ["pptx", "ppsx", "potx", "pptm", "ppsm", "potm", "odp", "otp", "ppt", "pps"]
    static let richExtensions: Set<String> = ["rtf", "rtfd", "doc", "dot", "docx", "docm", "dotx", "dotm", "odt", "ott", "html", "htm", "xhtml", "webarchive"]
    private static let rawPhotos: Set<String> = ["3fr", "arw", "cr2", "cr3", "crw", "dcr", "dng", "erf", "fff", "iiq", "kdc", "mos", "mrw", "nef", "nrw", "orf", "pef", "raf", "raw", "rw2", "rwl", "sr2", "srf", "srw", "x3f"]

    // MARK: What can this file become?

    static func kind(of url: URL) -> Kind {
        let ext = url.pathExtension.lowercased()
        if url.hasDirectoryPath { return ext == "rtfd" ? .richText : ["pages", "numbers", "key"].contains(ext) ? .iwork : .folder }
        guard !ext.isEmpty else { return .other }
        switch ext {
        case "md", "markdown", "mdown", "mkd": return .markdown
        case "pages", "numbers", "key": return .iwork
        case "svg", "svgz": return .svg
        case "pdf", "ai": return .pdf      // Illustrator writes a PDF into its files
        case "txt", "text", "log": return .plainText
        case "mid", "midi", "m3u", "m3u8", "pls": return .other      // notes and lists, not sound
        case "ts", "mts": return Media.isTransportStream(url) ? .video : .plainText      // TypeScript
        default: break
        }
        if sheetExtensions.contains(ext) { return .spreadsheet }
        if slideExtensions.contains(ext) { return .presentation }
        if Structured.extensions.contains(ext) { return .data }
        if Subtitles.extensions.contains(ext) { return .subtitle }
        if Archives.extensions.contains(ext) { return .archive }
        if Archives.comics.contains(ext) { return .comic }
        if Book.extensions.contains(ext) { return .book }
        if Fonts.extensions.contains(ext) { return .font }
        if richExtensions.contains(ext) { return .richText }
        if modelExtensions.contains(ext) { return .model3D }
        if Media.video.contains(ext) { return .video }
        if Media.audio.contains(ext) { return .audio }
        if Media.pictures.contains(ext) || rawPhotos.contains(ext) { return .image }
        guard let ut = UTType(filenameExtension: ext) else { return .other }
        if ut.conforms(to: .image) { return .image }
        if ut.conforms(to: .text) { return .plainText }
        if ut.conforms(to: .movie) || ut.conforms(to: .video) { return .video }
        if ut.conforms(to: .audio) { return .audio }
        return .other
    }

    /// Ordered by usefulness: the wheel shows the first few, "More formats" shows the rest.
    static func targets(for kind: Kind, ext: String = "") -> [String] {
        switch kind {
        case .image: return ["png", "jpeg", "heic", "webp", "pdf", "tiff", "gif", "avif", "bmp", "svg", "txt", "ico", "icns", "jp2", "jxl", "tga", "psd", "exr", "ppm", "qoi", "pcx"].filter { ["pdf", "svg", "txt"].contains($0) || canWrite($0) }
        case .svg: return ["png", "jpeg", "pdf", "stl", "webp", "heic", "tiff", "gif", "bmp", "avif", "ico", "icns", "jp2", "tga", "psd"].filter { ["pdf", "stl"].contains($0) || canWrite($0) }
        case .pdf: return ["png", "jpeg", "docx", "txt", "tiff", "heic", "webp", "rtf", "html", "md", "epub", "gif", "bmp"]
        case .richText: return ["pdf", "docx", "rtf", "txt", "html", "md", "odt", "epub", "doc", "rtfd", "webarchive", "png"]
        case .plainText: return ["pdf", "docx", "rtf", "html", "md", "odt", "epub", "doc", "rtfd"]
        case .markdown: return ["html", "pdf", "docx", "rtf", "txt", "epub", "odt", "doc", "rtfd"]
        case .book: return ["pdf", "docx", "txt", "html", "epub", "md", "rtf", "odt"]
        case .comic: return ["pdf", "cbz", "extract"]
        case .spreadsheet: return ["xlsx", "csv", "pdf", "ods", "json", "html", "tsv", "md", "xml", "yaml", "txt"] + (["csv", "tsv", "tab"].contains(ext) ? [] : ["png"])
        case .presentation: return ["ppt", "pps"].contains(ext) ? ["png"] : ["txt", "md", "html", "json", "png"]
        case .data: return ["json", "yaml", "csv", "xlsx", "xml", "plist", "toml", "tsv", "jsonl", "ini", "txt"]
        case .model3D: return ["stl", "obj", "3mf", "glb", "usdz", "ply", "usdc", "usda", "abc", "dae", "png"]
        case .subtitle: return ["srt", "vtt", "ass", "txt", "sbv", "lrc", "csv"]
        case .archive: return ["extract"] + Archives.targets
        case .folder: return Archives.targets
        case .iwork: return ["pdf", "png", "jpeg"]
        case .font: return Fonts.targets
        case .audio: return ["mp3", "m4a", "wav", "flac", "aac", "aiff", "ogg", "opus", "m4r", "caf", "alac", "wma", "ac3"]
        case .video: return ["mp4", "mov", "mp3", "gif", "webm", "mkv", "hevc", "1080p", "720p", "480p", "m4a", "wav", "png", "m4v", "avi", "webp", "wmv", "mpg", "flv", "ts", "3gp", "jpeg", "flac", "aiff", "aac", "ogg", "opus", "caf"]
        case .other: return []
        }
    }

    static func targets(for url: URL) -> [String] {
        let ext = url.pathExtension.lowercased(), kind = kind(of: url)
        let own = normalize(ext)
        var all = targets(for: kind, ext: ext)
        if kind == .image, ["gif", "webp", "png", "apng"].contains(ext), isAnimated(url) { all = ["mp4", "webm"] + all }
        return all.filter { $0 != own && !(own == "usd" && $0 == "usdc") }
    }

    /// More than one picture that follow each other in time.
    static func isAnimated(_ url: URL) -> Bool {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(src) > 1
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

    /// Where the converters write, while they are at work.
    @TaskLocal static var place: URL?
    /// Where the file goes then, if that isn't beside the original.
    @TaskLocal private static var goal: URL?

    /// What is made only comes to stand beside the original when it is complete. Whatever goes wrong before that, even quitting, leaves nothing half made there.
    static func convert(_ input: URL, to target: String, into folder: URL? = nil) throws -> [URL] {
        if place != nil { return try make(input, target) }
        let fm = FileManager.default, dir = folder ?? input.deletingLastPathComponent()
        guard fm.fileExists(atPath: input.path) else { throw Failure(message: "\(input.lastPathComponent) isn't there any more") }
        guard fm.isReadableFile(atPath: input.path) else { throw Failure(message: "Mac Hub isn't allowed to read \(input.lastPathComponent)") }
        guard fm.fileExists(atPath: dir.path) else { throw Failure(message: "The folder “\(dir.lastPathComponent)” isn't there any more. Choose another one in Settings") }
        guard access(dir.path, W_OK) == 0 else { throw Failure(message: "Mac Hub can't write into the folder “\(dir.lastPathComponent)”") }
        // On the disk where the file goes, so that moving it there is one step.
        let work = try DataDocs.tempDir(beside: folder ?? input)
        defer { try? fm.removeItem(at: work) }
        let made = try $goal.withValue(folder) { try $place.withValue(work) { try make(input, target) } }
        /// The name was free when it was chosen. In the meantime another file can have taken it.
        func move(_ file: URL) throws -> URL {
            guard file.deletingLastPathComponent().standardizedFileURL.path == work.standardizedFileURL.path else { return file }
            var out = dir.appendingPathComponent(file.lastPathComponent)
            if fm.fileExists(atPath: out.path) {
                let isFolder = (try? file.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true && file.pathExtension != "rtfd"
                out = isFolder ? uniqueURL(dir: dir, base: file.lastPathComponent, ext: "") : uniqueURL(dir: dir, base: file.deletingPathExtension().lastPathComponent, ext: file.pathExtension)
            }
            try fm.moveItem(at: file, to: out)
            return out
        }
        let outs = try made.map(move)
        // The colours of an OBJ stand in a file of their own.
        for file in try fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil) where file.pathExtension == "mtl" { _ = try move(file) }
        return outs
    }

    /// For work on files of our own, somewhere else.
    static func apart<T>(_ work: () throws -> T) rethrows -> T { try $original.withValue(nil) { try $place.withValue(nil, operation: work) } }

    private static func make(_ input: URL, _ rawTarget: String) throws -> [URL] {
        let target = normalize(rawTarget), k = kind(of: input), ext = input.pathExtension.lowercased(), name = input.lastPathComponent
        guard targets(for: k, ext: ext).contains(target) || targets(for: input).contains(target) else {
            throw Failure(message: "\(name) can't become \(displayTitle(target))")
        }
        switch k {
        case .image:
            if target == "mp4" || target == "webm" { return [try Media.convert(input, target)] }
            return try withReadablePicture(input) { picture in
                if target == "pdf" { return [try imageToPDF(picture)] }
                if target == "svg" { return [try imageToSVG(picture)] }
                if target == "txt" { return [try ocr(picture)] }
                return [try imageToImage(picture, target)]
            }
        case .svg:
            let data = try svgData(input)
            guard let img = NSImage(data: data) else { throw Failure(message: "Can't read SVG \(name)") }
            if target == "stl" { return [try svgToSTL(img, data, input)] }
            let cg = try rasterize(img, opaque: target == "jpeg")
            if target == "pdf" { return [try cgToPDF(cg, input)] }
            if target == "ico" || target == "icns" {
                let temp = try writeTemp(cg, input)
                defer { try? FileManager.default.removeItem(at: temp.deletingLastPathComponent()) }
                return [try imageToImage(temp, target, original: input)]
            }
            return [try save(cg, as: target, to: outputURL(for: input, ext: target))]
        case .pdf:
            guard let doc = PDFDocument(url: input) else { throw Failure(message: "Can't open \(name) as a PDF") }
            guard !doc.isLocked else { throw Failure(message: "\(name) is locked with a password") }
            if ["txt", "rtf", "docx", "html", "md", "epub"].contains(target) {
                let text = doc.string ?? "", out = outputURL(for: input, ext: target)
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure(message: "\(name) has no text in it, only pictures") }
                if target == "txt" { try text.write(to: out, atomically: true, encoding: .utf8); return [out] }
                let attr = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 12)])
                try onMain { try TextDocs.write(attr, as: target, to: out, title: input.deletingPathExtension().lastPathComponent) }
                return [out]
            }
            return try renderPages(doc, of: input, as: target)
        case .richText, .plainText, .markdown, .book:
            if target == "png" { return [try MediaDocs.previewPNG(input)] }
            return [try textDocument(input, target)]
        case .spreadsheet:
            if target == "png" { return [try MediaDocs.previewPNG(input)] }
            return try DataDocs.convertSheet(input, target)
        case .presentation:
            if target == "png" { return [try MediaDocs.previewPNG(input)] }
            return [try DataDocs.convertSlides(input, target)]
        case .data: return [try Structured.convert(input, target)]
        case .model3D: return [try MediaDocs.convert3D(input, target)]
        case .subtitle: return [try DataDocs.convertSubtitle(input, target)]
        case .archive, .folder: return [try Archives.convert(input, target)]
        case .comic: return [try Archives.convertComic(input, target)]
        case .font: return try Fonts.convert(input, target)
        case .iwork: return [try MediaDocs.convertIWork(input, target)]
        case .audio, .video:
            // Apple's own tools first, for what they know: they are quicker. Whatever they can't do, FFmpeg gets.
            if Media.apple.contains(ext), k == .audio ? target == "m4a" || MediaDocs.audioFormats[target] != nil : MediaDocs.videoTargets.contains(target) {
                do { return [try k == .audio && target != "m4a" ? MediaDocs.convertAudio(input, target) : MediaDocs.convertVideo(input, target)] }
                catch { if Task.isCancelled { throw error } }
            }
            return [try Media.convert(input, target)]
        case .other: throw Failure(message: "Mac Hub doesn't know this kind of file")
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

    /// Gives the file itself, or a PNG of it when only FFmpeg can read it.
    static func withReadablePicture<T>(_ input: URL, _ work: (URL) throws -> T) throws -> T {
        if let src = CGImageSourceCreateWithURL(input as CFURL, nil), CGImageSourceGetCount(src) > 0, CGImageSourceCopyPropertiesAtIndex(src, 0, nil) != nil {
            try checkSize(src, input.lastPathComponent)
            return try work(input)
        }
        let dir = try DataDocs.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = dir.appendingPathComponent("picture.png")
        do { _ = try FFmpeg.make(input, out: png, seconds: nil, tries: [["-map", "0:v:0", "-frames:v", "1", "-update", "1"]]) }
        catch { throw Failure(message: "\(input.lastPathComponent) isn't a readable image") }
        return try $original.withValue(original ?? input) { try work(png) }
    }

    /// A few bytes can claim to be a picture of 60,000 × 60,000, and each million pixels takes 4 MB, several times over.
    static func checkSize(_ src: CGImageSource, _ name: String) throws {
        guard let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any], let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return }
        if Double(w) * Double(h) > 400_000_000 { throw Failure(message: "\(name) is too big: \(w) × \(h) pixels") }
    }

    /// Without this, a TIFF is as big as its pixels.
    private static func extras(_ type: UTType) -> CFDictionary? { type == .tiff ? [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5]] as CFDictionary : nil }      // 5 is LZW

    /// .svgz is a packed .svg.
    static func svgData(_ input: URL) throws -> Data {
        let data = try Data(contentsOf: input)
        guard data.starts(with: [0x1F, 0x8B]) else { return data }
        let dir = try DataDocs.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let packed = dir.appendingPathComponent("picture.gz")
        try data.write(to: packed)
        try DataDocs.run("/usr/bin/gunzip", [packed.path])
        return try Data(contentsOf: dir.appendingPathComponent("picture"))
    }

    /// Writes a picture in any format, with FFmpeg where macOS can't.
    static func save(_ cg: CGImage, as target: String, to out: URL) throws -> URL {
        guard Media.writes.contains(target) else {
            guard let type = imageType(for: target) else { throw Failure(message: "Unknown format “\(target)”") }
            return try write(cg, type: type, to: out)
        }
        if target == "webp", max(cg.width, cg.height) > 16_383 { throw Failure(message: "WebP pictures can be at most 16383 pixels wide or high") }
        // Its colours are those of the web, so a photo from an iPhone is brought there first.
        guard let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure(message: "The picture is too big") }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        guard let flat = ctx.makeImage() else { throw Failure(message: "The picture is too big") }
        let png = try writeTemp(flat, out)
        defer { try? FileManager.default.removeItem(at: png.deletingLastPathComponent()) }
        let args = target == "webp" ? ["-c:v", "libwebp", "-q:v", "85", "-compression_level", "5"] : target == "pcx" ? ["-pix_fmt", "rgb24"] : target == "ppm" ? ["-pix_fmt", "rgb24"] : []
        return try FFmpeg.make(png, out: out, seconds: nil, tries: [["-map", "0:v:0", "-frames:v", "1"] + (target == "webp" ? [] : ["-update", "1"]) + args])
    }

    private static func imageToImage(_ input: URL, _ target: String, original: URL? = nil) throws -> URL {
        if Media.writes.contains(target) { return try save(try ImageTools.picture(input), as: target, to: outputURL(for: original ?? input, ext: target)) }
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
        CGImageDestinationAddImageFromSource(dest, src, 0, extras(type))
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
        CGImageDestinationAddImage(dest, cg, extras(type))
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

    private static func rasterize(_ img: NSImage, opaque: Bool, longest side: CGFloat? = nil) throws -> CGImage {
        var size = img.size
        let longest = max(size.width, size.height)
        guard size.width > 0, size.height > 0, longest.isFinite else { throw Failure(message: "The picture has no size") }
        let k = side.map { $0 / longest } ?? (longest < 1024 ? 1024 / longest : min(1, 12_000 / longest))
        size = NSSize(width: max(1, size.width * k), height: max(1, size.height * k))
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

    /// How thick a drawing becomes in 3D, and how long its longer side if the file doesn't say, in millimetres.
    struct SolidSize {
        static let thicknessKey = "stlThickness", sideKey = "stlSide", thicknesses = 0.2...50.0, sides = 5.0...1000.0
        var thickness = 3.0, side = 100.0
    }

    /// A drawing as a plate, for 3D printing.
    private static func svgToSTL(_ img: NSImage, _ data: Data, _ input: URL) throws -> URL {
        let solid = SolidSize(.standard)
        let cg = try rasterize(img, opaque: false, longest: 2048), w = cg.width, h = cg.height, row = cg.bytesPerRow
        guard let raw = cg.dataProvider?.data as Data?, raw.count >= row * (h - 1) + w * 4 else { throw Failure(message: "Couldn't render image") }
        let rgba = raw.withUnsafeBytes { raw in (0..<h).flatMap { raw[$0 * row..<$0 * row + w * 4] } }
        let (ink, level) = Solid.ink(rgba, w, h), size = Solid.size(svg: data)
        let mesh = try Solid.mesh(ink: ink, width: w, height: h, level: level, thickness: solid.thickness) { drawn in
            size.x > 0 ? size.x / Double(w) : size.y > 0 ? size.y / Double(h) : solid.side / max(drawn.x, drawn.y)
        }
        guard let mesh else { throw Failure(message: "\(input.lastPathComponent) has too many details for a 3D model") }
        let out = outputURL(for: input, ext: "stl")
        try mesh.data(as: "stl").write(to: out)
        return out
    }

    /// Recognised text of an image, via Vision (on-device).
    private static func ocr(_ input: URL) throws -> URL {
        guard let text = try readText(VNImageRequestHandler(url: input)) else { throw Failure(message: "No text found in \(input.lastPathComponent)") }
        let out = outputURL(for: input, ext: "txt")
        try text.write(to: out, atomically: true, encoding: .utf8)
        return out
    }

    // MARK: PDF

    /// A page's place and how much to enlarge it. nil for a page without a size, and less for one that would fill the memory: a PDF can claim any size.
    static func pageSize(_ page: PDFPage, wanted: CGFloat) -> (box: CGRect, scale: CGFloat)? {
        let box = page.bounds(for: .cropBox), side = max(box.width, box.height)
        guard side.isFinite, box.width >= 1, box.height >= 1, box.minX.isFinite, box.minY.isFinite else { return nil }
        return (box, min(wanted, 12_000 / side))
    }

    private static func renderPages(_ doc: PDFDocument, of input: URL, as ext: String) throws -> [URL] {
        var outs: [URL] = []
        for i in 0..<doc.pageCount {
            if Task.isCancelled { throw CancellationError() }
            progress?(Double(i) / Double(doc.pageCount))
            // Otherwise what each page took stays in memory until the last one is done.
            autoreleasepool {
                guard let page = doc.page(at: i), let (box, scale) = pageSize(page, wanted: 2) else { return }
                // The box is that of the page before it is turned.
                let turned = page.rotation % 180 != 0, w = Int((turned ? box.height : box.width) * scale), h = Int((turned ? box.width : box.height) * scale)
                guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                ctx.setFillColor(CGColor(gray: 1, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.scaleBy(x: scale, y: scale)
                page.draw(with: .cropBox, to: ctx)
                guard let cg = ctx.makeImage() else { return }
                let out = outputURL(for: input, ext: ext, suffix: doc.pageCount > 1 ? " p\(i + 1)" : "")
                if (try? save(cg, as: ext, to: out)) != nil { outs.append(out) }
            }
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
        let out = outputURL(for: input, ext: target), title = (original ?? input).deletingPathExtension().lastPathComponent, k = kind(of: input)
        // A web page, a book and Markdown already are what the first two want: nothing gets lost on the way.
        if target == "html" || target == "epub", k == .markdown || k == .book || ["html", "htm", "xhtml"].contains(input.pathExtension.lowercased()) {
            let page = k == .markdown ? Markdown.html(try TextFile.read(input), title: title) : k == .book ? try Book.html(input) : try TextFile.read(input)
            if target == "html" { try page.write(to: out, atomically: true, encoding: .utf8) } else { try Book.epub(title: title, body: page).write(to: out) }
            return out
        }
        let text = try TextDocs.loadSafely(input)
        // Hundreds of pages take a while. Mac Hub must go on meanwhile.
        if target == "pdf" { try TextDocs.pdf(text, to: out) } else { try onMain { try TextDocs.write(text, as: target, to: out, title: title) } }
        return out
    }

    // MARK: Output naming

    static func outputURL(for given: URL, ext: String, suffix: String = "") -> URL {
        let input = original ?? given
        return free(input.deletingLastPathComponent(), input.deletingPathExtension().lastPathComponent + " (converted)" + suffix, ext)
    }

    static func outputFolder(for given: URL, name: String) -> URL {
        free((original ?? given).deletingLastPathComponent(), name + " (converted)", "")
    }

    /// A name that nothing in `dir` has. While a converter is at work, the file itself goes into its folder.
    private static func free(_ dir: URL, _ base: String, _ ext: String) -> URL {
        guard let place else { return uniqueURL(dir: dir, base: base, ext: ext) }
        return uniqueURL(dir: place, base: base, ext: ext, besides: goal ?? dir)
    }

    /// A name can have 255 bytes, and the tools that write need some of them for a name of their own in the meantime. A longer one loses the end of its first part, and keeps what was added, such as " (converted)".
    static func fitting(_ base: String, _ ext: String) -> String {
        let room = 225 - ext.utf8.count
        guard base.utf8.count > room else { return base }
        let added = base.range(of: " (", options: .backwards).map { String(base[$0.lowerBound...]) }.flatMap { $0.utf8.count < 60 ? $0 : nil } ?? ""
        var name = base.dropLast(added.count)
        while !name.isEmpty, name.utf8.count + added.utf8.count > room { name.removeLast() }
        return String(name) + added
    }

    static func uniqueURL(dir: URL, base: String, ext: String, besides: URL? = nil) -> URL {
        let fm = FileManager.default
        let base = fitting(base, ext)
        func make(_ b: String) -> URL { ext.isEmpty ? dir.appendingPathComponent(b) : dir.appendingPathComponent(b).appendingPathExtension(ext) }
        var url = make(base)
        var n = 2
        while fm.fileExists(atPath: url.path) || besides.map({ fm.fileExists(atPath: $0.appendingPathComponent(url.lastPathComponent).path) }) == true { url = make("\(base) \(n)"); n += 1 }
        return url
    }
}

extension Converter.SolidSize {
    /// As chosen in Settings. Anything that makes no sense there counts as not chosen.
    init(_ store: UserDefaults) {
        let t = store.double(forKey: Self.thicknessKey), s = store.double(forKey: Self.sideKey)
        if Self.thicknesses.contains(t) { thickness = t }
        if Self.sides.contains(s) { side = s }
    }
}
