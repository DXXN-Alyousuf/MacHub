import AppKit
import Compression
import PDFKit

/// Unpacks and makes archives with the tools of macOS (libarchive).
enum Archives {
    static let extensions: Set<String> = ["zip", "tar", "tgz", "gz", "tbz", "tbz2", "bz2", "txz", "xz", "tzst", "7z", "rar", "cab", "iso", "lha", "lzh", "cpio", "ar", "deb", "rpm", "xar", "pkg",
                                          "jar", "war", "apk", "ipa", "xpi", "whl", "crx", "vsix"]
    static let comics: Set<String> = ["cbz", "cbr", "cb7", "cbt"]
    static let targets = ["zip", "7z", "tgz", "txz"]

    struct Item: Hashable { var path: String, size: Int64, folder: Bool }

    /// tar asks for a password on the keyboard: without one it must stop, not wait.
    @discardableResult
    private static func tar(_ args: [String], in dir: URL? = nil) throws -> String {
        do { return try DataDocs.run("/usr/bin/tar", args, in: dir) } catch {
            let text = error.localizedDescription.lowercased()
            if text.contains("passphrase") || text.contains("encrypted") { throw Converter.Failure(message: "This archive is locked with a password") }
            if text.contains("unrecognized archive") || text.contains("truncated") || text.contains("damaged") { throw Converter.Failure(message: "This archive is damaged, or not what its name says") }
            throw error
        }
    }

    /// A single packed file, not an archive with files in it.
    private static func isSingle(_ url: URL) -> Bool {
        ["gz", "bz2", "xz"].contains(url.pathExtension.lowercased()) && url.deletingPathExtension().pathExtension.lowercased() != "tar"
    }

