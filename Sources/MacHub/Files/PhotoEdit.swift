import CoreImage
import CoreText
import Foundation
import ImageIO
import Vision

/// Something drawn on a photo.
struct PhotoMark: Equatable {
    enum Kind: String, CaseIterable { case pen, highlight, arrow, box, oval, text, cover, blocks }
    var kind: Kind
    /// As it was seen when it was drawn, in pixels of the full picture, from the bottom left.
    var points: [CGPoint]
    /// From there to the picture as it is in the file. So a mark stays on its place, whatever is turned or straightened later.
    var place = CGAffineTransform.identity
    /// Red, green and blue from 0 to 1.
    var colour: [CGFloat] = [1, 0, 0]
    var width: CGFloat = 4
    var text = ""

    /// From the first point to the last.
    var box: CGRect {
        guard let a = points.first, let b = points.last else { return .zero }
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
    var hides: Bool { kind == .cover || kind == .blocks }

    /// Draws in pixels of the full picture as it is in the file. `picture` is what is under the marks, `scale` how much smaller than the full one.
    func draw(in ctx: CGContext, over picture: CGImage?, scale: CGFloat) {
        guard let first = points.first else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if kind == .blocks {
            var place = place
            let area = CGPath(rect: box, transform: &place)
            guard let picture, let (blocks, rect) = Self.blocks(picture, area.boundingBox, scale: scale) else { return }
            ctx.addPath(area)
            ctx.clip()
            ctx.interpolationQuality = .none
            ctx.setBlendMode(.copy)      // see-through squares would leave what is under them
            ctx.draw(blocks, in: rect)
            return
        }
        ctx.concatenate(place)
        let c = colour + [0, 0, 0]
        ctx.setStrokeColor(red: c[0], green: c[1], blue: c[2], alpha: 1)
        ctx.setFillColor(red: c[0], green: c[1], blue: c[2], alpha: 1)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        switch kind {
        case .pen, .highlight:
            if kind == .highlight { ctx.setBlendMode(.multiply); ctx.setAlpha(0.5); ctx.setLineWidth(width * 5); ctx.beginTransparencyLayer(auxiliaryInfo: nil) }
            ctx.move(to: first)
            for p in points.dropFirst() { ctx.addLine(to: p) }
            if points.count == 1 { ctx.addLine(to: first) }
            ctx.strokePath()
            if kind == .highlight { ctx.endTransparencyLayer() }
        case .arrow:
            let end = points.last!, length = hypot(end.x - first.x, end.y - first.y)
            guard length > 0 else { return }
            let head = min(width * 5, length), dx = (end.x - first.x) / length, dy = (end.y - first.y) / length
            let neck = CGPoint(x: end.x - dx * head, y: end.y - dy * head)
            ctx.move(to: first)
            ctx.addLine(to: neck)
            ctx.strokePath()
            ctx.move(to: end)
            ctx.addLine(to: CGPoint(x: neck.x - dy * head * 0.5, y: neck.y + dx * head * 0.5))
            ctx.addLine(to: CGPoint(x: neck.x + dy * head * 0.5, y: neck.y - dx * head * 0.5))
            ctx.closePath()
            ctx.fillPath()
        case .box: ctx.stroke(box)
        case .oval: ctx.strokeEllipse(in: box)
        case .cover:
            ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            ctx.setShouldAntialias(false)
            ctx.fill(box)
        case .text:
            let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, width * 7, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, width * 7, nil)
            let look = [kCTFontAttributeName: font, kCTForegroundColorFromContextAttributeName: true] as [CFString: Any]
            for (i, line) in text.components(separatedBy: "\n").enumerated() {
                guard let s = CFAttributedStringCreate(nil, line as CFString, look as CFDictionary) else { continue }
                ctx.textMatrix = .identity
                ctx.textPosition = CGPoint(x: first.x, y: first.y - CGFloat(i) * width * 8.5)
                CTLineDraw(CTLineCreateWithAttributedString(s), ctx)
            }
        case .blocks: break
        }
    }

    /// Large squares of one colour each. They are few on purpose: small ones can be worked back to the words under them.
    private static func blocks(_ picture: CGImage, _ area: CGRect, scale: CGFloat) -> (CGImage, CGRect)? {
        let all = CGRect(x: 0, y: 0, width: picture.width, height: picture.height)
        let part = area.applying(CGAffineTransform(scaleX: scale, y: scale)).integral.intersection(all)
        guard part.width >= 1, part.height >= 1 else { return nil }
        let side = max(min(part.width, part.height) / 3, max(all.width, all.height) / 60)
        let columns = max(1, Int((part.width / side).rounded())), rows = max(1, Int((part.height / side).rounded()))
        // Each square is the mean of what is under it.
        guard let cut = picture.cropping(to: CGRect(x: part.minX, y: all.height - part.maxY, width: part.width, height: part.height)),
              let ctx = CGContext(data: nil, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cut, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        return ctx.makeImage().map { ($0, part.applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))) }
    }
}

