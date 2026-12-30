import CoreText
import Foundation

/// Fonts: anything macOS reads (also WOFF2 and collections) → TTF, OTF or WOFF.
enum Fonts {
    static let extensions: Set<String> = ["ttf", "otf", "ttc", "otc", "woff", "woff2", "dfont"]
    static let targets = ["ttf", "otf", "woff"]

    static func convert(_ input: URL, _ target: String) throws -> [URL] {
        let found = (CTFontManagerCreateFontDescriptorsFromURL(input as CFURL) as? [CTFontDescriptor]) ?? []
        guard !found.isEmpty else { throw Converter.Failure(message: "\(input.lastPathComponent) isn't a readable font") }
        return try found.prefix(64).map { d in
            let font = CTFontCreateWithFontDescriptor(d, 12, nil)
            // This list holds bare numbers, no objects: read as objects, it crashes.
            let list = CTFontCopyAvailableTables(font, []), tags = (0..<(list.map { CFArrayGetCount($0) } ?? 0)).map { UInt32(truncatingIfNeeded: UInt(bitPattern: CFArrayGetValueAtIndex(list, $0))) }
            let tables = tags.compactMap { t in CTFontCopyTable(font, t, []).map { (tag: t, data: $0 as Data) } }.sorted { $0.tag < $1.tag }
            let curves = tables.contains { $0.tag == 0x4346_4620 || $0.tag == 0x4346_4632 }      // "CFF " and "CFF2": PostScript outlines
            guard tables.contains(where: { $0.tag == 0x6865_6164 }) else { throw Converter.Failure(message: "\(input.lastPathComponent) isn't a readable font") }
            if target == "ttf", curves { throw Converter.Failure(message: "This font has PostScript outlines: choose OTF") }
            if target == "otf", !curves { throw Converter.Failure(message: "This font has TrueType outlines: choose TTF") }
            let suffix = found.count > 1 ? " (\((CTFontCopyPostScriptName(font) as String).replacingOccurrences(of: "/", with: "-")))" : ""
            let out = Converter.outputURL(for: input, ext: target, suffix: suffix)
            try (target == "woff" ? woff(tables, curves) : sfnt(tables, curves)).write(to: out)
            return out
        }
    }

    private static func be(_ v: UInt32, _ n: Int = 4) -> Data { Data((0..<n).reversed().map { UInt8(truncatingIfNeeded: v >> (8 * UInt32($0))) }) }

    static func checksum(_ d: Data) -> UInt32 {
        var sum: UInt32 = 0, word: UInt32 = 0, n = 0
        for b in d { word = word << 8 | UInt32(b); n += 1; if n == 4 { sum = sum &+ word; word = 0; n = 0 } }
        return n > 0 ? sum &+ (word << (8 * UInt32(4 - n))) : sum
    }

    static func sfnt(_ all: [(tag: UInt32, data: Data)], _ curves: Bool) -> Data {
        var tables = all
        // The whole font has a checksum too, and it is worked out with this field empty.
        if let i = tables.firstIndex(where: { $0.tag == 0x6865_6164 }), tables[i].data.count >= 12 {
            var d = Data(tables[i].data)
            d.replaceSubrange(8..<12, with: [0, 0, 0, 0])
            tables[i].data = d
        }
        let n = UInt32(tables.count), power = UInt32(31 - n.leadingZeroBitCount), range = (1 << power) * 16 as UInt32
        var head = be(curves ? 0x4F54_544F : 0x0001_0000)
        head += be(n, 2); head += be(range, 2); head += be(power, 2); head += be(n * 16 - range, 2)
        var body = Data(), at = 12 + n * 16, headAt: Int?
        for t in tables {
            if t.tag == 0x6865_6164 { headAt = Int(at) }
            head += be(t.tag); head += be(checksum(t.data)); head += be(at); head += be(UInt32(t.data.count))
            body += t.data
            while body.count % 4 != 0 { body.append(0) }
            at = 12 + n * 16 + UInt32(body.count)
        }
        var out = head + body
        if let headAt { out.replaceSubrange(headAt + 8..<headAt + 12, with: be(0xB1B0_AFBA &- checksum(out))) }
        return out
    }

    static func woff(_ all: [(tag: UInt32, data: Data)], _ curves: Bool) -> Data {
        let plain = sfnt(all, curves), b = [UInt8](plain)
        func word(_ i: Int) -> UInt32 { UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3]) }
        var list = Data(), body = Data()
        let first = 44 + all.count * 20
        for i in 0..<all.count {
            let e = 12 + i * 16, raw = plain.subdata(in: Int(word(e + 8))..<Int(word(e + 8) + word(e + 12)))
            let packed = zlib(raw), best = packed.count < raw.count ? packed : raw
            list += be(word(e)); list += be(UInt32(first + body.count)); list += be(UInt32(best.count)); list += be(UInt32(raw.count)); list += be(word(e + 4))
            body += best
            while body.count % 4 != 0 { body.append(0) }
        }
        var out = be(0x774F_4646)      // "wOFF"
        out += be(curves ? 0x4F54_544F : 0x0001_0000); out += be(UInt32(first + body.count)); out += be(UInt32(all.count), 2); out += be(0, 2); out += be(UInt32(plain.count))
        out += be(1, 2); out += be(0, 2)
        out += Data(count: 20)      // no extra description or private part
        return out + list + body
    }

    /// Deflate with zlib's frame around it.
    private static func zlib(_ d: Data) -> Data {
        guard let packed = Deflate.pack(d) else { return d }
        var a: UInt32 = 1, b: UInt32 = 0
        for x in d { a = (a + UInt32(x)) % 65521; b = (b + a) % 65521 }
        return Data([0x78, 0x9C]) + packed + be(b << 16 | a)
    }
}
