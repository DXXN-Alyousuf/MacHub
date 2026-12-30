import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import MacHub

/// Real files of every kind, made here, so that nothing has to be stored with the tests.
enum Sample {
    static func picture(_ w: Int = 120, _ h: Int = 80, shift: Int = 0) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)); ctx.fill(CGRect(x: shift, y: 0, width: w / 2, height: h / 2))
        return ctx.makeImage()!
    }

    static func gif(_ url: URL, frames: Int = 12) throws {
        let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames, nil)!
        for i in 0..<frames { CGImageDestinationAddImage(d, picture(160, 120, shift: i * 4), [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary) }
        #expect(CGImageDestinationFinalize(d))
    }

    /// Two seconds of a tone.
    static func wav(_ url: URL) throws {
        let n = 88_200
        func le(_ v: Int, _ size: Int) -> Data { Data((0..<size).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) }) }
        var d = Data("RIFF".utf8) + le(36 + n * 2, 4) + Data("WAVEfmt ".utf8)
        d += le(16, 4); d += le(1, 2); d += le(1, 2); d += le(44_100, 4); d += le(88_200, 4); d += le(2, 2); d += le(16, 2)
        d += Data("data".utf8); d += le(n * 2, 4)
        for i in 0..<n { d += le(Int(9000 * sin(Double(i) * 440 * 2 * .pi / 44_100)), 2) }
        try d.write(to: url)
    }

    static func stl(_ url: URL) throws {
        let p: [SIMD3<Float>] = [SIMD3(0, 0, 0), SIMD3(10, 0, 0), SIMD3(0, 10, 0), SIMD3(0, 0, 10)]
        try Mesh(points: p, triangles: [SIMD3(0, 2, 1), SIMD3(0, 1, 3), SIMD3(0, 3, 2), SIMD3(1, 2, 3)]).data(as: "stl").write(to: url)
    }

    static func pdf(_ url: URL, rotated: Int = 0) throws {
        try Converter.onMain {
            try TextDocs.pdf(NSAttributedString(string: "Hello page\n", attributes: [.font: NSFont.systemFont(ofSize: 40)]), to: url)
            if rotated != 0, let doc = PDFDocument(url: url) { doc.page(at: 0)?.rotation = rotated; doc.write(to: url) }
        }
    }
}

