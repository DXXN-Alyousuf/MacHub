import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import MacHub

private func makeFolder() -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "imagetools-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// Blue, with a red square in the top-left corner of the stored pixels when `marker` is set.
private func picture(_ w: Int, _ h: Int, marker: Bool = false) -> CGImage {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    if marker {
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: h - 40, width: 40, height: 40))   // CG's origin is bottom-left, so this is the top-left
    }
    return ctx.makeImage()!
}

/// Random pixels, so the file can't shrink by itself. With `alpha`, the left half is fully transparent.
private func noise(_ w: Int, _ h: Int, alpha: Bool) -> CGImage {
    var bytes = (0..<(w * h * 4)).map { _ in UInt8.random(in: 0...255) }
    if alpha {
        for p in 0..<(w * h) {
            if p % w < w / 2 { for c in 0..<4 { bytes[p * 4 + c] = 0 } } else { bytes[p * 4 + 3] = 255 }
        }
    }
    let info = alpha ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast
    return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: info.rawValue),
                   provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false,
                   intent: .defaultIntent)!
}

private func gpsProps() -> [CFString: Any] {
    [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 51.5, kCGImagePropertyGPSLatitudeRef: "N",
                                     kCGImagePropertyGPSLongitude: 0.12, kCGImagePropertyGPSLongitudeRef: "W"],
     kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2024:05:01 12:00:00"]]
}

private func gpsXMP() -> CGImageMetadata {
    let md = CGImageMetadataCreateMutable()
    let tag = CGImageMetadataTagCreate(kCGImageMetadataNamespaceExif, kCGImageMetadataPrefixExif,
                                       "GPSLatitude" as CFString, .string, "51.5 N" as CFString)!
    CGImageMetadataSetTagWithPath(md, nil, "exif:GPSLatitude" as CFString, tag)
    return md
}

private func save(_ image: CGImage, to url: URL, type: UTType, props: [CFString: Any] = [:], metadata: CGImageMetadata? = nil) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
    if let metadata {
        CGImageDestinationAddImageAndMetadata(dest, image, metadata, props as CFDictionary)
    } else {
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
    }
    #expect(CGImageDestinationFinalize(dest))
}

private func props(_ url: URL) -> [CFString: Any] {
    (CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(url as CFURL, nil)!, 0, nil) as? [CFString: Any]) ?? [:]
}

private func hasXMPGPS(_ url: URL) -> Bool {
    let src = CGImageSourceCreateWithURL(url as CFURL, nil)!
    guard let md = CGImageSourceCopyMetadataAtIndex(src, 0, nil) else { return false }
    var found = false
    CGImageMetadataEnumerateTagsUsingBlock(md, nil, nil) { _, tag in
        if (CGImageMetadataTagCopyName(tag) as String?)?.hasPrefix("GPS") == true { found = true }
        return true
    }
    return found
}

private func hasGPS(_ url: URL) -> Bool {
    props(url)[kCGImagePropertyGPSDictionary] != nil || hasXMPGPS(url)
}

/// The RGBA of one pixel, x from the left and y from the top.
private func pixel(_ url: URL, _ x: Int, _ y: Int) -> [Int] {
    let img = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(url as CFURL, nil)!, 0, nil)!
    let w = img.width, h = img.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    bytes.withUnsafeMutableBytes { buf in
        let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    let i = (y * w + x) * 4
    return bytes[i..<i + 4].map(Int.init)
}

/// The failure message, or nil when the call worked.
private func failure(_ body: () throws -> URL) -> String? {
    do { _ = try body(); return nil } catch let e as Converter.Failure { return e.message } catch { return "\(error)" }
}

private func size(_ url: URL) -> Int {
    ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0
}

