// Draws the install window of the DMG and saves its layout, so that no Finder scripting or extra tool is needed.
// Usage: swift dmg-window.swift <mounted volume> <version>     or: --picture <png> <version>
import AppKit

let size = NSSize(width: 680, height: 536), canvas = size.height + 100      // the picture is taller than the window, so that a bar at the bottom never uncovers a white strip
let app = NSPoint(x: 180, y: 232), folder = NSPoint(x: 500, y: 232)      // from the top left, as Finder counts
let iconSize = 112.0

// MARK: The picture

func draw(version: String) {
    NSGradient(starting: NSColor(white: 0.985, alpha: 1), ending: NSColor(red: 0.88, green: 0.90, blue: 0.94, alpha: 1))!
        .draw(in: NSRect(x: 0, y: 0, width: size.width, height: canvas), angle: 90)

    func text(_ s: String, _ y: CGFloat, _ font: NSFont, _ color: NSColor) {
        let t = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
        t.draw(at: NSPoint(x: (size.width - t.size().width) / 2, y: y))
    }
    text("Drag Mac Hub into Applications", 28, .systemFont(ofSize: 23, weight: .semibold), NSColor(white: 0.12, alpha: 1))
    text("Version \(version)", 59, .systemFont(ofSize: 13), NSColor(white: 0.42, alpha: 1))

    let blue = NSColor(red: 0, green: 0.44, blue: 1, alpha: 1)
    func circle(_ c: NSPoint, _ r: CGFloat) -> NSBezierPath { NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)) }
    func symbol(_ name: String, _ at: NSPoint, _ points: CGFloat) {
        let config = NSImage.SymbolConfiguration(pointSize: points, weight: .semibold).applying(.init(paletteColors: [.white]))
        guard let i = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
        i.draw(in: NSRect(x: at.x - i.size.width / 2, y: at.y - i.size.height / 2, width: i.size.width, height: i.size.height),
               from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    // The pie around Mac Hub. The chosen slice points at the folder.
    let inner = 88.0, outer = 126.0, icons = ["arrow.right", "camera.viewfinder", "tray.full.fill", "timer", "folder.fill", "doc.on.clipboard", "eyedropper", "mic.fill"]
    for (i, icon) in icons.enumerated() {
        let mid = Double(i) * 45, hot = i == 0
        func half(_ r: Double) -> Double { 22.5 - 1.6 / r * 180 / .pi }      // the same gap inside and outside
        let slice = NSBezierPath()
        slice.appendArc(withCenter: app, radius: outer, startAngle: mid - half(outer), endAngle: mid + half(outer))
        slice.appendArc(withCenter: app, radius: inner, startAngle: mid + half(inner), endAngle: mid - half(inner), clockwise: true)
        slice.close()
        (hot ? blue : NSColor(white: 0.13, alpha: 1)).setFill()
        slice.fill()
        let r = (inner + outer) / 2, a = mid * .pi / 180
        symbol(icon, NSPoint(x: app.x + r * cos(a), y: app.y + r * sin(a)), hot ? 18 : 15)
    }

    // The way there, and the place to drop it.
    for i in 0..<3 {
        let x = 325 + CGFloat(i) * 15, arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: x - 4, y: app.y - 9)); arrow.line(to: NSPoint(x: x + 5, y: app.y)); arrow.line(to: NSPoint(x: x - 4, y: app.y + 9))
        arrow.lineWidth = 4; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
        blue.withAlphaComponent([0.3, 0.6, 1][i]).setStroke()
        arrow.stroke()
    }
    NSColor(white: 1, alpha: 0.75).setFill()
    circle(folder, 107).fill()
    let ring = circle(folder, 107)
    ring.lineWidth = 2.5; ring.setLineDash([9, 7], count: 2, phase: 0)
    blue.withAlphaComponent(0.75).setStroke()
    ring.stroke()

    // What to do about the warning, because Apple has not checked the app (no notarization).
    let strip = NSRect(x: 24, y: 386, width: size.width - 48, height: 126)
    NSColor(white: 1, alpha: 0.85).setFill()
    NSBezierPath(roundedRect: strip, xRadius: 16, yRadius: 16).fill()
    text("macOS blocks Mac Hub the first time, because Apple hasn’t checked it. To open it:", strip.minY + 15, .systemFont(ofSize: 13.5, weight: .semibold), NSColor(white: 0.12, alpha: 1))
    let steps = ["Open Mac Hub. In the warning, click *Done*.", "Open *System Settings* and then *Privacy & Security*.", "Scroll down and click *Open Anyway*."]
    for (i, step) in steps.enumerated() {
        let x = strip.minX + 18 + CGFloat(i) * 202, line = NSMutableAttributedString()
        blue.setFill()
        circle(NSPoint(x: x + 12, y: strip.minY + 64), 12).fill()
        let number = NSAttributedString(string: "\(i + 1)", attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .bold), .foregroundColor: NSColor.white])
        number.draw(at: NSPoint(x: x + 12 - number.size().width / 2, y: strip.minY + 64 - number.size().height / 2))
        for (n, part) in step.components(separatedBy: "*").enumerated() {      // *bold*
            line.append(NSAttributedString(string: part, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: n % 2 == 1 ? .semibold : .regular), .foregroundColor: NSColor(white: 0.18, alpha: 1)]))
        }
        line.draw(with: NSRect(x: x + 32, y: strip.minY + 55, width: 156, height: 60), options: .usesLineFragmentOrigin)
    }
}

