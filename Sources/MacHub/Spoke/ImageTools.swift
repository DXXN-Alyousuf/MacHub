import Foundation
import ImageIO

/// Resize, compress and location removal for one image. Each writes a new file beside the original.
enum ImageTools {
    static func resize(_ input: URL, to size: String) throws -> URL {
        let src = try still(input)
        let side = longestSide(src)
        let text = size.trimmingCharacters(in: .whitespaces)
        let bad = Converter.Failure(message: "“\(size)” isn't a size. Use 50% or 1920")
        let target: Int
        if text.hasSuffix("%") {
            guard let p = Int(text.dropLast()), (1...100).contains(p) else { throw bad }
            target = max(1, side * p / 100)
        } else {
            guard let px = Int(text), px > 0 else { throw bad }
            target = px
        }
        guard target < side else { throw Converter.Failure(message: "\(input.lastPathComponent) is already that small") }
        let (type, ext) = outputType(src, input)
        let out = Converter.uniqueURL(dir: input.deletingLastPathComponent(), base: baseName(input) + " (resized)", ext: ext)
        try encode(try upright(src, side: target), uti: type, to: out, quality: 0.9)
        return out
    }

    static func compress(_ input: URL) throws -> URL {
        let src = try still(input)
        let full = try upright(src, side: longestSide(src))
        let uti = CGImageSourceGetType(src) as String? ?? ""
        let (type, ext) = ["public.jpeg", "public.heic"].contains(uti) ? (uti, input.pathExtension)
            : hasAlpha(full) ? ("public.heic", "heic") : ("public.jpeg", "jpg")
        let out = Converter.uniqueURL(dir: input.deletingLastPathComponent(), base: baseName(input) + " (smaller)", ext: ext)
        try encode(full, uti: type, to: out, quality: 0.6)
        guard fileSize(out) < fileSize(input) else {
            try? FileManager.default.removeItem(at: out)
            throw Converter.Failure(message: "\(input.lastPathComponent) is already small")
        }
        return out
    }

    static func removeLocation(_ input: URL) throws -> URL {
        let src = try source(input)
        guard containsLocation(src) else { throw Converter.Failure(message: "\(input.lastPathComponent) has no location in it") }
        let out = Converter.uniqueURL(dir: input.deletingLastPathComponent(), base: baseName(input) + " (no location)", ext: input.pathExtension)
        // The copy keeps the pixels as they are. Re-encoding is the fallback if the copy leaves a location behind,
        // but it saves one picture only.
        let several = CGImageSourceGetCount(src) > 1
        for attempt in several ? [copyWithoutLocation] : [copyWithoutLocation, reencodeWithoutLocation] {
            if attempt(src, out), !fileHasLocation(out) { return out }
            try? FileManager.default.removeItem(at: out)
        }
        throw Converter.Failure(message: "Couldn't remove the location from \(input.lastPathComponent)" + (several ? ": it has more than one picture in it" : ""))
    }

    // MARK: Reading

    /// The first picture in a file at full size, turned the right way up.
    static func picture(_ input: URL) throws -> CGImage {
        let src = try source(input)
        return try upright(src, side: longestSide(src))
    }

    private static func source(_ input: URL) throws -> CGImageSource {
        guard let src = CGImageSourceCreateWithURL(input as CFURL, nil), CGImageSourceGetCount(src) > 0,
              CGImageSourceCreateImageAtIndex(src, 0, nil) != nil else {
            throw Converter.Failure(message: "\(input.lastPathComponent) isn't an image")
        }
        try Converter.checkSize(src, input.lastPathComponent)
        return src
    }

    private static func still(_ input: URL) throws -> CGImageSource {
        let src = try source(input)
        guard CGImageSourceGetCount(src) == 1 else {
            throw Converter.Failure(message: "\(input.lastPathComponent) has more than one picture in it, so it was left alone")
        }
        return src
    }

    private static func longestSide(_ src: CGImageSource) -> Int {
        let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        return max((p?[kCGImagePropertyPixelWidth] as? Int) ?? 0, (p?[kCGImagePropertyPixelHeight] as? Int) ?? 0)
    }

    /// The input's own format when ImageIO can write it, else PNG.
    private static func outputType(_ src: CGImageSource, _ input: URL) -> (String, String) {
        let uti = CGImageSourceGetType(src) as String? ?? "public.png"
        let writable = ((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []).contains(uti)
        return writable ? (uti, input.pathExtension) : ("public.png", "png")
    }

    private static func baseName(_ url: URL) -> String { url.deletingPathExtension().lastPathComponent }

    private static func fileSize(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0
    }

    private static func hasAlpha(_ image: CGImage) -> Bool {
        [CGImageAlphaInfo.first, .last, .premultipliedFirst, .premultipliedLast].contains(image.alphaInfo)
    }

    /// The picture turned the right way up (EXIF orientation applied), at most `side` pixels on its longest edge.
    private static func upright(_ src: CGImageSource, side: Int) throws -> CGImage {
        let opts = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts) else {
            throw Converter.Failure(message: "Couldn't read the image")
        }
        return cg
    }