@Test func percentAndPixelResizeGiveTheRightSize() throws {
    let dir = makeFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let input = dir.appending(path: "wide.png")
    save(picture(400, 200), to: input, type: .png)

    let half = try ImageTools.resize(input, to: "50%")
    #expect(half.lastPathComponent == "wide (resized).png")
    #expect(props(half)[kCGImagePropertyPixelWidth] as? Int == 200)
    #expect(props(half)[kCGImagePropertyPixelHeight] as? Int == 100)

    let px = try ImageTools.resize(input, to: "100")
    #expect(props(px)[kCGImagePropertyPixelWidth] as? Int == 100)
    #expect(props(px)[kCGImagePropertyPixelHeight] as? Int == 50)
}

@Test func orientationIsAppliedAndNoOldTagIsLeft() throws {
    let dir = makeFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let input = dir.appending(path: "phone.jpg")
    // Stored 400x200, shown as 200x400: the red marker is at the stored top-left, so it should end up top-right.
    save(picture(400, 200, marker: true), to: input, type: .jpeg, props: [kCGImagePropertyOrientation: 6])
    let before = try Data(contentsOf: input)

    let out = try ImageTools.resize(input, to: "50%")
    #expect(props(out)[kCGImagePropertyPixelWidth] as? Int == 100)
    #expect(props(out)[kCGImagePropertyPixelHeight] as? Int == 200)
    #expect((props(out)[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
    #expect(pixel(out, 95, 5)[0] > 200 && pixel(out, 95, 5)[2] < 60)   // top-right is red
    #expect(pixel(out, 5, 5)[2] > 200 && pixel(out, 5, 5)[0] < 60)     // top-left is blue
    #expect(try Data(contentsOf: input) == before)
}

@Test func resizeNeverEnlarges() throws {
    let dir = makeFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let input = dir.appending(path: "small.png")
    save(picture(400, 200), to: input, type: .png)
    let before = try Data(contentsOf: input)

    #expect(failure { try ImageTools.resize(input, to: "1920") } == "small.png is already that small")
    #expect(failure { try ImageTools.resize(input, to: "100%") } == "small.png is already that small")
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["small.png"])
    #expect(try Data(contentsOf: input) == before)
}

@Test func badSizesAreRefused() throws {
    let dir = makeFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let input = dir.appending(path: "wide.png")
    save(picture(400, 200), to: input, type: .png)
    for s in ["", "abc", "0", "-5", "0%", "250%"] {
        #expect(failure { try ImageTools.resize(input, to: s) } == "“\(s)” isn't a size. Use 50% or 1920")
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["wide.png"])
}

@Test func compressMakesASmallerFile() throws {
    let dir = makeFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let input = dir.appending(path: "photo.png")
    save(noise(400, 400, alpha: false), to: input, type: .png)
    let before = try Data(contentsOf: input)

    let out = try ImageTools.compress(input)
    #expect(out.lastPathComponent == "photo (smaller).jpg")
    #expect(size(out) < size(input))
    #expect(try Data(contentsOf: input) == before)
}

@Test func compressKeepsAlphaForATransparentPNG() throws {
    let dir = makeFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let input = dir.appending(path: "logo.png")
    save(noise(400, 400, alpha: true), to: input, type: .png)

    let out = try ImageTools.compress(input)
    #expect(out.pathExtension == "heic")
    #expect(pixel(out, 10, 200)[3] < 50)     // left side stays see-through
    #expect(pixel(out, 390, 200)[3] > 200)   // right side stays opaque
}

@Test func tinyImagesAreReportedAsAlreadySmall() throws {
    let dir = makeFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let input = dir.appending(path: "dot.png")
    save(picture(4, 4), to: input, type: .png)
    #expect(failure { try ImageTools.compress(input) } == "dot.png is already small")
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["dot.png"])
}

