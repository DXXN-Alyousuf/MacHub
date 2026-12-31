import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import MacHub

private func folder() throws -> URL {
    let u = FileManager.default.temporaryDirectory.appending(path: "machub-files-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

private func rgb(_ image: CGImage, _ x: Int, _ y: Int) -> [Int] {
    let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: -x, y: -y, width: image.width, height: image.height))
    return (0..<3).map { Int(ctx.data!.load(fromByteOffset: $0, as: UInt8.self)) }
}

private func near(_ a: [Int], _ b: [Int], _ by: Int = 12) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) <= by } }

/// 200 × 100, a different colour in each quarter, as seen from the bottom left.
private let red = [220, 30, 30], green = [30, 200, 30], blue = [30, 30, 220], yellow = [220, 220, 30]
private func quarters() -> CGImage {
    let ctx = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    for (c, x, y) in [(red, 0, 0), (green, 100, 0), (blue, 0, 50), (yellow, 100, 50)] {
        ctx.setFillColor(CGColor(srgbRed: CGFloat(c[0]) / 255, green: CGFloat(c[1]) / 255, blue: CGFloat(c[2]) / 255, alpha: 1))
        ctx.fill(CGRect(x: x, y: y, width: 100, height: 50))
    }
    return ctx.makeImage()!
}

@MainActor private func wait(_ what: String, _ done: () -> Bool) async throws {
    for _ in 0..<1200 where !done() { try await Task.sleep(for: .milliseconds(50)) }
    try #require(done(), "\(what)")
}

@Suite struct SavingTests {
    @Test func theOldVersionGoesToTheTrash() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "list.txt")
        try "old".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        let kept = try #require(try SafeSave.replace(file, backup: true) { try Data("new".utf8).write(to: $0) })
        defer { try? FileManager.default.removeItem(at: kept) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "new" && String(contentsOf: kept, encoding: .utf8) == "old")
        #expect(kept.lastPathComponent.hasPrefix("list (before editing)") && kept.path.contains(".Trash"))
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o640)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["list.txt"])
    }

    @Test func aFailedSaveChangesNothing() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "list.txt"), link = dir.appending(path: "link.txt")
        try "old".write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try SafeSave.replace(file, backup: true) { try Data("half".utf8).write(to: $0); throw CancellationError() } }
        #expect(throws: (any Error).self) { try SafeSave.replace(file, backup: false) { _ in } }
        #expect(try String(contentsOf: file, encoding: .utf8) == "old")

        // A link stays a link, and the file that it names is written.
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        try SafeSave.replace(link, backup: false) { try Data("new".utf8).write(to: $0) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "new")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == file.path)

        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        #expect(throws: (any Error).self) { try SafeSave.replace(file, backup: false) { try Data("no".utf8).write(to: $0) } }
        #expect(try String(contentsOf: file, encoding: .utf8) == "new")
    }

    @Test func goingBackToTheSavedStateCountsAsSaved() {
        var h = History<Int>()
        let start = h.version
        h.add(1); h.add(2)
        let two = h.version
        #expect(h.undo() == 2 && h.undo() == 1 && h.undo() == nil && h.version == start)
        #expect(h.redo() == 1 && h.redo() == 2 && h.version == two && !h.canRedo)
        _ = h.undo()
        h.add(3)
        #expect(h.version != two && !h.canRedo)
        for i in 0..<1000 { h.add(i) }
        while h.undo() != nil {}
        #expect(h.version != start)      // the first steps are forgotten, so this isn't the start
    }
}

@Suite struct TextEditingTests {
    @Test func textIsWrittenAsItWasRead() throws {
        let files: [Data] = [Data("a\nb\n".utf8), Data("a\r\nb\r\n".utf8), Data("a\rb".utf8), Data([0xEF, 0xBB, 0xBF]) + Data("mark\r\n".utf8), Data("mixed\r\nends\nhere".utf8), Data(),
                             "Größe\r\n".data(using: .windowsCP1252)!, "wide ✓\n".data(using: .utf16)!, Data([0xFE, 0xFF]) + "wide ✓\n".data(using: .utf16BigEndian)!, "smile 👩‍👩‍👧 e\u{301}\n".data(using: .utf8)!]
        for data in files {
            let (text, style) = TextStyle.read(data)
            #expect(style.data(text).data == data, "\([UInt8](data.prefix(12))) \(style)")
        }
        let (text, style) = TextStyle.read("Größe\r\n".data(using: .windowsCP1252)!)
        #expect(text == "Größe\n")
        let (data, same) = style.data(text + "✓\n")
        #expect(!same && data == Data("Größe\r\n✓\r\n".utf8))
    }

    @Test func tidyJSONKeepsOrderAndNumbers() throws {
        let messy = #"{"z":1.50,"a":[1,2,{"b":"x, {y}: \"q\""}],"e":{},"f":[ ],"big":12345678901234567890}"#, tidy = JSONText.tidy(messy)
        #expect(tidy.hasPrefix("{\n  \"z\": 1.50,\n  \"a\": [\n    1,\n    2,\n    {\n      \"b\": \"x, {y}: \\\"q\\\"\"\n    }\n  ],\n  \"e\": {},\n  \"f\": [],"))
        #expect(tidy.contains("12345678901234567890") && JSONText.tidy(tidy) == tidy)
        #expect(try JSONSerialization.jsonObject(with: Data(tidy.utf8)) as? NSDictionary == JSONSerialization.jsonObject(with: Data(messy.utf8)) as? NSDictionary)
    }

    @MainActor @Test func richTextKeepsItsStyles() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "letter.rtf")
        let text = NSMutableAttributedString(string: "Hello bold", attributes: [.font: NSFont(name: "Helvetica", size: 12)!])
        text.addAttribute(.font, value: NSFont(name: "Helvetica-Bold", size: 12)!, range: NSRange(location: 6, length: 4))
        try text.data(from: NSRange(location: 0, length: 10), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]).write(to: file)
        let editor = TextFileEditor(try TextFileEditor.load(file, kind: Converter.kind(of: file)), ext: "rtf")
        #expect(editor.isRich && editor.copyOnly == nil)
        editor.textView.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 5), with: "Howdy")
        try editor.output()(file)
        let back = try NSAttributedString(url: file, options: [:], documentAttributes: nil)
        #expect(back.string == "Howdy bold" && (back.attribute(.font, at: 7, effectiveRange: nil) as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) == true)
    }
}