/// Everything that is done to a photo. The picture itself never changes, so each part can be taken back.
struct PhotoEdit: Equatable {
    enum Filter: String, CaseIterable {
        case none = "None", vivid = "Vivid", mono = "Mono", noir = "Noir", sepia = "Sepia", fade = "Fade", chrome = "Chrome", instant = "Instant", process = "Cool", transfer = "Warm"
        fileprivate var name: String? {
            switch self {
            case .none, .vivid: nil
            case .mono: "CIPhotoEffectMono"
            case .noir: "CIPhotoEffectNoir"
            case .sepia: "CISepiaTone"
            case .fade: "CIPhotoEffectFade"
            case .chrome: "CIPhotoEffectChrome"
            case .instant: "CIPhotoEffectInstant"
            case .process: "CIPhotoEffectProcess"
            case .transfer: "CIPhotoEffectTransfer"
            }
        }
    }

    /// Quarter turns to the right, then mirrored, then straightened.
    var turns = 0
    var mirrored = false
    var angle = 0.0
    /// The part that stays, from 0 to 1 of the turned picture, from the bottom left.
    var crop = Self.whole
    /// All from -1 to 1, and sharpness from 0.
    var light = 0.0, contrast = 0.0, colour = 0.0, warmth = 0.0, shadows = 0.0, sharpness = 0.0
    var filter = Filter.none
    var background = PhotoBackground()
    var marks: [PhotoMark] = []

    static let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
    static let failure = Converter.Failure(message: "The picture is too big to work on")

    // MARK: Turning

    mutating func turnRight() {
        turns = (turns + (mirrored ? 3 : 1)) % 4
        crop = CGRect(x: crop.minY, y: 1 - crop.maxX, width: crop.height, height: crop.width)
    }
    mutating func turnLeft() { for _ in 0..<3 { turnRight() } }
    mutating func mirror() {
        mirrored.toggle()
        angle = -angle
        crop.origin.x = 1 - crop.maxX
    }