@Test func removeLocationDropsGPSFromJPEG() throws {
    let dir = makeFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let input = dir.appending(path: "trip.jpg")
    save(picture(200, 100), to: input, type: .jpeg, props: gpsProps(), metadata: gpsXMP())
    let before = try Data(contentsOf: input)
    #expect(hasGPS(input))

    let out = try ImageTools.removeLocation(input)
    #expect(out.lastPathComponent == "trip (no location).jpg")
    #expect(!hasGPS(out))
    #expect(props(out)[kCGImagePropertyPixelWidth] as? Int == 200)
    #expect(props(out)[kCGImagePropertyPixelHeight] as? Int == 100)
    let exif = props(out)[kCGImagePropertyExifDictionary] as? [CFString: Any]
    #expect(exif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2024:05:01 12:00:00")
    #expect(try Data(contentsOf: input) == before)
}

@Test func removeLocationDropsGPSFromHEIC() throws {
    let dir = makeFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let input = dir.appending(path: "trip.heic")
    save(picture(200, 100), to: input, type: .heic, props: gpsProps(), metadata: gpsXMP())
    let before = try Data(contentsOf: input)
    #expect(hasGPS(input))

    let out = try ImageTools.removeLocation(input)
    #expect(out.lastPathComponent == "trip (no location).heic")
    #expect(!hasGPS(out))
    #expect(props(out)[kCGImagePropertyPixelWidth] as? Int == 200)
    #expect(props(out)[kCGImagePropertyPixelHeight] as? Int == 100)
    let exif = props(out)[kCGImagePropertyExifDictionary] as? [CFString: Any]
    #expect(exif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2024:05:01 12:00:00")
    #expect(try Data(contentsOf: input) == before)
}

@Test func removeLocationWithNoLocationWritesNothing() throws {
    let dir = makeFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let input = dir.appending(path: "plain.jpg")
    save(picture(200, 100), to: input, type: .jpeg)
    let before = try Data(contentsOf: input)

    #expect(failure { try ImageTools.removeLocation(input) } == "plain.jpg has no location in it")
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["plain.jpg"])
    #expect(try Data(contentsOf: input) == before)
}

@Test func removeLocationKeepsThePictureItselfUntouched() throws {
    let dir = makeFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let input = dir.appending(path: "camera.jpg")
    save(noise(200, 200, alpha: false), to: input, type: .jpeg, props: gpsProps())      // only EXIF, as a camera writes it
    #expect(hasGPS(input))
    let out = try ImageTools.removeLocation(input)
    #expect(!hasGPS(out))
    // From the last start-of-scan marker on, a JPEG is only picture data. Saving it again would change it.
    let marker = Data([0xFF, 0xDA])
    let a = try Data(contentsOf: input), b = try Data(contentsOf: out)
    let x = try #require(a.range(of: marker, options: .backwards)), y = try #require(b.range(of: marker, options: .backwards))
    #expect(a[x.lowerBound...] == b[y.lowerBound...])
}