extension TextEditingTests {
    /// macOS reads the words around a picture and drops the picture, so such a file may not be written over.
    @MainActor @Test func anRTFWithMoreInItStaysAsItIs() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.rtf")
        for (inside, more) in [("", false), ("{\\pict\\pngblip 00}", true), ("{\\header top}", true), ("{\\footnote low}", true), ("\\cols2 ", true), ("\\cols1 ", false), ("\\picturesque ", false)] {
            try "{\\rtf1\\ansi{\\fonttbl\\f0 Helvetica;}\\f0 Hello \(inside)there}".write(to: file, atomically: true, encoding: .utf8)
            let editor = TextFileEditor(try TextFileEditor.load(file, kind: Converter.kind(of: file)), ext: "rtf")
            #expect((editor.copyOnly != nil) == more, "\(inside)")
        }
    }
}

@Suite struct TableEditingTests {
    /// When another app writes the workbook meanwhile, "Save Anyway" may not put values into other rows of the new one.
    @MainActor @Test func changesGoIntoTheWorkbookThatWasOpened() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "b.xlsx")
        try DataDocs.writeXLSX([(name: "One", rows: [["Ann", "1"], ["Bob", "2"]])]).write(to: file)
        let editor = TableEditor(try TableEditor.load(file), source: file)
        editor.set(.init(row: 1, col: 1), to: "20")
        try DataDocs.writeXLSX([(name: "One", rows: [["New", "0"], ["Ann", "1"], ["Bob", "2"]])]).write(to: file)
        try SafeSave.replace(file, backup: false, write: try editor.output())
        #expect(try Workbook.read(file).sheets[0].rows == [["Ann", "1"], ["Bob", "20"]])
    }

    @MainActor @Test func onlyChangedCellsAreWritten() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let csv = dir.appending(path: "t.csv")
        try Data("a;b\r\n1;\"x;y\"\r\n2;z".utf8).write(to: csv)
        let editor = TableEditor(try TableEditor.load(csv), source: csv)
        #expect(editor.version == 0 && editor.copyOnly == nil)
        editor.set(.init(row: 2, col: 1), to: "new; one")
        editor.set(.init(row: 0, col: 0), to: "gone")
        editor.undo()
        try editor.output()(csv)
        #expect(try String(contentsOf: csv, encoding: .utf8) == "a;b\r\n1;\"x;y\"\r\n2;\"new; one\"")
        editor.set(.init(row: 5, col: 3), to: "far")
        editor.undo()
        try editor.output()(csv)
        #expect(try String(contentsOf: csv, encoding: .utf8) == "a;b\r\n1;\"x;y\"\r\n2;\"new; one\"")
        editor.restructure { $0.remove(at: 0) }
        try editor.output()(csv)
        #expect(try String(contentsOf: csv, encoding: .utf8) == "1;\"x;y\"\r\n2;\"new; one\"")

        #expect(TableEditor.changes(from: [["a", "b"], ["c"]], to: [["a"], ["c", "", "d"], ["e"]]) == [.init(row: 0, col: 1): "", .init(row: 1, col: 2): "d", .init(row: 2, col: 0): "e"])
    }

    @MainActor @Test func aWorkbookTakesBackWhatWasUndoneAfterSaving() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "b.xlsx")
        try DataDocs.writeXLSX([(name: "One", rows: [["Name", "N"], ["x", "1"]]), (name: "Two", rows: [["q"]])]).write(to: file)
        let editor = TableEditor(try TableEditor.load(file), source: file)
        editor.set(.init(row: 1, col: 0), to: "changed")
        try SafeSave.replace(file, backup: false, write: try editor.output())
        editor.saved(over: true)
        #expect(try Workbook.read(file).sheets.map(\.rows) == [[["Name", "N"], ["changed", "1"]], [["q"]]])
        editor.undo()
        editor.choose(1)
        editor.set(.init(row: 0, col: 1), to: "7")
        try SafeSave.replace(file, backup: false, write: try editor.output())
        editor.saved(over: true)
        #expect(try Workbook.read(file).sheets.map(\.rows) == [[["Name", "N"], ["x", "1"]], [["q", "7"]]])
    }
}

@Suite struct PhotoEditingTests {
    private let size = CGSize(width: 200, height: 100)

    @Test func turningAndMirroringMoveEveryCorner() throws {
        let picture = quarters()
        var e = PhotoEdit()
        #expect(near(rgb(try e.render(picture, full: size), 10, 10), red))
        e.turnRight()
        var out = try e.render(picture, full: size)
        // What was at the bottom left is now at the top left.
        #expect(out.width == 100 && out.height == 200)
        #expect(near(rgb(out, 10, 190), red) && near(rgb(out, 10, 10), green) && near(rgb(out, 90, 190), blue) && near(rgb(out, 90, 10), yellow))
        e.mirror()
        out = try e.render(picture, full: size)
        #expect(near(rgb(out, 90, 190), red) && near(rgb(out, 10, 10), yellow))
        // Right means right, mirrored or not.
        e.turnRight()
        out = try e.render(picture, full: size)
        #expect(out.width == 200 && near(rgb(out, 190, 10), red) && near(rgb(out, 10, 90), yellow))
        for _ in 0..<3 { e.turnRight() }
        e.turnLeft(); e.mirror()
        #expect(e.crop == PhotoEdit.whole)
        // Left in the mirror is right without it, so this is half a turn.
        #expect(e == { var n = PhotoEdit(); n.turns = 2; return n }())
        out = try e.render(picture, full: size)
        #expect(near(rgb(out, 190, 90), red) && near(rgb(out, 10, 90), green) && near(rgb(out, 10, 10), yellow))
    }