    static func list(_ url: URL) throws -> [Item] {
        if isSingle(url) { return [Item(path: url.deletingPathExtension().lastPathComponent, size: -1, folder: false)] }
        // "-rw-r--r--  0 user group   123 Jan  1 12:00 name with spaces"
        return try tar(["-tvf", url.path]).split(separator: "\n").compactMap { line in
            let f = line.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: true)
            guard f.count == 9, let size = Int64(f[4]) else { return nil }
            return Item(path: String(f[8]), size: size, folder: f[0].hasPrefix("d"))
        }
    }

    static func extract(_ input: URL) throws -> URL {
        let single = isSingle(input), base = input.deletingPathExtension()
        let name = base.pathExtension.lowercased() == "tar" ? base.deletingPathExtension().lastPathComponent : base.lastPathComponent
        let dir = Converter.outputFolder(for: input, name: name)
        let work = try DataDocs.tempDir(beside: dir)
        defer { try? FileManager.default.removeItem(at: work) }
        if !single {
            // A small file can unpack to far more than the disk holds.
            let total = try list(input).reduce(Int64(0)) { $0.addingReportingOverflow(max($1.size, 0)).partialValue }
            if let free = try? work.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, free > 0, total < 0 || total > free - 1 << 30 {
                throw Converter.Failure(message: "Unpacked, \(input.lastPathComponent) needs \(ByteCountFormatter.string(fromByteCount: max(total, 0), countStyle: .file)). There isn't enough room")
            }
        }
        switch input.pathExtension.lowercased() {
        case "gz" where single, "bz2" where single:
            // Unpacked in place: reading the output as text would damage anything that isn't text.
            let copy = work.appendingPathComponent(name + "." + input.pathExtension.lowercased())
            try FileManager.default.copyItem(at: input, to: copy)
            try DataDocs.run(input.pathExtension.lowercased() == "gz" ? "/usr/bin/gunzip" : "/usr/bin/bunzip2", ["-f", "--", copy.path])
        case "xz" where single: try unpackXZ(input, to: work.appendingPathComponent(name))
        case "zip": try DataDocs.run("/usr/bin/ditto", ["-x", "-k", input.path, work.path])      // knows what Finder puts into a zip
        default: try tar(["-xf", input.path, "-C", work.path])
        }
        // What came from the internet stays marked, so macOS still checks the programs in it.
        let mark = "com.apple.quarantine", length = getxattr(input.path, mark, nil, 0, 0, 0)
        if length > 0 {
            var value = [UInt8](repeating: 0, count: length)
            if getxattr(input.path, mark, &value, length, 0, 0) == length {
                let all = FileManager.default.enumerator(at: work, includingPropertiesForKeys: nil)
                while let u = all?.nextObject() as? URL { _ = setxattr(u.path, mark, value, length, 0, XATTR_NOFOLLOW) }
            }
        }
        try FileManager.default.moveItem(at: work, to: dir)
        return dir
    }

    private static func unpackXZ(_ input: URL, to out: URL) throws {
        let bad = Converter.Failure(message: "\(input.lastPathComponent) is damaged, or not what its name says")
        let source = try FileHandle(forReadingFrom: input)
        defer { try? source.close() }
        FileManager.default.createFile(atPath: out.path, contents: nil)
        let target = try FileHandle(forWritingTo: out)
        defer { try? target.close() }
        let filter = try InputFilter(.decompress, using: .lzma) { (n: Int) -> Data? in try source.read(upToCount: n) }
        var any = false
        do { while let part = try filter.readData(ofLength: 1 << 20), !part.isEmpty { try target.write(contentsOf: part); any = true } } catch { throw bad }
        guard any else { throw bad }
    }

    /// Packs files and folders. They stand at the top of the archive, whatever folder they come from.
    static func pack(_ urls: [URL], as target: String, to out: URL) throws {
        guard let parent = urls.first?.deletingLastPathComponent() else { return }
        let work = try DataDocs.tempDir()
        defer { try? FileManager.default.removeItem(at: work) }
        let made = work.appendingPathComponent("out")
        let kind = ["zip": ["--format", "zip"], "7z": ["--format", "7zip"], "tgz": ["-z"], "txz": ["-J"], "tar": []][target]
        guard let kind else { throw Converter.Failure(message: "Can't make \(target.uppercased()) archives") }
        // "./" so that a name can't be taken for an option.
        try tar(["-c"] + kind + ["-f", made.path, "-C", parent.path] + urls.map { "./" + $0.lastPathComponent })
        try FileManager.default.moveItem(at: made, to: out)
    }

    static func convert(_ input: URL, _ target: String) throws -> URL {
        if target == "extract" { return try extract(input) }
        let folder = input.hasDirectoryPath, out = Converter.outputURL(for: input, ext: target)
        if folder { try pack([input], as: target, to: out); return out }
        let copy = try DataDocs.tempDir().appendingPathComponent(input.lastPathComponent)
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        try FileManager.default.createSymbolicLink(at: copy, withDestinationURL: input)
        let unpacked = try Converter.$original.withValue(nil) { try extract(copy) }
        let items = try FileManager.default.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)
        guard !items.isEmpty else { throw Converter.Failure(message: "\(input.lastPathComponent) is empty") }
        try pack(items, as: target, to: out)
        return out
    }

    // MARK: Comics

    /// The pages in reading order: 2 before 10.
    static func pages(in folder: URL) -> [URL] {
        let kinds: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "avif", "heic", "bmp", "tif", "tiff", "jxl"]
        let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])?.compactMap { $0 as? URL } ?? []
        // A link in a comic could name any picture on this Mac.
        return all.filter { kinds.contains($0.pathExtension.lowercased()) && !$0.path.contains("__MACOSX") && (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    static func convertComic(_ input: URL, _ target: String) throws -> URL {
        if target == "extract" { return try extract(input) }
        let work = try DataDocs.tempDir()
        defer { try? FileManager.default.removeItem(at: work) }
        let copy = work.appendingPathComponent("comic." + input.pathExtension)
        try FileManager.default.createSymbolicLink(at: copy, withDestinationURL: input)
        let folder = try Converter.$original.withValue(nil) { try extract(copy) }, pages = pages(in: folder), out = Converter.outputURL(for: input, ext: target)
        guard !pages.isEmpty else { throw Converter.Failure(message: "\(input.lastPathComponent) has no pictures in it") }
        if target == "cbz" {
            let flat = work.appendingPathComponent("pages")
            try FileManager.default.createDirectory(at: flat, withIntermediateDirectories: true)
            for (i, p) in pages.enumerated() { try FileManager.default.moveItem(at: p, to: flat.appendingPathComponent(String(format: "%04d.", i + 1) + p.pathExtension.lowercased())) }
            try pack(try FileManager.default.contentsOfDirectory(at: flat, includingPropertiesForKeys: nil).sorted { $0.path < $1.path }, as: "zip", to: out)
            return out
        }
        let doc = PDFDocument()
        for (i, p) in pages.enumerated() {
            Converter.progress?(Double(i) / Double(pages.count))
            autoreleasepool { if let page = NSImage(contentsOf: p).flatMap(PDFPage.init(image:)) { doc.insert(page, at: doc.pageCount) } }
        }
        guard doc.pageCount > 0, doc.write(to: out) else { throw Converter.Failure(message: "Couldn't write the PDF") }
        return out
    }
}