@Test func removeLocationWorksForEveryFormatAndKeepsTheRest() throws {
    let dir = makeFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    var details = gpsProps()
    details[kCGImagePropertyOrientation] = 6
    for (type, ext) in [(UTType.jpeg, "jpg"), (.heic, "heic"), (.png, "png"), (.tiff, "tiff")] {
        let input = dir.appending(path: "photo.\(ext)")
        save(picture(200, 100), to: input, type: type, props: details)
        #expect(hasGPS(input), "\(ext)")
        let out = try ImageTools.removeLocation(input)
        #expect(!hasGPS(out), "\(ext)")
        #expect(props(out)[kCGImagePropertyOrientation] as? Int == 6, "\(ext)")
        let exif = props(out)[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(exif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2024:05:01 12:00:00", "\(ext)")
    }
}

private func xmp(_ prefix: String, _ namespace: String, _ name: String, _ value: String, in md: CGMutableImageMetadata) {
    CGImageMetadataRegisterNamespaceForPrefix(md, namespace as CFString, prefix as CFString, nil)
    let tag = CGImageMetadataTagCreate(namespace as CFString, prefix as CFString, name as CFString, .string, value as CFString)!
    #expect(CGImageMetadataSetTagWithPath(md, nil, "\(prefix):\(name)" as CFString, tag))
}

/// Every piece of text a file says about its pictures.
private func words(_ url: URL) -> String {
    let src = CGImageSourceCreateWithURL(url as CFURL, nil)!
    return (0..<CGImageSourceGetCount(src)).map { i in
        "\(CGImageSourceCopyPropertiesAtIndex(src, i, nil) as Any) \(CGImageSourceCopyMetadataAtIndex(src, i, nil).flatMap { CGImageMetadataCreateXMPData($0, nil) }.map { String(decoding: $0 as Data, as: UTF8.self) } ?? "")"
    }.joined()
}

@Test func removeLocationTakesPlaceNamesToo() throws {
    let dir = makeFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    let iptc: [CFString: Any] = [kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCity: "Townville", kCGImagePropertyIPTCSubLocation: "Hidden Street",
                                                                  kCGImagePropertyIPTCCountryPrimaryLocationName: "Farland", kCGImagePropertyIPTCHeadline: "A nice day"]]
    let md = CGImageMetadataCreateMutable()
    xmp("photoshop", "http://ns.adobe.com/photoshop/1.0/", "City", "Townville", in: md)
    xmp("photoshop", "http://ns.adobe.com/photoshop/1.0/", "Headline", "A nice day", in: md)
    xmp("Iptc4xmpCore", "http://iptc.org/std/Iptc4xmpCore/1.0/xmlns/", "Location", "Hidden Street", in: md)
    xmp("drone-dji", "http://www.dji.com/drone-dji/1.0/", "GpsLatitude", "51.4321", in: md)
    for (type, ext) in [(UTType.jpeg, "jpg"), (.heic, "heic"), (.png, "png"), (.tiff, "tiff")] {
        for (name, props, metadata) in [("iptc", iptc, nil), ("xmp", [:], md)] as [(String, [CFString: Any], CGImageMetadata?)] {
            let input = dir.appending(path: "\(name).\(ext)")
            save(picture(200, 100), to: input, type: type, props: props, metadata: metadata)
            #expect(words(input).contains("Townville"), "\(name) \(ext)")
            let after = words(try ImageTools.removeLocation(input))
            for place in ["Townville", "Hidden Street", "Farland", "51.4321"] { #expect(!after.contains(place), "\(place) in \(name) \(ext)") }
            #expect(after.contains("A nice day"), "\(name) \(ext)")
        }
    }
}

@Test func removeLocationNeverSkipsOrDropsAPicture() throws {
    let dir = makeFolder(); defer { try? FileManager.default.removeItem(at: dir) }
    func write(_ name: String, _ type: UTType, _ pages: [[CFString: Any]]) -> URL {
        let url = dir.appending(path: name), dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, pages.count, nil)!
        for page in pages { CGImageDestinationAddImage(dest, picture(60, 40), page as CFDictionary) }
        #expect(CGImageDestinationFinalize(dest))
        return url
    }
    for (name, type) in [("scan.tiff", UTType.tiff), ("moving.png", .png)] {
        for pages in [[gpsProps(), gpsProps()], [[:], gpsProps()], [gpsProps(), [:]]] {
            let input = write(name, type, pages)
            guard words(input).contains("GPS") else { continue }      // this format doesn't keep it there
            let before = try FileManager.default.contentsOfDirectory(atPath: dir.path).count
            do {
                let out = try ImageTools.removeLocation(input)
                #expect(!words(out).contains("GPS") && CGImageSourceGetCount(CGImageSourceCreateWithURL(out as CFURL, nil)!) == 2, "\(name)")
                try FileManager.default.removeItem(at: out)
            } catch let error as Converter.Failure {
                #expect(error.message.contains("more than one picture"), "\(name)")
                #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == before)
            }
        }
    }
}