    @Test func theCropStaysOnItsPart() throws {
        var e = PhotoEdit()
        e.crop = CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)      // yellow
        for turn in 0..<8 {
            if turn == 4 { e.mirror() }
            let out = try e.render(quarters(), full: size)
            #expect(out.width == (e.turns % 2 == 0 ? 100 : 50) && out.height == (e.turns % 2 == 0 ? 50 : 100))
            for p in [(2, 2), (out.width - 3, out.height - 3)] { #expect(near(rgb(out, p.0, p.1), yellow), "turn \(turn)") }
            e.turnRight()
        }
        #expect(try e.render(quarters(), full: size, cropped: false).width == 200)
    }

    @Test func straighteningLeavesNoEmptyCorner() throws {
        for angle in [-20.0, -3, 7, 20] {
            var e = PhotoEdit()
            e.angle = angle
            let out = try e.render(quarters(), full: size)
            for (x, y) in [(0, 0), (199, 0), (0, 99), (199, 99)] { #expect(rgb(out, x, y).max()! > 150, "\(angle) \(x) \(y)") }
        }
    }

    /// A black box must stay over the same thing, whatever is done to the photo before or after it.
    @Test func hiddenPartsStayHidden() throws {
        let small = CGRect(x: 40, y: 20, width: 20, height: 10)
        let ctx = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); ctx.fill(small)
        let secret = ctx.makeImage()!
        func reds(_ image: CGImage) -> Int {
            let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let p = c.data!.assumingMemoryBound(to: UInt8.self)
            return (0..<image.width * image.height).filter { Int(p[$0 * 4]) - Int(p[$0 * 4 + 1]) > 60 }.count
        }
        for before in [0, 1, 2, 3] {
            for (angle, mirrored) in [(0.0, false), (9, false), (-14, true)] {
                var e = PhotoEdit()
                for _ in 0..<before { e.turnRight() }
                if mirrored { e.mirror() }
                e.angle = angle
                #expect(reds(try e.render(secret, full: size)) > 100)
                let map = e.geometry(size).map, box = small.insetBy(dx: -3, dy: -3).applying(map)
                e.marks = [PhotoMark(kind: .cover, points: [box.origin, CGPoint(x: box.maxX, y: box.maxY)], place: map.inverted())]
                for step in 0..<4 {
                    if step == 1 { e.turnRight() }
                    if step == 2 { e.mirror() }
                    if step == 3 { e.angle = 17; e.light = 1; e.filter = .noir; e.filter = .none }
                    #expect(reds(try e.render(secret, full: size)) == 0, "before \(before), angle \(angle), step \(step)")
                }
            }
        }
        // Big squares have the mean of the colours, and nothing of the shape.
        var e = PhotoEdit()
        e.marks = [PhotoMark(kind: .blocks, points: [CGPoint(x: 30, y: 10), CGPoint(x: 80, y: 50)])]
        let out = try e.render(secret, full: size)
        #expect(rgb(out, 50, 25)[1] > 60 && near(rgb(out, 150, 80), [255, 255, 255]))
    }

    /// Nothing of a see-through picture may shine through the squares.
    @Test func squaresCoverSeeThroughPictures() throws {
        func picture(_ secret: Bool) -> CGImage {
            let ctx = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.9))
            // Fine lines, one way or the other.
            for i in stride(from: 0, to: secret ? 200 : 100, by: 4) { ctx.fill(secret ? CGRect(x: i, y: 0, width: 2, height: 100) : CGRect(x: 0, y: i, width: 200, height: 2)) }
            return ctx.makeImage()!
        }
        var e = PhotoEdit()
        e.marks = [PhotoMark(kind: .blocks, points: [.zero, CGPoint(x: 200, y: 100)])]
        let out = try e.render(picture(true), full: size)
        let c = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 800, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.draw(out, in: CGRect(x: 0, y: 0, width: 200, height: 100))
        let p = c.data!.assumingMemoryBound(to: UInt8.self)
        // Beside each other, the lines are gone: only the edges of the squares differ.
        var jumps = 0
        for x in 1..<200 where abs(Int(p[50 * 800 + x * 4 + 3]) - Int(p[50 * 800 + (x - 1) * 4 + 3])) > 40 { jumps += 1 }
        #expect(jumps < 25, "\(jumps)")
    }

    /// Mac Hub writes 8 bits for each colour and no layers. A file with more is not written over.
    @MainActor @Test func finePhotosAreNotWrittenOver() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let ctx = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 16, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        for (cg, type, copy) in [(ctx.makeImage()!, UTType.tiff, true), (ctx.makeImage()!, .png, true), (Sample.picture(), .png, false), (Sample.picture(), .jpeg, false), (Sample.picture(), UTType("com.adobe.photoshop-image")!, true)] {
            let file = dir.appending(path: "p.\(type.preferredFilenameExtension ?? "psd")")
            try? FileManager.default.removeItem(at: file)
            let dest = try #require(CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(dest, cg, nil)
            #expect(CGImageDestinationFinalize(dest))
            let editor = PhotoEditor(try PhotoEditor.load(file), source: file)
            #expect((editor.copyOnly != nil) == copy, "\(file.lastPathComponent) \(cg.bitsPerComponent)")
            let out = dir.appending(path: "out.\(editor.ext)")
            editor.change { $0.light = 0.2 }
            try editor.output()(out)
            #expect(try ImageTools.picture(out).width == cg.width)
        }
    }

    @Test func colourChangesDoSomething() throws {
        let plain = quarters()
        for (name, path) in [("light", \PhotoEdit.light), ("contrast", \.contrast), ("colour", \.colour), ("warmth", \.warmth)] as [(String, WritableKeyPath<PhotoEdit, Double>)] {
            var e = PhotoEdit()
            e[keyPath: path] = 0.7
            let out = try e.render(plain, full: size)
            #expect(out.width == 200 && !near(rgb(out, 10, 10) + rgb(out, 150, 80) + rgb(out, 10, 80), red + yellow + blue, 3), "\(name)")
        }
        var warm = PhotoEdit(), cold = PhotoEdit()
        warm.warmth = 0.8; cold.warmth = -0.8
        let a = rgb(try warm.render(plain, full: size), 150, 80), b = rgb(try cold.render(plain, full: size), 150, 80)
        #expect(a[0] - a[2] > b[0] - b[2])
        for filter in PhotoEdit.Filter.allCases {
            var e = PhotoEdit()
            e.filter = filter
            #expect(try e.render(plain, full: size).height == 100, "\(filter)")
        }
    }

    @MainActor @Test func aPhotoKeepsItsDateButNotTheOldPreview() async throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "p.jpg")
        let dest = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, Sample.picture(800, 600), [kCGImagePropertyOrientation: 6, kCGImageDestinationEmbedThumbnail: true,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2024:05:06 07:08:09"], kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Camera"]] as [CFString: Any] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))

        let editor = PhotoEditor(try PhotoEditor.load(file), source: file)
        #expect(editor.size == CGSize(width: 600, height: 800) && editor.copyOnly == nil && editor.ext == "jpg")
        editor.change { $0.crop = CGRect(x: 0, y: 0, width: 0.5, height: 0.5) }
        editor.add(editor.newMark(.box, at: .zero))      // a click without a drag draws nothing
        #expect(editor.canUndo && editor.edit.marks.isEmpty)
        try editor.output()(file)
        let src = CGImageSourceCreateWithURL(file as CFURL, nil)!, p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as! [CFString: Any]
        #expect(p[kCGImagePropertyPixelWidth] as? Int == 300 && p[kCGImagePropertyPixelHeight] as? Int == 400 && (p[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
        #expect((p[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String == "2024:05:06 07:08:09")
        #expect((p[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String == "Camera")
        // As large as the picture, so not one that was kept inside.
        #expect(CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceThumbnailMaxPixelSize: 5000] as CFDictionary).map { [$0.width, $0.height] } == [300, 400])
    }
}

