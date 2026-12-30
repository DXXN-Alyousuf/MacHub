import AppKit
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import MacHub

/// Files that are broken, or made to do harm. Each must end in a result or in a message: never in a crash, a hang, or a file in the wrong place.
@Suite(.serialized) struct AttackTests {
    private func folder() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appending(path: "machub-attack-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// The same numbers every time, so that a failure can be repeated.
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }

    /// Cut short, with flipped bytes, and with a part of another place in it.
    private func damaged(_ data: Data, _ dice: inout Dice) -> [Data] {
        guard data.count > 8 else { return [Data()] }
        var out = [Data(), data.prefix(4), data.prefix(data.count / 2), data.prefix(data.count - 3)].map { Data($0) }
        for flips in [1, 8, 60] {
            var d = data
            for _ in 0..<flips { d[Int.random(in: 0..<d.count, using: &dice)] = UInt8.random(in: 0...255, using: &dice) }
            out.append(d)
        }
        var d = data
        let at = Int.random(in: 0..<data.count / 2, using: &dice), n = min(data.count / 4, 200)
        d.replaceSubrange(at..<at + n, with: data[(data.count - n)...])
        out.append(d)
        return out
    }

    @Test func damagedFilesEndInAMessage() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        var files: [URL] = []
        let png = try Converter.write(Sample.picture(), type: .png, to: dir.appending(path: "p.png")), wav = dir.appending(path: "s.wav"), stl = dir.appending(path: "m.stl"), pdf = dir.appending(path: "d.pdf")
        try Sample.wav(wav); try Sample.stl(stl); try Sample.pdf(pdf)
        let md = dir.appending(path: "t.md"), csv = dir.appending(path: "t.csv"), json = dir.appending(path: "t.json"), srt = dir.appending(path: "t.srt"), svg = dir.appending(path: "t.svg")
        try "# Title\n\n- a\n- b\n\n| a | b |\n|---|---|\n| 1 | 2 |\n".write(to: md, atomically: true, encoding: .utf8)
        try "a,b\n1,\"x\ny\"\n".write(to: csv, atomically: true, encoding: .utf8)
        try "[{\"a\": 1, \"b\": [true, null, \"x\"]}, {\"a\": 2.5}]".write(to: json, atomically: true, encoding: .utf8)
        try "1\n00:00:01,000 --> 00:00:02,000\nHello\n\n2\n00:00:03,000 --> 00:00:04,500\nBye\n".write(to: srt, atomically: true, encoding: .utf8)
        try "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\" height=\"20\"><path d=\"M0 0L20 20\"/></svg>".write(to: svg, atomically: true, encoding: .utf8)
        let ttf = dir.appending(path: "f.ttf")
        try FileManager.default.copyItem(at: URL(filePath: "/System/Library/Fonts/Supplemental/Andale Mono.ttf"), to: ttf)
        files += [png, wav, stl, pdf, md, csv, json, srt, svg, ttf]
        let more: [(URL, [String])] = [(png, ["jpeg", "gif", "tiff", "bmp", "heic", "webp", "psd", "ico", "qoi"]), (wav, ["mp3", "m4a", "flac", "ogg"]), (stl, ["obj", "3mf", "glb", "ply", "usdz"]), (ttf, ["woff"]),
                                       (md, ["html", "rtf", "docx", "odt", "epub", "fb2"]), (csv, ["xlsx", "ods"]), (json, ["yaml", "toml", "plist", "xml"])]
        for (file, targets) in more { for t in targets where Converter.targets(for: file).contains(t) { files += (try? Converter.convert(file, to: t)) ?? [] } }
        #expect(files.count > 30)

