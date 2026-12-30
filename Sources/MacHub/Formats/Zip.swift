import Foundation
#if canImport(Compression)
import Compression
#endif

/// Reads a file's bytes without ever going past the end: every read of a damaged file gives nil instead of a crash.
struct Bytes {
    let data: Data
    private let start: Int
    init(_ data: Data) { self.data = data; start = data.startIndex }
    var count: Int { data.count }
    func u8(_ at: Int) -> Int? { at >= 0 && at < count ? Int(data[start + at]) : nil }
    func u16(_ at: Int) -> Int? { u8(at + 1).map { $0 << 8 | Int(data[start + at]) } }
    func u32(_ at: Int) -> Int? {
        guard at >= 0, at <= count - 4 else { return nil }
        var v = 0
        for i in 0..<4 { v |= Int(data[start + at + i]) << (8 * i) }
        return v
    }
    func slice(_ at: Int, _ length: Int) -> Data? {
        guard at >= 0, length >= 0, at <= count, length <= count - at else { return nil }
        return data.subdata(in: start + at..<start + at + length)
    }
}

/// The insides of .docx, .xlsx, .epub, .odt, .3mf and .cbz. Read in memory: nothing is unpacked to disk, so a hostile
/// name has nowhere to escape to, and a size that can't be true is refused before any memory is set aside.
struct ZipFile {
    struct Entry { let name: String; let method: Int, crc: UInt32, packed: Int, size: Int, offset: Int }

    let entries: [Entry]
    private let bytes: Bytes
    private let index: [String: Int]
    static let largestEntry = 512 << 20

    static func bad(_ why: String = "This file is damaged") -> Error { Converter.Failure(message: why) }

    init(_ url: URL) throws { try self.init(data: Data(contentsOf: url, options: .mappedIfSafe)) }

    init(data: Data) throws {
        let b = Bytes(data)
        bytes = b
        // The list of files is at the end, behind a comment of up to 64 KB.
        var at = b.count - 22
        let lowest = max(0, b.count - 22 - 65_535)
        while at >= lowest, b.u32(at) != 0x0605_4b50 { at -= 1 }
        guard at >= lowest, let total = b.u16(at + 10), var p = b.u32(at + 16) else { throw Self.bad() }
        guard total != 0xFFFF, p != 0xFFFF_FFFF else { throw Self.bad("This file is too big to open here") }
        var list: [Entry] = []
        for _ in 0..<total {
            guard b.u32(p) == 0x0201_4b50, let flags = b.u16(p + 8), let method = b.u16(p + 10), let crc = b.u32(p + 16),
                  let packed = b.u32(p + 20), let size = b.u32(p + 24), let n = b.u16(p + 28), let x = b.u16(p + 30),
                  let c = b.u16(p + 32), let offset = b.u32(p + 42), let name = b.slice(p + 46, n) else { throw Self.bad() }
            guard flags & 1 == 0 else { throw Self.bad("This file is locked with a password") }
            list.append(Entry(name: String(decoding: name, as: UTF8.self), method: method, crc: UInt32(crc), packed: packed, size: size, offset: offset))
            p += 46 + n + x + c
        }
        entries = list
        index = Dictionary(list.enumerated().map { ($0.element.name, $0.offset) }, uniquingKeysWith: { first, _ in first })
    }

    func has(_ name: String) -> Bool { index[name] != nil }

    /// The packed bytes, as they are in the file.
    func packed(_ e: Entry) throws -> Data {
        guard bytes.u32(e.offset) == 0x0403_4b50, let n = bytes.u16(e.offset + 26), let x = bytes.u16(e.offset + 28),
              let raw = bytes.slice(e.offset + 30 + n + x, e.packed) else { throw Self.bad() }
        return raw
    }

    func data(_ e: Entry) throws -> Data {
        let raw = try packed(e)
        if e.method == 0 { return raw }
        // Deflate can't shrink anything more than about 1030 times.
        guard e.method == 8, e.size <= Self.largestEntry, e.size <= raw.count * 1040 + 64 else { throw Self.bad() }
        guard e.size > 0 else { return Data() }
        guard let out = Deflate.unpack(raw, size: e.size) else { throw Self.bad() }
        return out
    }

    /// nil when there is no such file inside.
    func data(_ name: String) throws -> Data? { try index[name].map { try data(entries[$0]) } }

    func text(_ name: String) throws -> String? { try data(name).map { TextFile.decode($0).text } }
}

/// Writes a zip. `stored` files are not packed: EPUB and OpenDocument want their first file that way.
struct ZipWriter {
    private var out = Data(), directory = Data(), count = 0