func picture(version: String) -> [NSBitmapImageRep] {
    [1, 2].map { scale in      // plain and Retina
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(canvas) * scale, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let cg = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
        cg.translateBy(x: 0, y: canvas * CGFloat(scale)); cg.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        draw(version: version)
        rep.size = NSSize(width: size.width, height: canvas)
        return rep
    }
}

// MARK: The layout (.DS_Store)

extension Data {
    mutating func u32(_ v: Int) { append(contentsOf: Swift.withUnsafeBytes(of: UInt32(truncatingIfNeeded: v).bigEndian, Array.init)) }
}

/// An old-style alias, which is what Finder keeps for a background picture. Only Carbon still makes them.
func alias(to path: String) -> Data? {
    typealias MakeRef = @convention(c) (UnsafePointer<CChar>, UnsafeMutableRawPointer, UnsafeMutableRawPointer?) -> Int32
    typealias NewAlias = @convention(c) (UnsafeRawPointer?, UnsafeRawPointer, UnsafeMutablePointer<UnsafeMutablePointer<UnsafeRawPointer>?>) -> Int16
    typealias HandleSize = @convention(c) (UnsafeRawPointer) -> Int
    guard let lib = dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_NOW),
          let a = dlsym(lib, "FSPathMakeRef"), let b = dlsym(lib, "FSNewAlias"), let c = dlsym(lib, "GetHandleSize") else { return nil }
    var ref = [UInt8](repeating: 0, count: 80), handle: UnsafeMutablePointer<UnsafeRawPointer>?
    guard unsafeBitCast(a, to: MakeRef.self)(path, &ref, nil) == 0, unsafeBitCast(b, to: NewAlias.self)(nil, ref, &handle) == 0, let handle else { return nil }
    return Data(bytes: handle.pointee, count: unsafeBitCast(c, to: HandleSize.self)(handle))
}

/// The newer kind of link. macOS notes the ID of the disk the image was made on in it. The DMG is public, so that ID is blanked.
func bookmark(to file: URL) throws -> Data {
    let own = try file.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString ?? "-", link = try file.bookmarkData(options: .withoutImplicitSecurityScope)
    let clean = String(data: link, encoding: .isoLatin1)!.replacingOccurrences(of: "(?!\(own))[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}", with: "00000000-0000-0000-0000-000000000000", options: .regularExpression)
    let data = clean.data(using: .isoLatin1)!
    var stale = false
    guard try URL(resolvingBookmarkData: data, options: .withoutUI, bookmarkDataIsStale: &stale).path == file.path else { throw CocoaError(.fileNoSuchFile) }
    return data
}

