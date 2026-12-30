import AppKit
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import MacHub

private func makeFolder() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "background-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), green = CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
private let blue = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)

/// One colour, with boxes of others on it. The origin is at the bottom left.
private func picture(_ w: Int, _ h: Int, _ colour: CGColor, _ boxes: [(CGRect, CGColor)] = []) -> CGImage {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for (box, colour) in [(CGRect(x: 0, y: 0, width: w, height: h), colour)] + boxes {
        ctx.setFillColor(colour)
        ctx.fill(box)
    }
    return ctx.makeImage()!
}

/// White in `box`, black elsewhere.
private func mask(_ w: Int, _ h: Int, _ box: CGRect) throws -> CGImage {
    let ctx = try Cutout.grey(w, h)
    ctx.setFillColor(gray: 1, alpha: 1)
    ctx.fill(box)
    return ctx.makeImage()!
}

/// Red, green, blue and opacity of one pixel, with the origin at the bottom left.
private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [Int] {
    let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: -x, y: -y, width: image.width, height: image.height))
    return (0..<4).map { Int(ctx.data!.load(fromByteOffset: $0, as: UInt8.self)) }
}

private func save(_ image: CGImage, to url: URL, _ type: UTType, orientation: Int = 1) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    #expect(CGImageDestinationFinalize(dest))
}

@Test func onlyTheMaskedPartStays() throws {
    let cutout = Cutout(picture(100, 60, blue)), left = try mask(100, 60, CGRect(x: 0, y: 0, width: 50, height: 60))
    let clear = try cutout.render(mask: left, on: .transparent)
    #expect(clear.width == 100 && clear.height == 60)
    #expect(pixel(clear, 20, 30) == [0, 0, 255, 255])
    #expect(pixel(clear, 80, 30) == [0, 0, 0, 0])

    let onRed = try cutout.render(mask: left, on: .colour(red))
    #expect(pixel(onRed, 20, 30) == [0, 0, 255, 255])
    #expect(pixel(onRed, 80, 30) == [255, 0, 0, 255])
}

@Test func anotherPictureFillsTheBackgroundWithoutBeingStretched() throws {
    #expect(Cutout.filling(CGRect(x: 0, y: 0, width: 100, height: 50), CGSize(width: 10, height: 10)) == CGRect(x: 0, y: -25, width: 100, height: 100))
    // Red with a green middle: filling a wide area crops the top and the bottom, so the green stays in the middle and as wide as it is high.
    let other = picture(90, 90, red, [(CGRect(x: 30, y: 30, width: 30, height: 30), green)])
    let out = try Cutout(picture(180, 90, blue)).render(mask: try mask(180, 90, CGRect(x: 0, y: 0, width: 20, height: 90)), on: .picture(other))
    #expect(pixel(out, 10, 45) == [0, 0, 255, 255])
    #expect(pixel(out, 90, 45) == [0, 255, 0, 255])
    #expect(pixel(out, 40, 45) == [255, 0, 0, 255] && pixel(out, 170, 5) == [255, 0, 0, 255])
}

@Test func theBrushErasesAndBringsBackAtAnySize() throws {
    let cutout = Cutout(picture(200, 100, blue)), all = try mask(200, 100, CGRect(x: 0, y: 0, width: 200, height: 100))
    let strokes = [Stroke(points: [CGPoint(x: 20, y: 80), CGPoint(x: 180, y: 80)], width: 20, keeps: false),
                   Stroke(points: [CGPoint(x: 100, y: 80)], width: 20, keeps: true)]
    for (w, h) in [(200, 100), (100, 50), (400, 200)] {
        let ctx = try cutout.touchedUp(all, strokes, width: w, height: h), image = ctx.makeImage()!
        func grey(_ x: Int, _ y: Int) -> Int { pixel(image, x * w / 200, y * h / 100)[0] }
        #expect(grey(50, 80) < 5 && grey(150, 80) < 5, "\(w)")      // erased near the top
        #expect(grey(100, 80) > 250, "\(w)")                        // and brought back in one place
        #expect(grey(50, 50) > 250 && grey(50, 20) > 250, "\(w)")
    }
}

@Test func theBlurHasNothingOfTheSubjectInIt() throws {
    let box = CGRect(x: 120, y: 80, width: 60, height: 40)
    let cutout = Cutout(picture(300, 200, blue, [(box, red)]))
    for amount in [0.0, 0.5, 1.0] {
        let out = try cutout.render(mask: try mask(300, 200, box), on: .blur(amount))
        #expect(pixel(out, 150, 100) == [255, 0, 0, 255], "\(amount)")
        for (x, y) in [(116, 100), (184, 100), (150, 76), (150, 124), (3, 3), (296, 196)] {
            let p = pixel(out, x, y)
            #expect(p[0] < 12 && p[2] > 243 && p[3] == 255, "\(amount) at \(x),\(y): \(p)")
        }
    }
}