        var dice = Dice(state: 42)
        let work = dir.appending(path: "work"), spot = dir.appending(path: "bad")
        for file in files where !file.hasDirectoryPath {
            let data = try Data(contentsOf: file), ext = file.pathExtension
            for (i, bad) in damaged(data, &dice).enumerated() {
                try? FileManager.default.removeItem(at: spot)
                try? FileManager.default.removeItem(at: work)
                try FileManager.default.createDirectory(at: spot, withIntermediateDirectories: true)
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                let url = spot.appending(path: "bad.\(ext)"), started = Date()
                try bad.write(to: url)
                for target in Converter.targets(for: url).prefix(4) { _ = try? Converter.convert(url, to: target) }
                _ = try? FilePreview.make(url, work: work)
                _ = FilePreview.facts(url)
                switch Converter.kind(of: url) {
                case .image: _ = try? PhotoEditor.load(url)
                case .spreadsheet: _ = try? TableEditor.load(url)
                case .audio, .video: _ = try? MediaEditor.load(url, isVideo: false, work: work)
                case .pdf: if let doc = PDFDocument(url: url), doc.pageCount > 0, !doc.isLocked { _ = try? BlackOut.finished(doc, clean: true) }
                default: _ = try? TextFileEditor.load(url, kind: Converter.kind(of: url))
                }
                #expect(Date().timeIntervalSince(started) < 60, "\(ext) \(i) took too long")
                #expect(try Data(contentsOf: url) == bad, "\(ext) \(i): the file itself was changed")
            }
        }
    }

    /// The colour table has no end, and there the reader of macOS goes round for ever. On the main thread, that froze everything.
    @Test func aTextWithoutAnEndIsStopped() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "endless.rtf"), started = Date()
        try #"{\rtf1\ansi{\fonttbl\f0\fswiss Helvetica;}{\colortbl;\red255\green255\blue255;}{\*\expandedcolortbl;"#.write(to: file, atomically: true, encoding: .utf8)
        _ = try? Converter.convert(file, to: "txt")
        _ = try? TextFileEditor.load(file, kind: .richText)
        #expect(Date().timeIntervalSince(started) < 60)
        // A good one still gets through, whatever its name looks like.
        let good = dir.appending(path: "-convert.rtf")
        try #"{\rtf1\ansi Hello}"#.write(to: good, atomically: true, encoding: .utf8)
        #expect(try String(contentsOf: try Converter.convert(good, to: "txt")[0], encoding: .utf8).contains("Hello"))
    }

    /// One line of a million letters: every word must be in the PDF, on as many pages as the same words take in short lines.
    @Test func aVeryLongLineFillsManyPages() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "long.txt"), started = Date()
        try (0..<100_000).map { "w\($0)" }.joined(separator: " ").write(to: file, atomically: true, encoding: .utf8)
        let made = try Converter.convert(file, to: "pdf")[0]
        #expect(Date().timeIntervalSince(started) < 90)
        let doc = try #require(PDFDocument(url: made)), text = (0..<doc.pageCount).compactMap { doc.page(at: $0)?.string }.joined(separator: "\n")
        let found = text.split { $0.isWhitespace }.map(String.init)
        #expect(found == (0..<100_000).map { "w\($0)" }, "\(found.count) words on \(doc.pageCount) pages")
        #expect((140...300).contains(doc.pageCount), "\(doc.pageCount)")
    }

    /// Two million letters without a line break. The newer text engine of macOS 26 held up the main thread for a minute with them.
    @MainActor @Test func aVeryLongLineDoesNotStopTheEditor() throws {
        let editor = TextFileEditor(.plain(String(repeating: "{\"name\":\"value\",\"list\":[1,2,3]},", count: 60_000), TextStyle()), ext: "json")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let started = Date(), scroll = try #require(editor.textView.enclosingScrollView)
        window.contentView = scroll
        for _ in 0..<2 {
            window.layoutIfNeeded()
            if let picture = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds) { scroll.cacheDisplay(in: scroll.bounds, to: picture) }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 2))
            editor.textView.scrollToEndOfDocument(nil)
        }
        #expect(Date().timeIntervalSince(started) < 25)
        editor.close()
    }

    /// "Stop" also ends a tool that Mac Hub has started.
    @Test func stoppingEndsTheTool() async throws {
        let started = Date(), job = Task { try await OwnThread.run { _ = try DataDocs.run("/bin/sleep", ["60"]) } }
        try await Task.sleep(for: .seconds(1))
        job.cancel()
        await #expect(throws: CancellationError.self) { try await job.value }
        #expect(Date().timeIntervalSince(started) < 20)
    }

    /// Runs /usr/bin/python3, which knows how to write a hostile archive.
    private func python(_ code: String, in dir: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-c", code]
        p.currentDirectoryURL = dir
        try p.run()
        p.waitUntilExit()
        try #require(p.terminationStatus == 0)
    }

    @Test func archivesCannotWriteOutsideTheirFolder() throws {
        let root = try folder(); defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appending(path: "a/b/c")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try python("""
        import zipfile, tarfile, io
        names = ["../out1.txt", "../../out2.txt", "x/../../../out3.txt", "/tmp/machub-attack-out4.txt", "ok.txt"]
        with zipfile.ZipFile("slip.zip", "w") as z:
            for n in names: z.writestr(n, "evil")
        with tarfile.open("slip.tar", "w") as t:
            for n in names:
                i = tarfile.TarInfo(n); i.size = 4; t.addfile(i, io.BytesIO(b"evil"))
        def link(t, name, to):
            i = tarfile.TarInfo(name); i.type = tarfile.SYMTYPE; i.linkname = to; t.addfile(i)
        with tarfile.open("link.tar", "w") as t:
            link(t, "door", "../../..")
            i = tarfile.TarInfo("door/out5.txt"); i.size = 4; t.addfile(i, io.BytesIO(b"evil"))
        with zipfile.ZipFile("link.zip", "w") as z:
            i = zipfile.ZipInfo("door"); i.create_system = 3; i.external_attr = 0o120777 << 16; z.writestr(i, "../../..")
            z.writestr("door/out6.txt", "evil")
        with zipfile.ZipFile("pages.cbz", "w") as z:
            i = zipfile.ZipInfo("1.png"); i.create_system = 3; i.external_attr = 0o120777 << 16; z.writestr(i, "/System/Library/CoreServices/DefaultDesktop.heic")
        """, in: dir)
        for name in ["slip.zip", "slip.tar", "link.tar", "link.zip"] {
            let file = dir.appending(path: name)
            for target in ["extract", "tgz"] { _ = try? Converter.convert(file, to: target) }
            _ = try? Archives.list(file)
        }
        #expect(throws: (any Error).self) { try Converter.convert(dir.appending(path: "pages.cbz"), to: "pdf") }
        var found: [String] = []
        let all = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let u = all?.nextObject() as? URL { if u.lastPathComponent.hasPrefix("out"), !u.path.contains("(converted)") { found.append(u.path) } }
        #expect(found.isEmpty, "\(found)")
        #expect(!FileManager.default.fileExists(atPath: "/tmp/machub-attack-out4.txt"))
    }

    @Test func sizesThatCannotBeTrue() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        // A picture of 60,000 × 60,000 in a few bytes.
        try python("""
        import struct, zlib
        def part(k, d): return struct.pack(">I", len(d)) + k + d + struct.pack(">I", zlib.crc32(k + d))
        def png(w, h): return b"\\x89PNG\\r\\n\\x1a\\n" + part(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + part(b"IDAT", zlib.compress(b"\\0" * 1000)) + part(b"IEND", b"")
        open("big.png", "wb").write(png(60000, 60000)); open("wide.png", "wb").write(png(2000000000, 1)); open("none.png", "wb").write(png(0, 0))
        page = "<< /Type /Page /Parent 2 0 R /MediaBox [%s] >>"
        def pdf(box):
            objs = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>", page % box]
            out = b"%PDF-1.4\\n"; at = []
            for i, o in enumerate(objs): at.append(len(out)); out += ("%d 0 obj\\n%s\\nendobj\\n" % (i + 1, o)).encode()
            x = len(out); out += ("xref\\n0 4\\n0000000000 65535 f \\n" + "".join("%010d 00000 n \\n" % a for a in at) + "trailer << /Size 4 /Root 1 0 R >>\\nstartxref\\n%d\\n%%%%EOF" % x).encode()
            return out
        for n, b in [("huge", "0 0 9000000 9000000"), ("thin", "0 0 9000000 1"), ("zero", "0 0 0 0"), ("minus", "100 100 -500 -900"), ("odd", "0 0 1e30 1e30")]: open(n + ".pdf", "wb").write(pdf(b))
        open("deep.json", "w").write("[" * 200000 + "]" * 200000)
        open("deep.yaml", "w").write("".join(" " * i + "a:\\n" for i in range(3000)))
        open("deep.xml", "w").write("<a>" * 60000 + "</a>" * 60000)
        open("deep.md", "w").write("> " * 5000 + "x\\n" + "*" * 20000 + "\\n" + "[" * 20000)
        open("deep.toml", "w").write("a = " + "[" * 100000 + "]" * 100000)
        open("one.csv", "w").write("," * 300000 + "\\n" + "\\"" * 100001)
        import zipfile
        def book(name, sheets, sheet, tail=""):
            with zipfile.ZipFile(name, "w", zipfile.ZIP_DEFLATED) as z:
                z.writestr("[Content_Types].xml", "<Types/>")
                z.writestr("xl/workbook.xml", "<workbook><sheets>" + "".join('<sheet name="S%d" sheetId="%d" r:id="r"/>' % (i, i + 1) for i in range(sheets)) + "</sheets></workbook>")
                z.writestr("xl/_rels/workbook.xml.rels", '<Relationships><Relationship Id="r" Target="worksheets/s.xml"/></Relationships>')
                z.writestr("xl/worksheets/s.xml", "<worksheet><sheetData>" + sheet + "</sheetData>" + tail + "</worksheet>")
        far = "".join('<row r="%d"><c r="XFD%d"><v>1</v></c></row>' % (r, r) for r in range(1, 1048576, 4000)) + '<row r="1048576"><c r="XFD1048576"><v>1</v></c></row>'
        book("far.xlsx", 1, far); book("many.xlsx", 5000, '<row r="1"><c r="A1"><v>1</v></c></row>' * 2000)
        with zipfile.ZipFile("wide.ods", "w") as z:
            z.writestr("mimetype", "application/vnd.oasis.opendocument.spreadsheet")
            z.writestr("content.xml", '<office:document-content><office:body><office:spreadsheet><table:table table:name="A">' + '<table:table-row table:number-rows-repeated="1000000"><table:table-cell table:number-columns-repeated="16000" office:value-type="string"><text:p>x</text:p></table:table-cell></table:table-row>' * 9 + '</table:table></office:spreadsheet></office:body></office:document-content>')
        open("lines.txt", "w").write("x" * 3000000)
        open("laughs.svg", "w").write('<!DOCTYPE svg [<!ENTITY a "aaaaaaaaaa">' + "".join('<!ENTITY %s "%s">' % (chr(98 + i), ("&" + chr(97 + i) + ";") * 10) for i in range(9)) + ']><svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><text>&j;</text></svg>')
        open("read.svg", "w").write('<!DOCTYPE svg [<!ENTITY x SYSTEM "file:///etc/passwd">]><svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><text>&x;</text><image href="file:///etc/passwd" width="5" height="5"/></svg>')
        """, in: dir)
        let work = dir.appending(path: "work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try PhotoEditor.load(dir.appending(path: "big.png")) }
        for file in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) where !file.hasDirectoryPath {
            let started = Date()
            for target in Converter.targets(for: file).prefix(5) {
                for made in (try? Converter.convert(file, to: target)) ?? [] {
                    let size = (try? made.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                    #expect(size < 400_000_000, "\(file.lastPathComponent) → \(target): \(size)")
                    if file.lastPathComponent == "read.svg", let text = try? String(contentsOf: made, encoding: .utf8) { #expect(!text.contains("root:")) }
                }
            }
            _ = try? FilePreview.make(file, work: work)
            _ = FilePreview.facts(file)
            #expect(Date().timeIntervalSince(started) < 120, "\(file.lastPathComponent) took \(Date().timeIntervalSince(started)) s")
        }
    }

    @Test func oddNamesAreOnlyNames() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let png = try Data(contentsOf: try Converter.write(Sample.picture(), type: .png, to: dir.appending(path: "sample.png")))
        let names = ["-rf.png", "-i.png", "a\nb.png", "$(touch HACKED).png", "'; touch HACKED; '.png", "\"quoted\".png", "%s%n%d.png", "file:x.png", "é e\u{301} 👩‍👩‍👧.png", ".hidden.png", "no ending", "two..dots.png", " space .png",
                     String(repeating: "n", count: 250) + ".png", String(repeating: "ü", count: 120) + ".png"]
        for name in names {
            let file = dir.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: file)
            try png.write(to: file)
            for target in ["jpeg", "webp", "pdf"] where Converter.targets(for: file).contains(target) {
                do {
                    let out = try Converter.convert(file, to: target)[0]
                    #expect(out.deletingLastPathComponent().path == dir.path && out.lastPathComponent.contains("(converted)"), "\(name) → \(out.lastPathComponent)")
                } catch { Issue.record("\(name) → \(target): \(error.localizedDescription)") }
            }
            let kept = try SafeSave.replace(file, backup: true) { try Data("x".utf8).write(to: $0) }
            if let kept { try? FileManager.default.removeItem(at: kept) }
            #expect(try Data(contentsOf: file) == Data("x".utf8), "\(name)")
        }
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "HACKED").path) && !FileManager.default.fileExists(atPath: "HACKED"))
        // Sound goes through a command line, too.
        let wav = dir.appending(path: "-y; touch HACKED.wav")
        try Sample.wav(wav)
        #expect(try FFmpeg.info(try Converter.convert(wav, to: "ogg")[0]).audio == "vorbis")
    }

    /// FFmpeg runs in a sandbox: a playlist must not make it read another file or open a connection.
    @Test func aPlaylistReadsNothingElse() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let secret = dir.appending(path: "secret.wav")
        try Sample.wav(secret)
        for (name, text) in [("a.mkv", "ffconcat version 1.0\nfile '\(secret.path)'\n"), ("b.avi", "#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:2,\nfile://\(secret.path)\n#EXT-X-ENDLIST\n"),
                             ("c.mkv", "#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:2,\nhttp://127.0.0.1:9/x.ts\n#EXT-X-ENDLIST\n")] {
            let file = dir.appending(path: name)
            try text.write(to: file, atomically: true, encoding: .utf8)
            #expect(throws: (any Error).self, "\(name)") { try Converter.convert(file, to: "mp4") }
            #expect(throws: (any Error).self, "\(name)") { try Media.playable(file, in: dir) }
        }
    }

    @Test func filesThatCannotBeRead() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let work = dir.appending(path: "work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        for ext in ["png", "pdf", "txt", "csv", "xlsx", "mp4", "mkv", "zip", "epub", "stl", "json", "ttf", ""] {
            let file = dir.appending(path: "locked" + (ext.isEmpty ? "" : "." + ext)), gone = dir.appending(path: "gone.\(ext)")
            try Data("x".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
            for url in [file, gone] {
                for target in Converter.targets(for: url){ #expect(throws: (any Error).self, "\(url.lastPathComponent) → \(target)") { try Converter.convert(url, to: target) } }
                _ = try? FilePreview.make(url, work: work)
                _ = FilePreview.facts(url)
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("(converted)") }.isEmpty)      // nothing half made is left behind
    }
}