@MainActor @Suite struct PDFEditingTests {
    @Test func blackedOutWordsAreGone() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        for rotation in [0, 90, 180, 270] {
            let file = dir.appending(path: "r\(rotation).pdf")
            try TextDocs.pdf(NSAttributedString(string: "Top secret words\n\u{0C}Open page", attributes: [.font: NSFont.systemFont(ofSize: 30)]), to: file)
            let raw = try #require(PDFDocument(url: file)), first = try #require(raw.page(at: 0))
            first.rotation = rotation
            if raw.pageCount == 1 { raw.insert(try #require(first.copy() as? PDFPage), at: 1) }
            #expect(raw.write(to: file))

            let editor = PDFEditor(try PDFEditor.load(file), ext: "pdf"), page = editor.rows[0].page
            let words = try #require(editor.doc.findString("secret", withOptions: .caseInsensitive).first { $0.pages.first === page }), box = words.bounds(for: page)
            editor.add(BlackOut.box(box.insetBy(dx: -2, dy: -2)), to: page)
            #expect(editor.canUndo && editor.version != 0)
            try editor.output()(file)

            let saved = try #require(PDFDocument(url: file)), new = try #require(saved.page(at: 0))
            #expect(saved.pageCount == raw.pageCount && (new.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(rotation)")
            #expect(new.annotations.isEmpty && saved.page(at: 1)?.string?.isEmpty == false)
            // As large as before, and black where the word was.
            let seen = first.transform(for: .cropBox), size = first.bounds(for: .cropBox).applying(seen).size
            #expect(abs(new.bounds(for: .cropBox).width - size.width) < 1 && abs(new.bounds(for: .cropBox).height - size.height) < 1, "\(rotation): \(new.bounds(for: .cropBox)) \(size)")
            let shot = try BlackOut.picture(of: new), k = CGFloat(shot.width) / size.width, there = box.applying(seen)
            #expect(rgb(shot, Int(there.midX * k), Int(there.midY * k)) == [0, 0, 0], "\(rotation)")
            #expect(rgb(shot, shot.width - 4, 4) == [255, 255, 255])
        }
    }

    /// Three pages with links, bookmarks and a form. Blacked out on the first, the word must be nowhere in the file, and the rest must still work.
    @Test func blackingOutLeavesTheRestAlone() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "f.pdf")
        func text(_ s: String) -> String { let t = "BT /F1 24 Tf 72 700 Td (\(s)) Tj ET"; return "<< /Length \(t.utf8.count) >>\nstream\n\(t)\nendstream" }
        func link(_ page: Int) -> String { "<< /Type /Annot /Subtype /Link /Rect [72 600 200 620] /Border [0 0 0] /Dest [\(page) 0 R /XYZ 0 700 0] >>" }
        let objects = ["<< /Type /Catalog /Pages 2 0 R /Outlines 10 0 R /AcroForm << /Fields [9 0 R] /DR << /Font << /F1 12 0 R >> >> /DA (/F1 12 Tf 0 g) >> >>",
                       "<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >>",
                       "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 12 0 R >> >> /Contents 6 0 R /Annots [\(link(4))] >>",
                       "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 12 0 R >> >> /Contents 7 0 R /Annots [\(link(3)) 9 0 R] >>",
                       "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 12 0 R >> >> /Contents 8 0 R /Annots [\(link(4))] >>",
                       text("TOPSECRET"), text("Open page"), text("Last page"),
                       "<< /Type /Annot /Subtype /Widget /FT /Tx /T (city) /V (Oslo) /DA (/F1 12 Tf 0 g) /Rect [72 500 300 520] /F 4 /P 4 0 R >>",
                       "<< /Type /Outlines /First 11 0 R /Last 13 0 R /Count 2 >>",
                       "<< /Title (TOPSECRET chapter) /Parent 10 0 R /Next 13 0 R /Dest [3 0 R /XYZ 0 700 0] >>",
                       "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
                       "<< /Title (Last) /Parent 10 0 R /Prev 11 0 R /Dest [5 0 R /XYZ 0 700 0] >>",
                       "<< /Title (TOPSECRET plan) /Author (Me) >>"]
        var out = "%PDF-1.4\n", at: [Int] = []
        for (i, o) in objects.enumerated() { at.append(out.utf8.count); out += "\(i + 1) 0 obj\n\(o)\nendobj\n" }
        let table = out.utf8.count
        out += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n" + at.map { String(format: "%010d 00000 n \n", $0) }.joined()
        out += "trailer << /Size \(objects.count + 1) /Root 1 0 R /Info 14 0 R >>\nstartxref\n\(table)\n%%EOF"
        try Data(out.utf8).write(to: file)