private func folder() throws -> URL {
    let u = FileManager.default.temporaryDirectory.appending(path: "machub-formats-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

/// Converts a file into everything the app offers for it. Every result must be there, and be a file the app can read again.
private func everyTarget(_ file: URL, skip: Set<String> = [], again: (URL, String) throws -> Void = { _, _ in }) throws {
    for target in Converter.targets(for: file) where !skip.contains(target) {
        do {
            let outs = try Converter.convert(file, to: target)
            #expect(!outs.isEmpty, "\(file.pathExtension) → \(target)")
            for out in outs {
                #expect(FileManager.default.fileExists(atPath: out.path), "\(file.pathExtension) → \(target)")
                #expect(out.lastPathComponent.contains("(converted)") && out.deletingLastPathComponent().standardizedFileURL == file.deletingLastPathComponent().standardizedFileURL, "\(out.path)")
                try again(out, target)
            }
        } catch { Issue.record("\(file.pathExtension) → \(target): \(error.localizedDescription)") }
    }
}

@Suite struct FormatTests {
    @Test func pictures() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = try Converter.write(Sample.picture(), type: .png, to: dir.appending(path: "a photo & more.png"))
        #expect(Converter.targets(for: png).contains("webp"))
        try everyTarget(png, skip: ["txt"]) { out, target in
            guard !["pdf", "svg"].contains(target) else { return }
            // And back again.
            let back = try Converter.convert(out, to: target == "tiff" ? "jpeg" : "tiff")[0]
            let cg = try ImageTools.picture(back)
            if !["ico", "icns"].contains(target) { #expect(cg.width == 120 && cg.height == 80, "\(target)") }
        }
        let svg = dir.appending(path: "s.svg")
        try "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\" height=\"20\"><rect width=\"20\" height=\"20\" fill=\"red\"/></svg>".write(to: svg, atomically: true, encoding: .utf8)
        try everyTarget(svg)
    }

    @Test func sound() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let wav = dir.appending(path: "tone.wav")
        try Sample.wav(wav)
        #expect(Converter.targets(for: wav).first == "mp3")
        try everyTarget(wav) { out, target in
            let info = try FFmpeg.info(out)
            #expect(info.audio != nil && abs((info.seconds ?? 2) - 2) < 0.4, "\(target): \(info)")
            if ["ogg", "opus", "wma", "mp3"].contains(target) {
                try everyTarget(out)      // what macOS can't read goes through FFmpeg
            }
        }
    }

    @Test func videos() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let gif = dir.appending(path: "clip.gif")
        try Sample.gif(gif)
        #expect(Converter.targets(for: gif).prefix(2) == ["mp4", "webm"])
        let silent = try Converter.convert(gif, to: "mp4")[0], wav = dir.appending(path: "t.wav"), mp4 = dir.appending(path: "Movie.mp4")
        try Sample.wav(wav)
        // Give it sound with the same tool.
        let work = dir.appending(path: "joined.mkv")
        _ = try FFmpeg.make(wav, out: work, seconds: nil, tries: [["-c:a", "aac"]])
        #expect(try FFmpeg.info(silent).video == "h264")
        try join(silent, wav, to: mp4)
        try everyTarget(mp4) { out, target in
            let info = try FFmpeg.info(out)
            if Converter.kind(of: out) == .video { #expect(info.video != nil && info.size.width >= 100, "\(target): \(info)") }
        }
        // From formats that macOS can't open.
        for target in ["mkv", "webm", "avi", "wmv"] {
            let made = try Converter.convert(mp4, to: target)[0]
            for t in ["mp4", "mov", "mp3", "png", "gif", "m4a", "wav"] {
                do { _ = try Converter.convert(made, to: t) } catch { Issue.record("\(target) → \(t): \(error.localizedDescription)") }
            }
        }
    }

    private func join(_ video: URL, _ audio: URL, to out: URL) throws {
        let mix = AVMutableComposition(), v = AVURLAsset(url: video), a = AVURLAsset(url: audio), range = CMTimeRange(start: .zero, duration: CMTime(seconds: 1, preferredTimescale: 600))
        try mix.addMutableTrack(withMediaType: .video, preferredTrackID: 1)!.insertTimeRange(range, of: v.tracks(withMediaType: .video)[0], at: .zero)
        try mix.addMutableTrack(withMediaType: .audio, preferredTrackID: 2)!.insertTimeRange(range, of: a.tracks(withMediaType: .audio)[0], at: .zero)
        let export = AVAssetExportSession(asset: mix, presetName: AVAssetExportPresetHighestQuality)!, done = DispatchSemaphore(value: 0)
        export.outputURL = out; export.outputFileType = .mp4
        export.exportAsynchronously { done.signal() }
        done.wait()
        #expect(export.status == .completed, "\(String(describing: export.error))")
    }

    @Test func documents() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let md = dir.appending(path: "Notes.md")
        try "# Title & more\n\nSome **bold** text.\n\n- one\n- two\n\n## Second\n\n| a | b |\n|---|---|\n| 1 | 2 |\n".write(to: md, atomically: true, encoding: .utf8)
        try everyTarget(md) { out, target in
            guard target != "pdf" else { return #expect(PDFDocument(url: out)?.string?.contains("bold") == true) }
            let text = try Converter.onMain { try TextDocs.load(out).string }
            #expect(text.contains("Title & more") && text.contains("bold") && text.contains("two"), "\(target): \(text.prefix(200))")
            if ["docx", "epub", "html"].contains(target) { try everyTarget(out, skip: ["png"]) }
        }
        let txt = dir.appending(path: "old.txt")
        try "Grüße, Köln".data(using: .windowsCP1252)!.write(to: txt)      // not UTF-8
        #expect(try String(contentsOf: try Converter.convert(txt, to: "html")[0], encoding: .utf8).contains("Köln"))
        let pdf = dir.appending(path: "Page.pdf")
        try Sample.pdf(pdf)
        try everyTarget(pdf)
    }

    @Test func turnedPagesKeepTheirShape() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        for turn in [0, 90] {
            let pdf = dir.appending(path: "turn\(turn).pdf")
            try Sample.pdf(pdf, rotated: turn)
            let cg = try ImageTools.picture(try Converter.convert(pdf, to: "png")[0])
            #expect(turn == 0 ? cg.width == 1224 && cg.height == 1584 : cg.width == 1584 && cg.height == 1224)
            #expect(darkest(cg) < 60, "the words are on the picture, turned by \(turn)")
        }
    }

    private func darkest(_ cg: CGImage) -> Int {
        var px = [UInt8](repeating: 255, count: 400 * 400)
        let ctx = CGContext(data: &px, width: 400, height: 400, bitsPerComponent: 8, bytesPerRow: 400, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 400, height: 400))
        return Int(px.min() ?? 255)
    }

    @Test func sheets() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let csv = dir.appending(path: "list.csv")
        try "Name,Phone,Price\n\"Doe, Jane\",0044123,1.5\nBob,\"two\nlines\",TRUE\n".write(to: csv, atomically: true, encoding: .utf8)
        let rows = try Workbook.read(csv).sheets[0].rows
        #expect(rows[1] == ["Doe, Jane", "0044123", "1.5"])
        try everyTarget(csv) { out, target in
            if ["xlsx", "ods", "tsv"].contains(target) {
                let back = try Workbook.read(out).sheets[0].rows
                #expect(back == rows, "\(target)")
            }
            if target == "xlsx" { try everyTarget(out, skip: ["png"]) }
        }
    }

    /// Change one row of a CSV: every other row stays as it is, byte for byte.
    @Test func aCSVKeepsItsWay() {
        for text in ["a,b\n1,2\n", "a,b\r\n1,2", "\"a\",\"b\"\n\"1\",\"2\"\n", "size,8\" pipe\n1,\"x \"\"y\"\"\"\n", "a;b\r\n1,5;2\r\n\r\nx;\r\n", "\"a\"b,c\n", " \"a\",b\n", "a,\"open\nb,c\n", "", "\n", "a\rb\r", "ü,\u{1F469}\u{200D}\u{1F467}\n"] {
            let file = CSVFile(text, ext: "csv")
            #expect(Array(file.text(file.rows).utf8) == Array(text.utf8), "\(text.debugDescription)")
        }
        let file = CSVFile("name,\"size\"\r\nPipe,8\"\r\n\"x\",  2\r\nlast,1", ext: "csv")
        #expect(file.rows == [["name", "size"], ["Pipe", "8\""], ["x", "  2"], ["last", "1"]])
        var rows = file.rows
        rows[3][1] = "2"
        #expect(file.text(rows) == "name,\"size\"\r\nPipe,8\"\r\n\"x\",  2\r\nlast,2")
        // Where all the words are in quotes, new ones are too: "007" has to stay a word.
        let quoted = CSVFile("\"id\",\"n\"\n\"001\",\"a\"\n", ext: "csv")
        #expect(quoted.text(quoted.rows + [["007", "b"]]) == "\"id\",\"n\"\n\"001\",\"a\"\n\"007\",\"b\"\n")
    }

    /// What people type into a cell, in their own way of writing numbers and dates.
    @Test func typedNumbersReachExcelAsNumbers() {
        let german = Locale(identifier: "de_DE"), english = Locale(identifier: "en_US")
        #expect(Workbook.typed("1,5", date: false, locale: german) == "1.5" && Workbook.typed("1.234,5", date: false, locale: german) == "1234.5")
        #expect(Workbook.typed("1,234.5", date: false, locale: english) == "1234.5" && Workbook.typed("20%", date: false, locale: english) == "0.2")
        #expect(Workbook.typed("1,5", date: false, locale: english) == "1,5" && Workbook.typed("007", date: false, locale: english) == "007")
        #expect(Workbook.typed("31.12.2025", date: true, locale: german) == "2025-12-31" && Workbook.typed("12/31/2025", date: true, locale: english) == "2025-12-31")
        #expect(Workbook.typed("soon", date: true, locale: english) == "soon")
    }

    /// Change two cells of a workbook: everything else in the file stays as it is, byte for byte.
    @Test func changedCellsOnly() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let xlsx = dir.appending(path: "a.xlsx"), out = dir.appending(path: "b.xlsx")
        let sheet = "<?xml version=\"1.0\"?><worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><dimension ref=\"A1:B2\"/><cols><col min=\"1\" max=\"1\" width=\"33\"/></cols><sheetData><row r=\"1\" spans=\"1:2\" ht=\"40\"><c r=\"A1\" s=\"3\" t=\"s\"><v>0</v></c><c r=\"B1\"><v>2</v></c></row><row r=\"3\"><c r=\"B3\"><f>SUM(B1:B2)</f><v>2</v></c></row></sheetData><pageMargins left=\"1\"/></worksheet>"
        var w = ZipWriter()
        for (name, text) in [("[Content_Types].xml", "<Types/>"), ("xl/workbook.xml", "<workbook xmlns:r=\"r\"><sheets><sheet name=\"One\" sheetId=\"1\" r:id=\"rId1\"/></sheets><extLst/></workbook>"),
                             ("xl/_rels/workbook.xml.rels", "<Relationships><Relationship Id=\"rId1\" Target=\"worksheets/sheet1.xml\"/></Relationships>"),
                             ("xl/sharedStrings.xml", "<sst><si><t>Head</t></si></sst>"), ("xl/worksheets/sheet1.xml", sheet), ("xl/media/x.bin", "keep me")] { w.add(name, text) }
        try w.finish().write(to: xlsx)
        let book = try Workbook.read(xlsx)
        #expect(book.sheets[0].rows == [["Head", "2"], ["", ""], ["", "2"]] && book.sheets[0].formulas[.init(row: 2, col: 1)] == "SUM(B1:B2)")
        try book.saveChanges([0: [.init(row: 0, col: 1): "7", .init(row: 1, col: 0): "a < b", .init(row: 4, col: 2): "007"]], of: Data(contentsOf: xlsx), to: out)
        let new = try #require(try ZipFile(out).text("xl/worksheets/sheet1.xml"))
        #expect(new == sheet.replacingOccurrences(of: "<dimension ref=\"A1:B2\"/>", with: "").replacingOccurrences(of: " spans=\"1:2\"", with: "")
            .replacingOccurrences(of: "<c r=\"B1\"><v>2</v></c>", with: "<c r=\"B1\"><v>7</v></c>")
            .replacingOccurrences(of: "<row r=\"3\">", with: "<row r=\"2\"><c r=\"A2\" t=\"inlineStr\"><is><t xml:space=\"preserve\">a &lt; b</t></is></c></row><row r=\"3\">")
            .replacingOccurrences(of: "</sheetData>", with: "<row r=\"5\"><c r=\"C5\" t=\"inlineStr\"><is><t xml:space=\"preserve\">007</t></is></c></row></sheetData>"))
        #expect(try ZipFile(out).text("xl/media/x.bin") == "keep me")
        #expect(try ZipFile(out).text("xl/workbook.xml")?.contains("</sheets><calcPr fullCalcOnLoad=\"1\"/><extLst/>") == true)
    }

    @Test func data() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let json = dir.appending(path: "d.json")
        try ##"{"name":"x: y","time":"12:30","n":1.5,"ok":true,"list":[{"a":1,"b":"two"},{"a":2,"b":"#no"}],"deep":{"e":"","l":[1,[2,3]]}}"##.write(to: json, atomically: true, encoding: .utf8)
        let value = try Structured.load(json) as! NSDictionary
        try everyTarget(json, skip: ["csv", "tsv", "xlsx", "ini"]) { out, target in
            guard ["yaml", "toml", "plist"].contains(target) else { return }
            let back = try Structured.load(out) as? NSDictionary
            #expect(back == value, "\(target)")
        }
        let list = dir.appending(path: "l.json")
        try #"[{"a":1,"b":"x"},{"a":2,"c":null}]"#.write(to: list, atomically: true, encoding: .utf8)
        try everyTarget(list, skip: ["toml", "ini"])
        let srt = dir.appending(path: "s.srt")
        try "1\r\n00:00:01,500 --> 00:00:04,000\r\n<i>Hi</i>\r\nthere\r\n".write(to: srt, atomically: true, encoding: .utf8)
        try everyTarget(srt) { out, target in
            guard Subtitles.extensions.contains(target) else { return }
            let back = try Subtitles(try TextFile.read(out), ext: target)
            #expect(back.cues.first?.start == 1500, "\(target)")
        }
    }

    @Test func models() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let stl = dir.appending(path: "part.stl")
        try Sample.stl(stl)
        try everyTarget(stl, skip: ["png"]) { out, target in
            if ["3mf", "glb", "obj", "ply", "usdz"].contains(target) {
                let back = try Converter.convert(out, to: "stl")[0], m = try Mesh.read(back)
                #expect(m.triangles.count == 4, "\(target): \(m.triangles.count)")
            }
        }
    }

    /// Every edge has one neighbour that runs the other way: a printer needs a surface without gaps.
    private func isClosed(_ m: Mesh) -> Bool {
        var open: [SIMD2<Int32>: Int] = [:]
        for t in m.triangles {
            for (a, b) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] where a != b { open[SIMD2(a, b), default: 0] += 1; open[SIMD2(b, a), default: 0] -= 1 }
        }
        return !m.triangles.isEmpty && open.values.allSatisfy { $0 == 0 }
    }

    /// Size, and how much it holds.
    private func measure(_ m: Mesh) -> (size: SIMD3<Float>, volume: Float) {
        var low = m.points[0], high = low, volume: Float = 0
        for p in m.points { low = pointwiseMin(low, p); high = pointwiseMax(high, p) }
        for t in m.triangles {
            let a = m.points[Int(t.x)], b = m.points[Int(t.y)], c = m.points[Int(t.z)]
            let x = a.x * (b.y * c.z - b.z * c.y), y = a.y * (b.z * c.x - b.x * c.z), z = a.z * (b.x * c.y - b.y * c.x)
            volume += (x + y + z) / 6
        }
        return (high - low, volume)
    }

    @Test func drawingsBecomeSolid() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        func solid(_ name: String, _ size: String, _ inside: String) throws -> Mesh {
            let svg = dir.appending(path: name + ".svg")
            try "<svg xmlns=\"http://www.w3.org/2000/svg\" \(size)>\(inside)</svg>".write(to: svg, atomically: true, encoding: .utf8)
            return try Mesh.read(try Converter.convert(svg, to: "stl")[0])
        }
        func near(_ a: Float, _ b: Float, _ off: Float = 0.1) -> Bool { abs(a - b) < off }

        // The size that the file says, and a hole that stays one.
        let frame = try solid("frame", "width=\"40mm\" height=\"20mm\" viewBox=\"0 0 40 20\"", "<path fill-rule=\"evenodd\" d=\"M0 0H20V20H0ZM5 5V15H15V5Z\"/>"), f = measure(frame)
        #expect(isClosed(frame) && near(f.size.x, 20) && near(f.size.y, 20) && near(f.size.z, 3) && near(f.volume, 900, 10), "\(f)")

        // No size: 100 mm. The white behind it is no part of it, and what is up stays up.
        let sign = try solid("sign", "viewBox=\"0 0 100 100\"", "<rect width=\"100\" height=\"100\" fill=\"#fff\"/><path d=\"M20 20H30V70H70V80H20Z\" fill=\"#06c\"/>"), s = measure(sign)
        #expect(isClosed(sign) && near(max(s.size.x, s.size.y), 100) && near(s.size.x * 1.2, s.size.y, 0.3) && near(s.volume, 8333, 60), "\(s)")
        #expect(sign.points.filter { $0.y > 90 }.allSatisfy { $0.x < 20 } && sign.points.contains { $0.y < 10 && $0.x > 80 })

        // Lines have a width, and shapes on top of each other are one.
        let lines = try solid("lines", "viewBox=\"0 0 24 24\"", "<g fill=\"none\" stroke=\"#000\" stroke-width=\"2\"><circle cx=\"12\" cy=\"12\" r=\"9\"/><path d=\"M3 12H21\"/></g>")
        #expect(isClosed(lines) && near(measure(lines).size.x, 100))

        #expect(throws: (any Error).self) { try solid("empty", "viewBox=\"0 0 9 9\"", "") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix("stl") }.count == 3)
    }

    /// Noise has every kind of corner, holes in holes and parts that touch.
    @Test func everySolidIsClosed() throws {
        var seed: UInt64 = 7
        func next(_ n: Int) -> Int { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int(seed >> 33) % n }
        for round in 0..<60 {
            let w = 1 + next(30), h = 1 + next(30), hard = round % 2 == 0
            let ink = (0..<w * h).map { _ in UInt8(hard ? next(2) * 255 : next(256)) }
            guard ink.contains(where: { $0 > 127 }), w * h > 20 else { continue }
            let made = try Solid.mesh(ink: ink, width: w, height: h, level: 127.5, thickness: 3) { 100 / max($0.x, $0.y) }, m = try #require(made)
            #expect(isClosed(m) && measure(m).volume > 0, "\(round): \(w) × \(h)")
        }
    }

    /// Nothing is overwritten, and an OBJ finds its colours.
    @Test func aSecondOneGetsAnotherName() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let stl = dir.appending(path: "part.stl")
        try Sample.stl(stl)
        let one = try Converter.convert(stl, to: "obj")[0], two = try Converter.convert(stl, to: "obj")[0]
        #expect(one.lastPathComponent == "part (converted).obj" && two.lastPathComponent == "part (converted) 2.obj" && one.deletingLastPathComponent().path == dir.path)
        for file in [one, two] {
            for line in try String(contentsOf: file, encoding: .utf8).split(whereSeparator: \.isNewline) where line.hasPrefix("mtllib ") {
                #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)).path), "\(line)")
            }
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names.allSatisfy { $0.hasPrefix("part") }, "\(names)")
    }

    @Test func archives() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let stuff = dir.appending(path: "My Stuff", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stuff.appending(path: "in side"), withIntermediateDirectories: true)
        try "hello".write(to: stuff.appending(path: "in side/-ü.txt"), atomically: true, encoding: .utf8)
        try everyTarget(stuff) { out, target in
            let inside = try Archives.list(out), open = try Converter.convert(out, to: "extract")[0], text = try String(contentsOf: open.appending(path: "My Stuff/in side/-ü.txt"), encoding: .utf8)
            #expect(inside.contains { $0.path.hasSuffix("txt") && $0.size == 5 } && text == "hello", "\(target)")
            _ = try Converter.convert(out, to: target == "zip" ? "7z" : "zip")
        }
        // Two pages, in the order people count.
        for i in [10, 2] { _ = try Converter.write(Sample.picture(i * 10, 50), type: .png, to: stuff.appending(path: "page \(i).png")) }
        let cbz = dir.appending(path: "c.cbz")
        try Archives.pack([stuff], as: "zip", to: cbz)
        let pdf = try #require(PDFDocument(url: try Converter.convert(cbz, to: "pdf")[0]))
        #expect(pdf.pageCount == 2 && pdf.page(at: 0)!.bounds(for: .mediaBox).width < pdf.page(at: 1)!.bounds(for: .mediaBox).width)
    }

    @Test func fonts() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let font = dir.appending(path: "f.ttf")
        try FileManager.default.copyItem(at: URL(filePath: "/System/Library/Fonts/Supplemental/Andale Mono.ttf"), to: font)
        let woff = try Converter.convert(font, to: "woff")[0], back = try Converter.convert(woff, to: "ttf")[0]
        for f in [woff, back] {
            let d = (CTFontManagerCreateFontDescriptorsFromURL(f as CFURL) as? [CTFontDescriptor])?.first
            #expect(d.map { CTFontCopyPostScriptName(CTFontCreateWithFontDescriptor($0, 12, nil)) as String } == "AndaleMono", "\(f.lastPathComponent)")
        }
        #expect(throws: (any Error).self) { try Converter.convert(font, to: "otf") }
    }

    /// A page may not call home when it is converted.
    @Test func pagesStayOffline() {
        let html = #"<link rel=stylesheet href="https://a.b/c.css"><img src='http://a.b/x.png'><img src="ok.png"><style>@import "https://x"; a{background:url(https://a.b/c)}</style><script>x</script><a href="https://keep.me">k</a>"#
        let clean = TextDocs.offline(html)
        #expect(!clean.contains("a.b") && !clean.contains("script") && !clean.contains("@import") && clean.contains("ok.png") && clean.contains("https://keep.me"))
    }

    @Test func typescriptIsNotAVideo() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ts = dir.appending(path: "a.ts")
        try "Go\nexport const G = 1\n".write(to: ts, atomically: true, encoding: .utf8)
        #expect(Converter.kind(of: ts) == .plainText)
        var d = Data()
        for _ in 0..<8 { d += [0x47] + Data(count: 187) }
        try d.write(to: ts)
        #expect(Converter.kind(of: ts) == .video)
    }
}