@Test func aClickFindsTheSubjectUnderIt() {
    let cutout = Cutout(picture(400, 200, blue))
    // Vision's map starts at the top: subject 1 is at the top left, subject 2 at the bottom right.
    cutout.setMap([1, 1, 0, 0,
                   0, 0, 0, 2], width: 4, height: 2)
    #expect(cutout.subject(at: CGPoint(x: 0.1, y: 0.9)) == 1 && cutout.subject(at: CGPoint(x: 0.9, y: 0.1)) == 2)
    #expect(cutout.subject(at: CGPoint(x: 0.1, y: 0.1)) == nil)
    for outside in [CGPoint(x: -0.1, y: 0.5), CGPoint(x: 0.5, y: 1), CGPoint(x: 1, y: 0.5)] { #expect(cutout.subject(at: outside) == nil) }
    #expect(cutout.middles == [1: CGPoint(x: 0.25, y: 0.75), 2: CGPoint(x: 0.875, y: 0.25)])
}

@Test func phonePhotosAreReadTheRightWayUp() throws {
    let dir = try makeFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let input = dir.appending(path: "phone.jpg")
    // Stored lying down with red at the left; standing up, that side is at the top.
    save(picture(400, 200, blue, [(CGRect(x: 0, y: 0, width: 100, height: 200), red)]), to: input, .jpeg, orientation: 6)
    let image = try ImageTools.picture(input)
    #expect(image.width == 200 && image.height == 400)
    #expect(pixel(image, 100, 380)[0] > 200 && pixel(image, 100, 20)[2] > 200)
}

/// Opens a picture without a subject, brings a part of it back with the brush and saves it.
@MainActor @Test func theEditorSavesWhatTheBrushKept() async throws {
    let dir = try makeFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let input = dir.appending(path: "plain.png")
    save(picture(200, 100, blue), to: input, .png)
    let before = try Data(contentsOf: input), editor = BackgroundEditor()
    func wait(_ done: () -> Bool) async throws {
        for _ in 0..<2400 where !done() { try await Task.sleep(for: .milliseconds(50)) }
        try #require(done())
    }
    editor.open(input)
    try await wait { editor.small != nil && editor.status == nil }
    #expect(editor.subjects.isEmpty && editor.tool == .keep && !editor.touched)

    editor.beginStroke(at: CGPoint(x: 20, y: 80), width: 20)
    editor.continueStroke(to: CGPoint(x: 80, y: 80))
    editor.endStroke()
    #expect(editor.touched && editor.strokes.count == 1)
    #expect(try pixel(#require(editor.shown), 50, 80)[0] > 250)
    editor.undo()
    #expect(try !editor.touched && editor.strokes.isEmpty && pixel(#require(editor.shown), 50, 80)[0] < 5)
    editor.redo()

    let kept = try #require(editor.output).image()
    #expect(pixel(kept, 50, 80) == [0, 0, 255, 255] && pixel(kept, 50, 20) == [0, 0, 0, 0])
    editor.save()
    try await wait { !editor.touched }
    editor.colour = Color(red: 1, green: 0, blue: 0)
    editor.use(.colour)
    editor.save()
    let names = { try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() }
    try await wait { editor.status == nil }
    #expect(try names() == ["plain (new background).jpg", "plain (no background).png", "plain.png"])
    #expect(try Data(contentsOf: input) == before)
    let clear = try ImageTools.picture(dir.appending(path: "plain (no background).png"))
    #expect(pixel(clear, 50, 80) == [0, 0, 255, 255] && pixel(clear, 50, 20)[3] == 0)
    let full = pixel(try ImageTools.picture(dir.appending(path: "plain (new background).jpg")), 150, 20)
    #expect(full[0] > 240 && full[2] < 15 && full[3] == 255)
}

/// A version 7 file, as 2.0 and 2.1 wrote it: only the editors are new, and tools the user removed stay away.
@Test func upgradeAddsTheEditorsOnly() throws {
    let folder = try makeFolder(); defer { try? FileManager.default.removeItem(at: folder) }
    var old = Config.sample
    old.schema = 7
    for i in old.wheels.indices { old.wheels[i].wedges.removeAll { ["backgroundEditor", "editBackground", "fileDesk", "viewAndEdit", "autoClicker"].contains($0.params?["name"]) } }
    old.wheels.removeAll { $0.name == "Clipboard" }
    try JSONEncoder().encode(old).write(to: folder.appending(path: "wheels.json"))

    let store = ConfigStore(folder: folder)
    store.load()
    #expect(store.config.schema == Config.currentSchema && store.config.wheels.map(\.name) == old.wheels.map(\.name))
    for (before, after) in zip(old.wheels, store.config.wheels) {
        let added = after.wedges.compactMap { $0.params?["name"] }.suffix(after.wedges.count - before.wedges.count)
        #expect(Array(added) == (["Tools": ["backgroundEditor", "fileDesk"], "Images": ["editBackground"], "Actions": ["viewAndEdit"]][before.name] ?? []), "\(before.name)")
    }
}

@Test func theEditorHasItsIcon() {
    for icon in [Wedge.builtinDefaults["backgroundEditor"]?.1, Wedge.actionDefaults["editBackground"]?.1, Wedge.builtinDefaults["fileDesk"]?.1] {
        #expect(icon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) } != nil)
    }
}