    /// From a pixel of the picture to one of the view of it, which is as large as the turned picture.
    func geometry(_ size: CGSize) -> (map: CGAffineTransform, size: CGSize) {
        let out = turns.isMultiple(of: 2) ? size : CGSize(width: size.height, height: size.width)
        // Whole numbers, so that a turned picture stays sharp.
        let quarter = [CGAffineTransform.identity, CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0),
                       CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 0, ty: 0), CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)][((turns % 4) + 4) % 4]
        var t = CGAffineTransform(translationX: -size.width / 2, y: -size.height / 2).concatenating(quarter)
        if mirrored { t = t.concatenating(CGAffineTransform(scaleX: -1, y: 1)) }
        if angle != 0 {
            // Enlarged until no corner is empty.
            let a = angle * .pi / 180, zoom = cos(abs(a)) + sin(abs(a)) * max(out.width / out.height, out.height / out.width)
            t = t.concatenating(CGAffineTransform(rotationAngle: -a)).concatenating(CGAffineTransform(scaleX: zoom, y: zoom))
        }
        return (t.concatenating(CGAffineTransform(translationX: out.width / 2, y: out.height / 2)), out)
    }

    // MARK: Drawing

    private static let engine = CIContext()

    private static func space(_ cg: CGImage) -> CGColorSpace {
        if let s = cg.colorSpace, s.model == .rgb, s.supportsOutput, !CGColorSpaceUsesExtendedRange(s) { return s }
        return CGColorSpace(name: CGColorSpace.sRGB)!
    }

    static func hasAlpha(_ image: CGImage) -> Bool { [.first, .last, .premultipliedFirst, .premultipliedLast].contains(image.alphaInfo) }

    private var changesColour: Bool { [light, contrast, colour, warmth, shadows, sharpness].contains { $0 != 0 } || filter != .none }

    private func coloured(_ picture: CGImage) throws -> CGImage {
        guard changesColour else { return picture }
        let input = CIImage(cgImage: picture)
        var i = input
        if light != 0 { i = i.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: light * 2]) }
        if shadows != 0 { i = i.applyingFilter("CIHighlightShadowAdjust", parameters: ["inputShadowAmount": shadows, "inputRadius": Double(max(picture.width, picture.height)) / 100]) }
        if warmth != 0 {
            i = i.applyingFilter("CITemperatureAndTint", parameters: ["inputNeutral": CIVector(x: 6500 + warmth * 2500, y: 0), "inputTargetNeutral": CIVector(x: 6500, y: 0)])
        }
        let saturation = 1 + colour + (filter == .vivid ? 0.35 : 0), contrast = 1 + contrast * 0.5 + (filter == .vivid ? 0.08 : 0)
        if saturation != 1 || contrast != 1 { i = i.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: max(0, saturation), kCIInputContrastKey: contrast]) }
        if let name = filter.name { i = i.applyingFilter(name, parameters: name == "CISepiaTone" ? [kCIInputIntensityKey: 0.8] : [:]) }
        if sharpness > 0 {
            i = i.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [kCIInputRadiusKey: max(1, Double(max(picture.width, picture.height)) / 1000), kCIInputIntensityKey: sharpness * 1.5])
        }
        guard let cg = Self.engine.createCGImage(i, from: input.extent, format: .RGBA8, colorSpace: Self.space(picture)) else { throw Self.failure }
        return cg
    }

    private static func canvas(_ width: Int, _ height: Int, like picture: CGImage) throws -> CGContext {
        let alpha: CGImageAlphaInfo = hasAlpha(picture) ? .premultipliedLast : .noneSkipLast
        guard width > 0, height > 0, let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space(picture), bitmapInfo: alpha.rawValue) else { throw failure }
        ctx.interpolationQuality = .high
        return ctx
    }

    /// The finished picture. `picture` may be smaller than the `full` size, which is what the marks are measured in.
    /// `cut` takes the background away. It gets the changed colours, so that a new background keeps the colour that was chosen for it.
    func render(_ picture: CGImage, full: CGSize, cropped: Bool = true, cut: ((CGImage) throws -> CGImage)? = nil) throws -> CGImage {
        let scale = CGFloat(picture.width) / full.width
        let coloured = try cut.map { try $0(try self.coloured(picture)) } ?? self.coloured(picture), frame = CGRect(origin: .zero, size: full)
        let like = cut == nil ? picture : coloured      // a photo without its background is see-through, also when the file can't be
        var marked = coloured
        if !marks.isEmpty {
            let ctx = try Self.canvas(picture.width, picture.height, like: like)
            ctx.draw(coloured, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
            ctx.scaleBy(x: scale, y: scale)
            // Blocks are made of what is there by then, with the marks before them.
            for mark in marks { mark.draw(in: ctx, over: mark.kind == .blocks ? ctx.makeImage() : nil, scale: scale) }
            guard let made = ctx.makeImage() else { throw Self.failure }
            marked = made
        }
        let (map, size) = geometry(full), crop = cropped ? crop : Self.whole
        if map == .identity, crop == Self.whole { return marked }
        let part = CGRect(x: (crop.minX * size.width * scale).rounded(), y: (crop.minY * size.height * scale).rounded(),
                          width: max(1, (crop.width * size.width * scale).rounded()), height: max(1, (crop.height * size.height * scale).rounded()))
        let ctx = try Self.canvas(Int(part.width), Int(part.height), like: like)
        if angle == 0, scale == 1 { ctx.interpolationQuality = .none }      // only whole pixels move
        ctx.translateBy(x: -part.minX, y: -part.minY)
        ctx.scaleBy(x: scale, y: scale)
        ctx.concatenate(map)
        ctx.draw(marked, in: frame)
        guard let out = ctx.makeImage() else { throw Self.failure }
        return out
    }

    // MARK: Finding what to hide

    /// Marks over every face, or every line of words.
    static func find(_ what: VNImageBasedRequest, in picture: CGImage, full: CGSize, as kind: PhotoMark.Kind) throws -> [PhotoMark] {
        try VNImageRequestHandler(cgImage: picture).perform([what])
        return (what.results ?? []).compactMap { ($0 as? VNDetectedObjectObservation)?.boundingBox }.map { box in
            let r = CGRect(x: box.minX * full.width, y: box.minY * full.height, width: box.width * full.width, height: box.height * full.height)
            let more = min(r.width, r.height) * 0.15, area = r.insetBy(dx: -more, dy: -more).intersection(CGRect(origin: .zero, size: full))
            return PhotoMark(kind: kind, points: [area.origin, CGPoint(x: area.maxX, y: area.maxY)])
        }
    }

    // MARK: Saving

    /// Writes the picture in the format of its name, with the date and the camera of the original, but without its small preview: that would still show what was cut off or hidden.
    static func write(_ picture: CGImage, like original: URL, to out: URL) throws {
        let target = Converter.normalize(out.pathExtension)
        guard let type = Converter.imageType(for: target), !["ico", "icns"].contains(target) else { _ = try Converter.save(picture, as: target, to: out); return }
        var info: [CFString: Any] = [:]
        if let src = CGImageSourceCreateWithURL(original as CFURL, nil), let old = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] { info[key] = old[key] }
            for key in [kCGImagePropertyExifPixelXDimension, kCGImagePropertyExifPixelYDimension, kCGImagePropertyExifSubjectArea, kCGImagePropertyExifMakerNote] {
                info[kCGImagePropertyExifDictionary] = (info[kCGImagePropertyExifDictionary] as? [CFString: Any])?.filter { $0.key != key }
            }
            info[kCGImagePropertyTIFFDictionary] = (info[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?.filter { $0.key != kCGImagePropertyTIFFOrientation }
        }
        info[kCGImagePropertyOrientation] = 1
        info[kCGImageDestinationLossyCompressionQuality] = 0.92
        info[kCGImageDestinationEmbedThumbnail] = false
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, type.identifier as CFString, 1, nil) else { throw Converter.Failure(message: "This Mac can't write \(out.pathExtension)") }
        CGImageDestinationAddImage(dest, picture, info as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw Converter.Failure(message: "Couldn't write \(out.lastPathComponent)") }
    }
}