        /// Everything in the file, also what is packed.
        func all(_ url: URL) throws -> String {
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            p.arguments = ["-I", "-c", """
            import re, sys, zlib
            d = open(sys.argv[1], "rb").read(); out = [d]
            for m in re.finditer(rb"stream\\r?\\n", d):
                try: out.append(zlib.decompressobj().decompress(d[m.end():]))
                except zlib.error: pass
            sys.stdout.buffer.write(b"\\n".join(out))
            """, url.path]
            p.standardOutput = pipe
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        }
        #expect(try all(file).contains("TOPSECRET"))

        let editor = PDFEditor(try PDFEditor.load(file), ext: "pdf"), first = editor.rows[0].page
        #expect(editor.doc.pageCount == 3 && first.string?.contains("TOPSECRET") == true)
        let pages = dir.appending(path: "some.pdf")
        try BlackOut.finished(editor.doc, pages: [editor.rows[1].page], clean: false).write(to: pages)
        #expect(try !all(pages).contains("(TOPSECRET) Tj"), "a link took the first page along")      // the title stays: nothing is hidden yet
        editor.add(BlackOut.box(CGRect(x: 60, y: 690, width: 250, height: 40)), to: first)
        try BlackOut.finished(editor.doc, pages: [first], clean: false).write(to: pages)
        #expect(try !all(pages).contains("TOPSECRET"), "taken out as a page of its own")
        try editor.output()(file)
        #expect(try !all(file).contains("TOPSECRET"))

        let saved = try #require(PDFDocument(url: file)), second = try #require(saved.page(at: 1)), last = try #require(saved.page(at: 2))
        #expect(saved.pageCount == 3 && second.string?.contains("Open page") == true && last.string?.contains("Last page") == true)
        #expect(second.annotations.first { $0.type == "Widget" }?.widgetStringValue == "Oslo", "\(second.annotations)")
        func target(_ page: PDFPage) -> PDFPage? {
            let link = page.annotations.first { $0.type == "Link" }
            return (link?.action as? PDFActionGoTo)?.destination.page ?? link?.destination?.page
        }
        func links(_ doc: PDFDocument) -> String {
            (0..<doc.pageCount).compactMap { doc.page(at: $0) }.map { page in page.annotations.map { a in
                "\(a.type ?? "-") \(a.action.map { "\(Swift.type(of: $0))" } ?? "no action") → \(target(page).map { doc.index(for: $0) } ?? -1)"
            }.joined(separator: ", ") }.joined(separator: " | ")
        }
        #expect(target(second) === saved.page(at: 0) && target(last) === second, "\(links(saved)), before: \(links(editor.doc))")
        let marks = saved.outlineRoot
        #expect(marks?.numberOfChildren == 1 && marks?.child(at: 0)?.label == "Last" && marks?.child(at: 0)?.destination?.page === last)
    }

    @Test func pagesMoveTurnAndComeBack() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let doc = PDFDocument()
        for i in 0..<3 { doc.insert(PDFPage(image: NSImage(cgImage: Sample.picture(100 + i * 10, 50), size: NSSize(width: 100 + i * 10, height: 50)))!, at: i) }
        let editor = PDFEditor(doc, ext: "pdf"), start = editor.version
        defer { editor.close() }      // as the window does: PDFKit answers a turned page a moment later, and crashes if the view is gone and the pages are not
        func widths() -> [Int] { editor.rows.map { Int($0.page.bounds(for: .mediaBox).width.rounded()) } }
        editor.move(IndexSet(integer: 0), 3)
        #expect(widths() == [110, 120, 100])
        editor.selected = [editor.rows[1].id]
        editor.turn(90)
        #expect(editor.rows[1].page.rotation == 90)
        editor.delete()
        #expect(widths() == [110, 100])
        editor.undo(); editor.undo()
        #expect(widths() == [110, 120, 100] && editor.rows[1].page.rotation == 0)
        editor.undo()
        #expect(widths() == [100, 110, 120] && editor.version == start && !editor.canUndo)
        editor.redo()
        let file = dir.appending(path: "o.pdf")
        try editor.output()(file)
        #expect(PDFDocument(url: file)?.page(at: 2).map { Int($0.bounds(for: .mediaBox).width.rounded()) } == 100)
        editor.selected = Set(editor.rows.map(\.id))
        editor.delete()
        #expect(editor.rows.count == 3)      // one has to stay
    }

    @Test func marksAreStillThereAfterSaving() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "m.pdf")
        try Sample.pdf(file)
        let editor = PDFEditor(try PDFEditor.load(file), ext: "pdf"), page = editor.rows[0].page
        editor.add(PDFEditor.ink([[CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 160)]], colour: .red, width: 6), to: page)
        editor.words = "Note"; editor.tool = .text
        editor.click(at: CGPoint(x: 100, y: 300), on: page)
        editor.signature = [[CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.9, y: 0.9)]]; editor.tool = .sign
        editor.click(at: CGPoint(x: 300, y: 300), on: page)
        try editor.output()(file)
        let new = try #require(PDFDocument(url: file)?.page(at: 0)), shot = try BlackOut.picture(of: new), k = CGFloat(shot.width) / new.bounds(for: .cropBox).width
        #expect(new.annotations.count == 3 && new.string?.contains("Hello page") == true)
        let ink = rgb(shot, Int(150 * k), Int(130 * k))
        #expect(ink[0] > 180 && ink[1] < 120, "\(ink)")
        editor.erase(at: CGPoint(x: 150, y: 130), on: page)
        #expect(page.annotations.count == 2)
    }
}

