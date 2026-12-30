import Accelerate
import AppKit
import CoreImage
import Vision

/// Cuts the subject out of an image with Vision's foreground mask (macOS 14+). Writes "<name> (no background).png".
/// This is the one-click action; BackgroundEditor is the window. Both use Cutout.
enum BackgroundRemoval {
    static func remove(_ input: URL) throws -> URL {
        let cutout = Cutout(try ImageTools.picture(input))
        try cutout.findSubjects()
        guard !cutout.subjects.isEmpty else { throw Converter.Failure(message: "No subject found in \(input.lastPathComponent)") }
        return try save(try cutout.render(mask: try cutout.mask(of: cutout.subjects), on: .transparent), clear: true, beside: input)
    }

    /// See-through pictures need PNG. A picture with a new background has nothing see-through, and as JPEG it is many times smaller.
    static func format(clear: Bool) -> (uti: String, ext: String) { clear ? ("public.png", "png") : ("public.jpeg", "jpg") }

    static func name(_ base: String, clear: Bool) -> String { base + (clear ? " (no background)" : " (new background)") }

    static func save(_ image: CGImage, clear: Bool, beside input: URL) throws -> URL {
        let (uti, ext) = format(clear: clear)
        let out = Converter.uniqueURL(dir: input.deletingLastPathComponent(),
                                      base: name(input.deletingPathExtension().lastPathComponent, clear: clear), ext: ext)
        try ImageTools.encode(image, uti: uti, to: out, quality: 0.92)
        return out
    }
}

/// One brush stroke, in pixels of the picture with the origin at the bottom left, so it fits every size the picture is drawn at.
struct Stroke {
    var points: [CGPoint]
    var width: CGFloat
    /// Brings the picture back; otherwise it erases.
    var keeps: Bool
}

/// What goes behind the subject.
enum Backdrop {
    case transparent
    case colour(CGColor)
    /// The picture's own background, out of focus: 0 is a little, 1 is a lot.
    case blur(Double)
    case picture(CGImage)

    var isClear: Bool { if case .transparent = self { true } else { false } }
}

/// One picture with the subjects Vision found in it. Masks are grey pictures: white stays, black goes.
/// Vision's part (`findSubjects` and `mask`) is not thread-safe: the editor calls it from one queue. The rest only reads the picture.
final class Cutout {
    let picture: CGImage
    private(set) var subjects = IndexSet()
    /// Where the number of each subject goes: its middle, from 0 to 1, with the origin at the bottom left.
    private(set) var middles: [Int: CGPoint] = [:]

    private var handler: VNImageRequestHandler?
    private var found: VNInstanceMaskObservation?
    /// Vision's small map of the picture: each byte is the number of the subject there, and 0 is background. The first row is the top.
    private var map: (bytes: [UInt8], width: Int, height: Int)?

    init(_ picture: CGImage) { self.picture = picture }

    var size: CGSize { CGSize(width: picture.width, height: picture.height) }

    func findSubjects() throws {
        let handler = VNImageRequestHandler(cgImage: picture, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let result = request.results?.first, !result.allInstances.isEmpty else { return }
        self.handler = handler
        found = result
        subjects = result.allInstances
        readMap(result.instanceMask)
    }

    private func readMap(_ buffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent8, let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer), row = CVPixelBufferGetBytesPerRow(buffer)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(width * height)
        for y in 0..<height { bytes += UnsafeRawBufferPointer(start: base + y * row, count: width) }
        setMap(bytes, width: width, height: height)
    }

    func setMap(_ bytes: [UInt8], width: Int, height: Int) {
        map = (bytes, width, height)
        var sums: [Int: (x: Int, y: Int, n: Int)] = [:]
        for y in 0..<height {
            for x in 0..<width where bytes[y * width + x] != 0 {
                let id = Int(bytes[y * width + x]), sum = sums[id] ?? (0, 0, 0)
                sums[id] = (sum.x + x, sum.y + y, sum.n + 1)
            }
        }
        middles = sums.mapValues { sum in
            CGPoint(x: (Double(sum.x) / Double(sum.n) + 0.5) / Double(width), y: 1 - (Double(sum.y) / Double(sum.n) + 0.5) / Double(height))
        }
    }

    /// The subject at a point of the picture (0 to 1, origin at the bottom left), or nil on the background.
    func subject(at point: CGPoint) -> Int? {
        guard let map, (0..<1).contains(point.x), (0..<1).contains(point.y) else { return nil }
        let x = Int(point.x * Double(map.width)), y = min(map.height - 1, Int((1 - point.y) * Double(map.height)))
        let id = Int(map.bytes[y * map.width + x])
        return id == 0 ? nil : id
    }

    // MARK: Masks