    // MARK: Writing

    /// No orientation or metadata is passed on, so the picture is written upright with no old orientation tag.
    static func encode(_ image: CGImage, uti: String, to out: URL, quality: Double) throws {
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, uti as CFString, 1, nil) else {
            throw Converter.Failure(message: "This Mac can't write \(out.pathExtension)")
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: out)
            throw Converter.Failure(message: "Couldn't write \(out.lastPathComponent)")
        }
    }

    private static func copyWithoutLocation(_ src: CGImageSource, _ out: URL) -> Bool {
        guard let type = CGImageSourceGetType(src),
              let dest = CGImageDestinationCreateWithURL(out as CFURL, type, 1, nil) else { return false }
        // Without its own metadata passed along, a JPEG would lose the date, the camera and the rotation too.
        var opts: [CFString: Any] = [kCGImageMetadataShouldExcludeGPS: true]
        opts[kCGImageDestinationMetadata] = metadataWithoutLocation(src)
        return CGImageDestinationCopyImageSource(dest, src, opts as CFDictionary, nil)      // this also saves; finalizing would fail
    }

    private static func reencodeWithoutLocation(_ src: CGImageSource, _ out: URL) -> Bool {
        guard let type = CGImageSourceGetType(src), let cg = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let dest = CGImageDestinationCreateWithURL(out as CFURL, type, 1, nil) else { return false }
        var props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]) ?? [:]
        props[kCGImagePropertyGPSDictionary] = nil
        props[kCGImagePropertyIPTCDictionary] = (props[kCGImagePropertyIPTCDictionary] as? [CFString: Any])?.filter { !placeFields.contains($0.key) }
        if let md = metadataWithoutLocation(src) {
            CGImageDestinationAddImageAndMetadata(dest, cg, md, props as CFDictionary)
        } else {
            CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        }
        return CGImageDestinationFinalize(dest)
    }

    // MARK: Location checks

    /// Where a photo can say in words where it was taken: the older IPTC fields and the newer XMP tags.
    private static let placeFields: Set<CFString> = [
        kCGImagePropertyIPTCCity, kCGImagePropertyIPTCSubLocation, kCGImagePropertyIPTCProvinceState, kCGImagePropertyIPTCCountryPrimaryLocationCode,
        kCGImagePropertyIPTCCountryPrimaryLocationName, kCGImagePropertyIPTCContentLocationCode, kCGImagePropertyIPTCContentLocationName,
    ]
    private static let placeTags: Set<String> = ["City", "State", "Country", "CountryCode", "Location", "LocationCreated", "LocationShown"]

    /// True when any picture in the file has coordinates or a place name.
    private static func containsLocation(_ src: CGImageSource) -> Bool {
        (0..<CGImageSourceGetCount(src)).contains { i in
            let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
            let iptc = props?[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
            return props?[kCGImagePropertyGPSDictionary] != nil || !placeFields.isDisjoint(with: iptc.keys)
                || CGImageSourceCopyMetadataAtIndex(src, i, nil).map { !locationPaths($0).isEmpty } ?? false
        }
    }

    /// True when the file can't be read back, so a failed write is never mistaken for a clean one.
    private static func fileHasLocation(_ url: URL) -> Bool {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0 else { return true }
        return containsLocation(src)
    }

    private static func metadataWithoutLocation(_ src: CGImageSource) -> CGImageMetadata? {
        guard let md = CGImageSourceCopyMetadataAtIndex(src, 0, nil).flatMap(CGImageMetadataCreateMutableCopy) else { return nil }
        for path in locationPaths(md) { _ = CGImageMetadataRemoveTagWithPath(md, nil, path) }
        return md
    }

    /// XMP tags with coordinates (names starting with GPS, or Gps as drones write it) or a place name, in any namespace.
    private static func locationPaths(_ md: CGImageMetadata) -> [CFString] {
        var paths: [CFString] = []
        CGImageMetadataEnumerateTagsUsingBlock(md, nil, nil) { path, tag in
            let name = CGImageMetadataTagCopyName(tag) as String? ?? ""
            if name.lowercased().hasPrefix("gps") || placeTags.contains(name) { paths.append(path) }
            return true
        }
        return paths
    }
}