@Suite struct MediaEditingTests {
    private func movie(in dir: URL) throws -> URL {
        let gif = dir.appending(path: "clip.gif"), wav = dir.appending(path: "t.wav"), out = dir.appending(path: "Movie.mp4")
        try Sample.gif(gif, frames: 30)
        try Sample.wav(wav)
        let video = AVURLAsset(url: try Converter.convert(gif, to: "mp4")[0]), sound = AVURLAsset(url: wav), mix = AVMutableComposition()
        let range = CMTimeRange(start: .zero, duration: CMTime(seconds: 2, preferredTimescale: 600))
        for (asset, type) in [(video, AVMediaType.video), (sound, .audio)] {
            try mix.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)!.insertTimeRange(range, of: asset.tracks(withMediaType: type)[0], at: .zero)
        }
        try MediaDocs.export(mix, name: "test", preset: AVAssetExportPresetHighestQuality, type: .mp4, to: out)
        return out
    }

    @Test func cutsAreAsLongAsAsked() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let mp4 = try movie(in: dir), mkv = try Converter.convert(mp4, to: "mkv")[0]
        func check(_ input: URL, _ ext: String, _ edit: MediaEdit, _ length: Double, sound: Bool = true) throws {
            let out = dir.appending(path: "out-\(UUID().uuidString).\(ext)")
            try edit.write(input, isVideo: !["mp3", "m4a", "wav"].contains(ext), to: out)
            let info = try FFmpeg.info(out)
            #expect(abs((info.seconds ?? 0) - length) < 0.35, "\(ext) \(edit): \(info)")
            #expect((info.audio != nil) == sound, "\(ext) \(edit): \(info)")
        }
        for (input, ext) in [(mp4, "mp4"), (mp4, "mov"), (mkv, "mkv"), (mkv, "webm")] {
            try check(input, ext, MediaEdit(start: 0.5, end: 1.5), 1)
            try check(input, ext, MediaEdit(start: 0, end: 2, speed: 2), 1)
            try check(input, ext, MediaEdit(start: 0, end: 1, speed: 0.25), 4)
            try check(input, ext, MediaEdit(start: 0, end: 1.2, muted: true), 1.2, sound: false)
        }
        let wav = dir.appending(path: "t.wav")
        for ext in ["wav", "mp3", "m4a"] { try check(wav, ext, MediaEdit(start: 0.5, end: 1.5, speed: 0.5), 2) }
        let frame = try Media.frame(mkv, at: 1)
        #expect(frame.lastPathComponent.hasSuffix("(frame).png") && ImageTools.picturesAreReadable(frame))
    }

    /// Cutting doesn't make a sound worse: 24 bits stay 24, and an MP3 isn't packed a second time.
    @Test func aCutKeepsTheQuality() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let wav = dir.appending(path: "t.wav"), cover = dir.appending(path: "c.png")
        try Sample.wav(wav)
        _ = try Converter.write(Sample.picture(64, 64), type: .png, to: cover)
        for (ext, codec) in [("wav", "pcm_s24le"), ("wav", "pcm_f32le"), ("aiff", "pcm_s24be"), ("caf", "pcm_s24le"), ("flac", "flac"), ("mp3", "libmp3lame"), ("ac3", "ac3")] {
            let file = dir.appending(path: "\(codec).\(ext)"), out = dir.appending(path: "\(codec)-out.\(ext)")
            _ = try FFmpeg.make(wav, out: file, seconds: nil, tries: [["-c:a", codec]])
            try MediaEdit(start: 0.5, end: 1.5).write(file, isVideo: false, to: out)
            let info = try FFmpeg.info(out)
            #expect(info.audio == (codec == "libmp3lame" ? "mp3" : codec) && abs((info.seconds ?? 0) - 1) < 0.1, "\(ext) \(codec): \(info)")
            let slow = dir.appending(path: "\(codec)-slow.\(ext)")
            try MediaEdit(start: 0.5, end: 1.5, speed: 0.5).write(file, isVideo: false, to: slow)
            let half = try FFmpeg.info(slow)
            #expect(half.audio == info.audio && abs((half.seconds ?? 0) - 2) < 0.1, "\(ext) \(codec): \(half)")
        }
    }

    @Test func aFileThatMacOSCannotPlayIsMadePlayable() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let mp4 = try movie(in: dir)
        for target in ["mkv", "webm", "avi", "ogg"] {
            let other = try Converter.convert(mp4, to: target)[0], made = try Media.playable(other, in: dir)
            #expect(AVURLAsset(url: made).isPlayable, "\(target)")
            let loaded = try MediaEditor.load(other, isVideo: target != "ogg", work: dir)
            #expect(abs(loaded.seconds - 2) < 0.4, "\(target): \(loaded.seconds)")
        }
    }

    @Test func aHalfSpeedHasTwoSteps() {
        #expect(MediaEdit(end: 1, speed: 0.25).paced(["-vf", "scale=2:2"]) == ["-vf", "setpts=(PTS-STARTPTS)/0.25,scale=2:2", "-af", "atempo=0.5,atempo=0.5"])
        #expect(MediaEdit(end: 1, speed: 4, muted: true).paced(["-c:v", "x"]) == ["-c:v", "x", "-vf", "setpts=(PTS-STARTPTS)/4.0", "-an"])
        #expect(MediaEditor.clock(3_661.25) == "1:01:01.3" && MediaEditor.clock(59.96) == "1:00.0")
    }
}

extension ImageTools {
    static func picturesAreReadable(_ url: URL) -> Bool { (try? picture(url)) != nil }
}