    /// White where the chosen subjects are, with soft edges. As large as the picture.
    func mask(of chosen: IndexSet) throws -> CGImage {
        guard let found, let handler, !chosen.isEmpty else { return try Self.grey(picture.width, picture.height).image() }
        let buffer = try found.generateScaledMaskForImage(forInstances: chosen, from: handler)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let mask = try Self.grey(width, height)
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent32Float else { throw Self.failure }
        var from = vImage_Buffer(data: CVPixelBufferGetBaseAddress(buffer), height: vImagePixelCount(height), width: vImagePixelCount(width),
                                 rowBytes: CVPixelBufferGetBytesPerRow(buffer))
        var to = vImage_Buffer(data: mask.data, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: mask.bytesPerRow)
        guard vImageConvert_PlanarFtoPlanar8(&from, &to, 1, 0, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { throw Self.failure }
        return try mask.image()
    }

    /// `mask` with the brush strokes on top, drawn `width` by `height` pixels large. More strokes can be added with `draw`.
    func touchedUp(_ mask: CGImage, _ strokes: [Stroke], width: Int, height: Int) throws -> CGContext {
        let ctx = try Self.grey(width, height)
        ctx.interpolationQuality = .high
        ctx.draw(mask, in: CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
        for stroke in strokes { Self.draw(stroke, in: ctx) }
        return ctx
    }

    static func draw(_ stroke: Stroke, in ctx: CGContext) {
        guard let first = stroke.points.first else { return }
        let grey: CGFloat = stroke.keeps ? 1 : 0, r = stroke.width / 2
        ctx.setFillColor(gray: grey, alpha: 1)
        ctx.fillEllipse(in: CGRect(x: first.x - r, y: first.y - r, width: stroke.width, height: stroke.width))
        guard stroke.points.count > 1 else { return }
        ctx.setStrokeColor(gray: grey, alpha: 1)
        ctx.setLineWidth(stroke.width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addLines(between: stroke.points)
        ctx.strokePath()
    }

    // MARK: Pictures

    /// The finished picture at full size.
    func render(mask: CGImage, on backdrop: Backdrop) throws -> CGImage {
        let ctx = try canvas(picture.width, picture.height), all = CGRect(origin: .zero, size: size)
        try paint(backdrop, mask: mask, in: ctx, all)
        ctx.clip(to: all, mask: mask)
        ctx.draw(picture, in: all)
        return try ctx.image()
    }

    /// The picture at most `side` pixels large, for the screen.
    func small(_ side: Int) throws -> CGImage {
        let scale = min(1, CGFloat(side) / max(size.width, size.height))
        guard scale < 1 else { return picture }
        let ctx = try canvas(max(1, Int(size.width * scale)), max(1, Int(size.height * scale)))
        ctx.interpolationQuality = .high
        ctx.draw(picture, in: CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        return try ctx.image()
    }

    /// Only the new background, as large as `mask`, or nil when there is none.
    func backdrop(_ backdrop: Backdrop, mask: CGImage) throws -> CGImage? {
        if backdrop.isClear { return nil }
        let ctx = try canvas(mask.width, mask.height)
        try paint(backdrop, mask: mask, in: ctx, CGRect(x: 0, y: 0, width: mask.width, height: mask.height))
        return try ctx.image()
    }

    private func paint(_ backdrop: Backdrop, mask: CGImage, in ctx: CGContext, _ all: CGRect) throws {
        switch backdrop {
        case .transparent: break
        case .colour(let colour):
            ctx.setFillColor(colour)
            ctx.fill(all)
        case .blur(let amount):
            // Out of focus means fewer details, so a smaller picture is enough, and much faster.
            let small = try small(1600)
            guard let blurred = Self.blurred(small, without: mask, amount: amount) else { throw Self.failure }
            ctx.interpolationQuality = .high
            ctx.draw(blurred, in: all)
        case .picture(let other):
            ctx.setFillColor(gray: 1, alpha: 1)      // behind a picture that is see-through itself
            ctx.fill(all)
            ctx.interpolationQuality = .high
            ctx.saveGState()
            ctx.clip(to: all)
            ctx.draw(other, in: Self.filling(all, CGSize(width: other.width, height: other.height)))
            ctx.restoreGState()
        }
    }

    /// The smallest place for a picture of `size` that covers `area`, centred.
    static func filling(_ area: CGRect, _ size: CGSize) -> CGRect {
        let scale = max(area.width / size.width, area.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: area.midX - w / 2, y: area.midY - h / 2, width: w, height: h)
    }

    /// Blurs what is around the subject. The subject is taken out first, or its colours would glow around it.
    static func blurred(_ picture: CGImage, without mask: CGImage, amount: Double) -> CGImage? {
        let image = CIImage(cgImage: picture), all = image.extent
        // Without a colour space: these are amounts, not greys to be corrected for a screen.
        let hidden = CIImage(cgImage: mask, options: [.colorSpace: NSNull()])
            .transformed(by: CGAffineTransform(scaleX: all.width / CGFloat(mask.width), y: all.height / CGFloat(mask.height)))
        let rest = CIImage(color: .clear).cropped(to: all)
            .applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: hidden])
        let sigma = max(all.width, all.height) * (0.004 + 0.036 * min(max(amount, 0), 1))
        // Next to the subject the blur has only half the light. Dividing by the opacity gives it back.
        let result = rest.clampedToExtent().applyingGaussianBlur(sigma: sigma).unpremultiplyingAlpha().settingAlphaOne(in: all).cropped(to: all)
        return CIContext().createCGImage(result, from: all, format: .RGBA8, colorSpace: Self.space(of: picture))
    }

    // MARK: Drawing areas

    static let failure = Converter.Failure(message: "Couldn't draw the cut-out")

    /// All black.
    static func grey(_ width: Int, _ height: Int) throws -> CGContext {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw failure }
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx
    }

    /// The picture's own colours, so a photo with wide colours keeps them.
    private static func space(of picture: CGImage) -> CGColorSpace {
        if let own = picture.colorSpace, own.model == .rgb, own.supportsOutput { return own }
        return CGColorSpace(name: CGColorSpace.sRGB)!
    }

    /// Empty and see-through.
    private func canvas(_ width: Int, _ height: Int) throws -> CGContext {
        for space in [Self.space(of: picture), CGColorSpace(name: CGColorSpace.sRGB)!] {
            if let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) { return ctx }
        }
        throw Self.failure
    }
}

extension CGContext {
    fileprivate func image() throws -> CGImage {
        guard let image = makeImage() else { throw Cutout.failure }
        return image
    }
}