    private static let table: [UInt32] = (0..<256).map { i in (0..<8).reduce(UInt32(i)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 } }
    static func crc(_ d: Data) -> UInt32 { ~d.reduce(~UInt32(0)) { table[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) } }

    mutating func add(_ name: String, _ data: Data, stored: Bool = false) {
        let packed = stored ? nil : Deflate.pack(data)
        let smaller = packed.map { $0.count < data.count } ?? false
        add(name, raw: smaller ? packed! : data, method: smaller ? 8 : 0, crc: Self.crc(data), size: data.count)
    }
    mutating func add(_ name: String, _ text: String, stored: Bool = false) { add(name, Data(text.utf8), stored: stored) }

    /// Copies a file from another zip without unpacking it.
    mutating func copy(_ e: ZipFile.Entry, from zip: ZipFile) throws {
        add(e.name, raw: try zip.packed(e), method: e.method, crc: e.crc, size: e.size)
    }

    /// Little-endian numbers: each value with how many bytes it takes.
    private static func bytes(_ fields: [(value: Int, size: Int)]) -> Data {
        var d = Data()
        for f in fields { for i in 0..<f.size { d.append(UInt8(truncatingIfNeeded: f.value >> (8 * i))) } }
        return d
    }

    private mutating func add(_ name: String, raw: Data, method: Int, crc: UInt32, size: Int) {
        let n = Data(name.utf8), offset = out.count
        // Version, UTF-8 names, method, 1 January 1980, checksum, sizes, name length, no extra field.
        let common = Self.bytes([(20, 2), (0x0800, 2), (method, 2), (0, 2), (0x21, 2), (Int(crc), 4), (raw.count, 4), (size, 4), (n.count, 2), (0, 2)])
        out.append(Self.bytes([(0x0403_4b50, 4)])); out.append(common); out.append(n); out.append(raw)
        directory.append(Self.bytes([(0x0201_4b50, 4), (20, 2)])); directory.append(common)
        directory.append(Self.bytes([(0, 2), (0, 2), (0, 2), (0, 4), (offset, 4)])); directory.append(n)
        count += 1
    }

    func finish() -> Data {
        var d = out
        d.append(directory)
        d.append(Self.bytes([(0x0605_4b50, 4), (0, 4), (count, 2), (count, 2), (directory.count, 4), (out.count, 4), (0, 2)]))
        return d
    }
}

#if canImport(Compression)
/// Raw deflate, from macOS.
enum Deflate {
    static func unpack(_ data: Data, size: Int) -> Data? {
        guard size > 0, !data.isEmpty else { return size == 0 ? Data() : nil }
        var out = Data(count: size)
        let n = out.withUnsafeMutableBytes { o in
            data.withUnsafeBytes { i in
                compression_decode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, size, i.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        return n == size ? out : nil
    }

    /// nil when it doesn't get smaller.
    static func pack(_ data: Data) -> Data? {
        guard data.count > 16 else { return nil }
        var out = Data(count: data.count)
        let n = out.withUnsafeMutableBytes { o in
            data.withUnsafeBytes { i in
                compression_encode_buffer(o.bindMemory(to: UInt8.self).baseAddress!, data.count, i.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        return n > 0 ? out.prefix(n) : nil
    }
}
#endif

/// Text files in whatever encoding they are in, so they can be saved the same way.
enum TextFile {
    /// `mark` is what stands in front of the text to tell its encoding.
    static func decode(_ data: Data) -> (text: String, encoding: String.Encoding, mark: Data) {
        for (mark, encoding) in [([0xEF, 0xBB, 0xBF], .utf8), ([0xFF, 0xFE], .utf16LittleEndian), ([0xFE, 0xFF], .utf16BigEndian)] as [([UInt8], String.Encoding)] where data.starts(with: mark) {
            let rest = Data(data.dropFirst(mark.count))
            if encoding == .utf8 || rest.count % 2 == 0, let s = String(data: rest, encoding: encoding) { return (s, encoding, Data(mark)) }
        }
        if let s = String(data: data, encoding: .utf8) { return (s, .utf8, Data()) }
        // Old Windows and Mac files. Latin-1 knows every byte, so it always works.
        if let s = String(data: data, encoding: .windowsCP1252) { return (s, .windowsCP1252, Data()) }
        return (String(data: data, encoding: .isoLatin1) ?? "", .isoLatin1, Data())
    }

    static func read(_ url: URL) throws -> String { decode(try Data(contentsOf: url)).text }

    /// Whether these first bytes of a file look like text.
    static func looksLikeText(_ head: Data) -> Bool {
        if head.isEmpty || head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF]) { return true }
        if head.contains(0) { return false }
        let odd = head.filter { $0 < 32 && ![9, 10, 12, 13, 27].contains($0) }.count
        return odd * 50 < head.count
    }
}