@MainActor @Suite(.serialized) struct FileWindowTests {
    @Test func everyKindHasAPreview() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let work = dir.appending(path: "work"), png = try Converter.write(Sample.picture(), type: .png, to: dir.appending(path: "p.png")), stl = dir.appending(path: "m.stl")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try Sample.stl(stl)
        let csv = dir.appending(path: "t.csv"), md = dir.appending(path: "n.md"), odd = dir.appending(path: "x.weird"), swift = dir.appending(path: "code.swift")
        try "a,b\n1,2\n".write(to: csv, atomically: true, encoding: .utf8)
        try "# Title\n\ntext".write(to: md, atomically: true, encoding: .utf8)
        try "let a = 1\n".write(to: swift, atomically: true, encoding: .utf8)
        try Data([0, 1, 2, 255, 254, 65, 66]).write(to: odd)
        let before = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        func show(_ url: URL) throws -> FilePreview { try FilePreview.make(url, work: work).preview }
        for url in [png, stl, csv] { guard case .look(let shown) = try show(url) else { Issue.record("\(url)"); continue }; #expect(shown == url) }
        guard case .text(let title) = try show(md), case .text(let code) = try show(swift), case .text(let bytes) = try show(odd) else { Issue.record("not text"); return }
        #expect(title.string.contains("Title") && !title.string.contains("#") && code.string == "let a = 1\n")
        #expect(bytes.string.hasPrefix("00000000  00 01 02 ff fe 41 42") && bytes.string.hasSuffix("AB"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == before)      // nothing is put beside the file

        for (file, target) in [(png, "qoi"), (stl, "3mf"), (stl, "glb"), (csv, "tsv"), (csv, "ods"), (md, "epub"), (md, "odt")] where Converter.targets(for: file).contains(target) {
            let made = try Converter.convert(file, to: target)[0]
            _ = try show(made)
            #expect(!FilePreview.facts(made).isEmpty)
        }
        var zip = ZipWriter()
        zip.add("a/b.txt", "hi")
        let pack = dir.appending(path: "z.zip")
        try zip.finish().write(to: pack)
        guard case .list(let items) = try show(pack) else { Issue.record("no list"); return }
        #expect(items.contains { $0.path == "a/b.txt" })
    }