func layout(background: URL) throws -> Data {
    guard let old = alias(to: background.path) else { throw CocoaError(.featureUnsupported) }
    func plist(_ d: [String: Any]) throws -> Data { try PropertyListSerialization.data(fromPropertyList: d, format: .binary, options: 0) }
    func blob(_ d: Data) -> Data { var r = Data("blob".utf8); r.u32(d.count); return r + d }
    func place(_ p: NSPoint) -> Data { var d = Data(); d.u32(Int(p.x)); d.u32(Int(p.y)); d.u32(-1); d.u32(0xFFFF_0000); return blob(d) }
    let window = try plist(["WindowBounds": "{{240, 200}, {\(Int(size.width)), \(Int(size.height) + 28)}}", "ShowStatusBar": false, "ShowToolbar": false, "ShowTabView": false,
                            "ShowPathbar": false, "ShowSidebar": false, "ContainerShowSidebar": false, "PreviewPaneVisibility": false, "SidebarWidth": 0])
    let icons = try plist(["viewOptionsVersion": 1, "backgroundType": 2, "backgroundImageAlias": old, "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0,
                           "backgroundColorBlue": 1.0, "iconSize": iconSize, "textSize": 13.0, "gridSpacing": 100.0, "gridOffsetX": 0.0, "gridOffsetY": 0.0,
                           "arrangeBy": "none", "labelOnBottom": true, "showIconPreview": true, "showItemInfo": false, "scrollPositionX": 0.0, "scrollPositionY": 0.0])
    // Finder expects these in order: by file name, then by code.
    let records: [(String, String, Data)] = [
        (".", "bwsp", blob(window)), (".", "icvl", Data("typeicnv".utf8)), (".", "icvp", blob(icons)),
        (".", "pBBk", blob(try bookmark(to: background))), (".", "vSrn", Data("long".utf8) + [0, 0, 0, 1]),
        ("Applications", "Iloc", place(folder)), ("Mac Hub.app", "Iloc", place(app)),
    ]
    var leaf = Data(); leaf.u32(0); leaf.u32(records.count)
    for (name, code, value) in records {
        leaf.u32(name.utf16.count); leaf += name.data(using: .utf16BigEndian)!; leaf += Data(code.utf8) + value
    }
    guard leaf.count <= 4096 else { throw CocoaError(.fileWriteUnknown) }

    // One page of records in a "buddy" file: each block has a size of 2ⁿ, and its address holds n in the low bits.
    let page = 4096 | 12, table = 2048 | 11, start = 32 | 5
    var out = Data(count: 4 + 8192)
    func put(_ d: Data, at offset: Int) { out.replaceSubrange(4 + offset ..< 4 + offset + d.count, with: d) }
    out[3] = 1
    var head = Data("Bud1".utf8); head.u32(2048); head.u32(2048); head.u32(2048); head += [0, 0, 0x10, 0x0C, 0, 0, 0, 0x87, 0, 0, 0x20, 0x0B, 0, 0, 0, 0]
    put(head, at: 0)
    var tree = Data(); [2, 0, records.count, 1, 4096].forEach { tree.u32($0) }      // the page is block 2
    put(tree, at: 32)
    var blocks = Data(); [3, 0, table, start, page].forEach { blocks.u32($0) }
    blocks += Data(count: 253 * 4)
    blocks.u32(1); blocks += [4] + Data("DSDB".utf8); blocks.u32(1)
    for n in 0..<32 {
        if (6...10).contains(n) || (13...30).contains(n) { blocks.u32(1); blocks.u32(1 << n) } else { blocks.u32(0) }
    }
    put(blocks, at: 2048)
    put(leaf, at: 4096)
    return out
}

let args = CommandLine.arguments
guard args.count > 2 else { fatalError("usage: dmg-window.swift <mounted volume> <version>") }
if args[1] == "--picture" {
    try picture(version: args[3])[1].representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
} else {
    let volume = URL(fileURLWithPath: args[1]), file = volume.appendingPathComponent(".background/window.tiff")
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try NSBitmapImageRep.representationOfImageReps(in: picture(version: args[2]), using: .tiff, properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.lzw.rawValue])!.write(to: file)
    try layout(background: file).write(to: volume.appendingPathComponent(".DS_Store"))
}
