import AppKit
import Testing
import Vision
@testable import MacHub

@Test func textInAPictureIsReadLineByLine() throws {
    let picture = NSImage(size: NSSize(width: 700, height: 220), flipped: false) { rect in
        NSColor.white.setFill(); rect.fill()
        for (i, line) in ["Meeting at 14:30", "Bring the blue folder"].enumerated() {
            (line as NSString).draw(at: NSPoint(x: 30, y: 130 - 80 * i), withAttributes: [.font: NSFont.systemFont(ofSize: 44), .foregroundColor: NSColor.black])
        }
        return true
    }
    let image = try #require(picture.cgImage(forProposedRect: nil, context: nil, hints: nil))
    #expect(try readText(VNImageRequestHandler(cgImage: image)) == "Meeting at 14:30\nBring the blue folder")
    let blank = try #require(image.cropping(to: CGRect(x: 0, y: 0, width: 200, height: 10)))
    #expect(try readText(VNImageRequestHandler(cgImage: blank)) == nil)
}

@Test func progressSaysWhichFileAndHowFar() {
    #expect(ActionRunner.progressText("clip.mov", index: 0, of: 1, part: 0.434) == "clip.mov · 43%")
    #expect(ActionRunner.progressText("clip.mov", index: 1, of: 5, part: nil) == "2 of 5 · clip.mov")
    #expect(ActionRunner.progressText(String(repeating: "a", count: 90) + ".mov", index: 0, of: 1, part: 2) == String(repeating: "a", count: 24) + "…" + String(repeating: "a", count: 8) + ".mov · 100%")
}