    @Test func aTextIsOpenedChangedAndSaved() async throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "note.txt"), desk = FileDesk.shared
        try "one\r\n".write(to: file, atomically: true, encoding: .utf8)
        desk.open([file], as: .view)
        try await wait("preview") { desk.preview != nil || desk.problem != nil }
        #expect(desk.problem == nil && desk.recents.first == file.standardizedFileURL)
        desk.choose(.edit)
        try await wait("editor") { desk.editor != nil || desk.problem != nil }
        let editor = try #require(desk.editor as? TextFileEditor)
        #expect(!desk.changed && UpdateCheck.unfinished?.contains("editing") != true)
        editor.textView.insertText("two ", replacementRange: NSRange(location: 0, length: 0))
        #expect(desk.changed && UpdateCheck.unfinished?.contains("editing") == true)
        var worked: Bool?, again: Bool?
        desk.save(copy: true) { worked = $0 }
        // While it saves, nothing may take the file away.
        desk.save(copy: false) { again = $0 }
        desk.choose(.view)
        var left = false
        desk.leave { left = true }
        #expect(desk.saving && again == false && desk.mode == .edit && !left && desk.editor === editor)
        try await wait("copy") { worked != nil }
        #expect(worked == true && (try? String(contentsOf: dir.appending(path: "note (edited).txt"), encoding: .utf8)) == "two one\r\n")
        #expect(try String(contentsOf: file, encoding: .utf8) == "one\r\n")

        desk.choose(.convert)
        #expect(desk.targets.contains("pdf") && desk.targets.contains("html"))
        desk.convert(to: "html")
        try await wait("converted") { desk.converting == nil }
        #expect(desk.failures.isEmpty && desk.results.first?.pathExtension == "html")
        for item in desk.items { desk.close(item) }
        #expect(desk.items.isEmpty && desk.current == nil && desk.editor == nil)
        desk.forgetRecents()
    }
    private func empty(_ desk: FileDesk) {
        if let editor = desk.editor { desk.mayLeave(editor, editor.version) }      // or it asks, and nobody answers
        for item in desk.items { desk.close(item) }
        desk.forgetRecents()
    }

    /// As from the wheel: the background goes by itself, and the photo is never written over.
    @Test func aCutOutBecomesANewFile() async throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = try Converter.write(Sample.picture(), type: .png, to: dir.appending(path: "p.png")).standardizedFileURL, before = try Data(contentsOf: file), desk = FileDesk.shared
        defer { empty(desk) }
        desk.cut([])
        #expect(desk.cutting && desk.items.isEmpty)
        desk.cut([file])
        try await wait("cut-out") { (desk.editor as? PhotoEditor)?.edit.background.on == true && !desk.busy }
        let photo = try #require(desk.editor as? PhotoEditor)
        #expect(!desk.cutting && desk.mode == .edit && desk.copies && desk.changed && !desk.unsaved, "nobody has done anything by hand yet")
        photo.putBackgroundBack()
        #expect(!desk.changed && photo.canUndo, "the photo as it came in is nothing to save")
        photo.undo()
        #expect(desk.changed)
        photo.change { $0.turnRight() }
        #expect(desk.unsaved && UpdateCheck.unfinished?.contains("editing") == true)
        desk.mayLeave(photo, photo.version)
        #expect(desk.changed && !desk.unsaved, "copied or dragged out")

        var worked: Bool?
        desk.save(copy: false) { worked = $0 }      // whatever asks for it
        try await wait("saved") { worked != nil }
        #expect(try worked == true && Data(contentsOf: file) == before && !desk.changed)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["p (no background).png", "p.png"])

        photo.undo(); photo.undo()
        #expect(!photo.edit.background.on && !desk.copies && !desk.changed, "a photo with its background is saved as before, and this one is as it came in")
        desk.cut([])
        try await wait("again") { photo.edit.background.on && !desk.busy }
        #expect(desk.editor === photo && !desk.cutting, "the photo on show")
    }

    @Test func afterSavingOverThePhotoTheWayBackIsAChange() async throws {
        let dir = try folder(), desk = FileDesk.shared, name = UUID().uuidString, kept = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash/\(name) (before editing).png")
        defer { empty(desk); try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: kept) }
        let file = try Converter.write(Sample.picture(), type: .png, to: dir.appending(path: name + ".png")).standardizedFileURL
        desk.open([file], as: .edit)
        try await wait("open") { desk.editor != nil && !desk.busy }
        let photo = try #require(desk.editor as? PhotoEditor)
        photo.change { $0.turnRight() }
        #expect(desk.changed && !desk.copies)
        var worked: Bool?
        desk.save(copy: false) { worked = $0 }
        try await wait("saved") { worked != nil }
        #expect(worked == true && !desk.changed && FileManager.default.fileExists(atPath: kept.path))
        photo.undo()
        #expect(desk.changed && desk.unsaved)
    }

    @Test func aPhotoTakenOffTheListKeepsItsBackground() async throws {
        let dir = try folder(), desk = FileDesk.shared; defer { empty(desk); try? FileManager.default.removeItem(at: dir) }
        let files = try ["a.png", "b.png"].map { try Converter.write(Sample.picture(), type: .png, to: dir.appending(path: $0)).standardizedFileURL }
        desk.cut(files)
        try await wait("first") { (desk.editor as? PhotoEditor)?.edit.background.on == true && !desk.busy }
        desk.close(try #require(desk.items.last))
        desk.open([files[1]], as: .edit)
        try await wait("second") { desk.current?.url == files[1] && desk.editor != nil && !desk.busy }
        #expect((desk.editor as? PhotoEditor)?.edit == PhotoEdit(), "nobody asked for this one any more")
    }

    @Test func filesOpenAndSaveAsChosen() async throws {
        let dir = try folder(), desk = FileDesk.shared, settings = FileSettings.shared, old = (settings.edits, settings.copies, settings.recents, settings.folder, settings.textSize)
        defer { empty(desk); (settings.edits, settings.copies, settings.recents, settings.folder, settings.textSize) = old; try? FileManager.default.removeItem(at: dir) }
        let text = dir.appending(path: "note.txt").standardizedFileURL, pack = dir.appending(path: "z.zip").standardizedFileURL, odd = dir.appending(path: "x.weird").standardizedFileURL, results = dir.appending(path: "results")
        try FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
        try "one".write(to: text, atomically: true, encoding: .utf8)
        try Data([0, 1, 2, 255, 254, 65, 66]).write(to: odd)
        var zip = ZipWriter()
        zip.add("a.txt", "hi")
        try zip.finish().write(to: pack)
        (settings.edits, settings.copies, settings.recents, settings.folder, settings.textSize) = (true, true, false, results, 20)

        // One that can't be edited by its kind, one by its content: both are shown, and the next file is in Edit again.
        for file in [pack, odd] {
            desk.open([file])
            try await wait("shown") { desk.preview != nil || desk.problem != nil }
            #expect(desk.mode == .view && desk.problem == nil, "\(file.lastPathComponent)")
        }
        desk.open([text])
        try await wait("editor") { desk.editor != nil || desk.problem != nil }
        let editor = try #require(desk.editor as? TextFileEditor)
        #expect(desk.mode == .edit && desk.recents.isEmpty && desk.copies && editor.textView.font?.pointSize == 20)
        settings.textSize = 11
        #expect(editor.textView.font?.pointSize == 11 && !desk.changed)
        editor.textView.insertText("two ", replacementRange: NSRange(location: 0, length: 0))
        var worked: Bool?
        desk.save(copy: false) { worked = $0 }
        try await wait("saved") { worked != nil }
        #expect(try String(contentsOf: text, encoding: .utf8) == "one" && String(contentsOf: dir.appending(path: "note (edited).txt"), encoding: .utf8) == "two one")

        desk.choose(.convert)
        desk.convert(to: "html")
        try await wait("converted") { desk.converting == nil }
        #expect(desk.results.first?.deletingLastPathComponent().lastPathComponent == "results")

        // A click on Edit says why it can't be.
        desk.select(.init(url: pack))
        desk.choose(.edit)
        #expect(desk.mode == .edit && desk.problem?.contains("can't edit") == true)
    }

    @Test func convertedFilesGoIntoTheChosenFolder() throws {
        let dir = try folder(), into = dir.appending(path: "into"); defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
        let csv = dir.appending(path: "t.csv")
        try "a,b\n1,2\n".write(to: csv, atomically: true, encoding: .utf8)
        try "taken here, not there".write(to: dir.appending(path: "t (converted).tsv"), atomically: true, encoding: .utf8)
        #expect(try Converter.convert(csv, to: "tsv", into: into).map(\.lastPathComponent) == ["t (converted).tsv"])
        #expect(try Converter.convert(csv, to: "tsv", into: into).map(\.lastPathComponent) == ["t (converted) 2.tsv"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: into.path).sorted() == ["t (converted) 2.tsv", "t (converted).tsv"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["into", "t (converted).tsv", "t.csv"])
        try FileManager.default.removeItem(at: into)
        #expect(throws: Converter.Failure.self) { try Converter.convert(csv, to: "tsv", into: into) }
    }

    @Test func settingsAreRemembered() throws {
        let name = "machub-test-\(UUID().uuidString)", store = try #require(UserDefaults(suiteName: name)); defer { store.removePersistentDomain(forName: name) }
        let new = FileSettings(store)
        #expect(!new.edits && new.recents && !new.copies && new.folder == nil && new.thickness == 3 && new.side == 100 && new.textSize == 14 && new.fill == .none && new.colour == [1, 1, 1])
        (new.edits, new.recents, new.copies, new.folder, new.thickness, new.side) = (true, false, true, URL(fileURLWithPath: "/tmp"), 1.5, 40)
        (new.textSize, new.fill, new.colour) = (18, .colour, [0.5, 0.25, 0])
        let again = FileSettings(store)
        #expect(again.edits && !again.recents && again.copies && again.folder?.path == "/tmp" && again.thickness == 1.5 && again.side == 40 && again.textSize == 18 && again.fill == .colour && again.colour == [0.5, 0.25, 0])
        store.set(-4, forKey: Converter.SolidSize.thicknessKey)
        #expect(Converter.SolidSize(store).thickness == 3 && Converter.SolidSize(store).side == 40)
    }
}
