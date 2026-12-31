import AppKit
import Carbon.HIToolbox
import SwiftUI

enum Mod: String, Codable, CaseIterable {
    case control, option, shift, command

    var flag: NSEvent.ModifierFlags {
        switch self {
        case .control: return .control
        case .option: return .option
        case .shift: return .shift
        case .command: return .command
        }
    }
    var carbon: UInt32 {
        switch self {
        case .control: return UInt32(controlKey)
        case .option: return UInt32(optionKey)
        case .shift: return UInt32(shiftKey)
        case .command: return UInt32(cmdKey)
        }
    }
    var symbol: String {
        switch self {
        case .control: return "⌃"
        case .option: return "⌥"
        case .shift: return "⇧"
        case .command: return "⌘"
        }
    }
    var title: String { rawValue.capitalized }
}

extension Array where Element == Mod {
    var flags: NSEvent.ModifierFlags { reduce(into: []) { $0.insert($1.flag) } }
    var carbonMask: UInt32 { reduce(0) { $0 | $1.carbon } }
    var symbols: String { Mod.allCases.filter { contains($0) }.map(\.symbol).joined() }
}

struct HotKeySpec: Codable, Equatable {
    var modifiers: [Mod]
    var key: String

    var keyCode: UInt32? { KeyCodes.map[key.lowercased()] }
    var label: String { modifiers.symbols + key.capitalized }
    var combo: Combo? { keyCode.map { Combo(code: $0, mods: modifiers.carbonMask, label: label) } }
}

enum KeyCodes {
    static let map: [String: UInt32] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29,
        "o": 31, "u": 32, "i": 34, "p": 35, "return": 36, "l": 37, "j": 38, "k": 40,
        "n": 45, "m": 46, "tab": 48, "space": 49, "escape": 53,
    ]
    static let digits: [UInt32] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
    static let names: [String] = map.keys.sorted()
}

struct Wedge: Codable, Identifiable, Equatable {
    var id = UUID()
    var type: String                 // format | autoConvert | action | tool
    var title: String?
    var icon: String?                // SF Symbol name
    var color: String?               // "#RRGGBB"
    var params: [String: String]?

    enum CodingKeys: String, CodingKey { case type, title, icon, color, params }

    struct Display { var title: String; var icon: String; var color: Color; var image: NSImage? }

    var signature: String { "\(type)|\(title ?? "")|\((params ?? [:]).sorted { $0.key < $1.key })" }

    private static let appIcons = NSCache<NSString, NSImage>()

    /// An app's icon as one small, ordinary picture. The original is large, and an HDR one makes the whole wheel HDR.
    static func appIcon(_ url: URL) -> NSImage {
        if let known = appIcons.object(forKey: url.path as NSString) { return known }
        let icon = NSWorkspace.shared.icon(forFile: url.path), side = 128
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return icon }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        guard let flat = context.makeImage() else { return icon }
        let image = NSImage(cgImage: flat, size: NSSize(width: side / 2, height: side / 2))
        appIcons.setObject(image, forKey: url.path as NSString)
        return image
    }

    var display: Display {
        var t = title, i = icon
        var tint: Color = .accentColor
        var image: NSImage?
        switch type {
        case "format":
            let to = Converter.normalize(params?["to"] ?? "?")
            t = t ?? Converter.displayTitle(to)
            i = i ?? Wedge.formatIcons[to] ?? "arrow.triangle.2.circlepath"
            tint = .blue
        case "autoConvert":
            t = t ?? "Convert"
            i = i ?? "arrow.triangle.2.circlepath"
            tint = .blue
        case "action":
            let name = params?["name"] ?? ""
            let d = Wedge.actionDefaults[name] ?? ("Action", "bolt")
            t = t ?? d.0
            i = i ?? d.1
            tint = name == "trash" ? .red : .indigo
        case "tool":
            let app = params?["app"] ?? ""
            let url = Wedge.appURL(app)
            t = t ?? (url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? "App")
            i = i ?? "app.dashed"
            if let url { image = Wedge.appIcon(url) }
            tint = .orange
        case "builtin":
            let name = params?["name"] ?? ""
            let d = Wedge.builtinDefaults[name] ?? ("Tool", "wrench.and.screwdriver")
            t = t ?? d.0
            i = i ?? d.1
            tint = .teal
        case "app":
            let url = Wedge.appURL(params?["app"] ?? "")
            t = t ?? (url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? "App")
            i = i ?? "app.dashed"
            if let url { image = Wedge.appIcon(url) }
            tint = .orange
        case "shell":
            t = t ?? "Shell"
            i = i ?? "terminal.fill"
            tint = .gray
        case "url":
            t = t ?? (URL(string: params?["url"] ?? "")?.host ?? "Link")
            i = i ?? "link"
            tint = .blue
        case "snippet":
            t = t ?? "Snippet"
            i = i ?? "text.quote"
            tint = .pink
        case "shortcut":
            t = t ?? (params?["name"] ?? "Shortcut")
            i = i ?? "wand.and.stars"
            tint = .purple
        default:
            t = t ?? type
            i = i ?? "questionmark.circle"
        }
        return Display(title: t ?? "", icon: i ?? "circle", color: Color(hex: color) ?? tint, image: image)
    }

    /// Wedges that act on the dragged files. The rest (tools, apps, shell, links…) also work with no files.
    var needsFiles: Bool {
        switch type {
        case "format", "autoConvert", "action": return true
        default: return false
        }
    }

    static let builtinNames = ["timer", "colorPicker", "calculator", "caffeine", "mirror", "screenshot", "plainClipboard",
                               "emoji", "copyIP", "darkMode", "sleepDisplay", "screenSaver", "missionControl",
                               "emptyTrash", "ejectDisks", "toggleShelf", "reopenShelf", "shelfFromClipboard",
                               "cleanLinks", "pasteClean", "pasteOneLine", "screenText", "autoClicker", "backgroundEditor", "fileDesk"]
    static let builtinDefaults: [String: (String, String)] = [
        "timer": ("Timer", "timer"),
        "colorPicker": ("Color Picker", "eyedropper"),
        "calculator": ("Calculator", "plusminus.circle"),
        "caffeine": ("Keep Awake", "cup.and.saucer"),
        "mirror": ("Mirror", "person.crop.square"),
        "screenshot": ("Screenshot", "camera.viewfinder"),
        "plainClipboard": ("Plain Text", "doc.plaintext"),
        "emoji": ("Emoji", "face.smiling"),
        "copyIP": ("Copy IP", "network"),
        "darkMode": ("Dark Mode", "circle.lefthalf.filled"),
        "sleepDisplay": ("Sleep Display", "moon"),
        "screenSaver": ("Screen Saver", "sparkles.tv"),
        "missionControl": ("Mission Control", "rectangle.3.group"),
        "emptyTrash": ("Empty Trash", "trash.slash"),
        "ejectDisks": ("Eject Disks", "eject"),
        "toggleShelf": ("Shelf", "tray.full"),
        "reopenShelf": ("Reopen Shelf", "arrow.uturn.backward.circle"),
        "shelfFromClipboard": ("Clipboard Shelf", "doc.on.clipboard"),
        "cleanLinks": ("Clean Links", "link"),
        "pasteClean": ("Paste Clean", "doc.on.clipboard.fill"),
        "pasteOneLine": ("Paste One Line", "arrow.right.to.line"),
        "screenText": ("Copy Text", "text.viewfinder"),
        "autoClicker": ("Auto Clicker", "cursorarrow.click.2"),
        "backgroundEditor": ("Background Editor", "person.and.background.dotted"),
        "fileDesk": ("File Editor", "doc.text.magnifyingglass"),
    ]

    static func appURL(_ app: String) -> URL? {
        if app.hasPrefix("/") || app.hasPrefix("~") { return URL(fileURLWithPath: (app as NSString).expandingTildeInPath) }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: app)
    }

    static let actionNames = ["airdrop", "copy", "copyPath", "copyName", "reveal", "open", "quicklook", "terminal",
                              "viewAndEdit", "move", "zip", "mergePDF", "mail", "shelf", "trash", "removeBackground",
                              "editBackground", "resizeImage", "compressImage", "removeLocation"]
    /// Actions that only work on pictures. Wheels leave them out when any of the files is something else.
    static let imageActions: Set<String> = ["removeBackground", "editBackground", "resizeImage", "compressImage", "removeLocation"]
    static let actionDefaults: [String: (String, String)] = [
        "airdrop": ("AirDrop", "dot.radiowaves.left.and.right"),
        "copy": ("Copy", "doc.on.doc"),
        "copyPath": ("Copy Path", "link"),
        "copyName": ("Copy Name", "textformat"),
        "move": ("Move to…", "folder"),
        "reveal": ("Reveal", "magnifyingglass"),
        "terminal": ("Terminal", "terminal"),
        "quicklook": ("Quick Look", "eye"),
        "open": ("Open", "arrow.up.forward.app"),
        "viewAndEdit": ("View & Edit", "doc.text.magnifyingglass"),
        "trash": ("Trash", "trash"),
        "zip": ("Compress", "doc.zipper"),
        "mail": ("Mail", "envelope"),
        "mergePDF": ("Merge PDF", "rectangle.stack"),
        "shelf": ("Shelf", "tray.and.arrow.down"),
        "removeBackground": ("Remove Background", "person.crop.rectangle"),
        "editBackground": ("Background Editor", "person.and.background.dotted"),
        "resizeImage": ("Resize", "arrow.down.right.and.arrow.up.left"),
        "compressImage": ("Smaller File", "arrow.down.circle"),
        "removeLocation": ("Remove Location", "location.slash"),
    ]
    static let formatIcons: [String: String] = {
        var m: [String: String] = [:]
        for e in ["png", "jpeg", "heic", "tiff", "gif", "bmp", "avif", "jp2", "ico", "icns", "tga", "psd", "exr", "webp", "jxl", "ppm", "qoi", "pcx"] { m[e] = "photo" }
        for e in ["rtf", "rtfd", "docx", "doc", "odt", "webarchive"] { m[e] = "doc.text" }
        for e in ["xlsx", "ods", "csv", "tsv"] { m[e] = "tablecells" }
        for e in ["obj", "stl", "ply", "usdc", "usda", "usdz", "abc", "dae", "3mf", "glb"] { m[e] = "cube" }
        for e in ["m4a", "wav", "flac", "aiff", "caf", "aac", "alac", "m4r", "mp3", "ogg", "opus", "wma", "ac3"] { m[e] = "waveform" }
        for e in ["mp4", "mov", "m4v", "hevc", "720p", "1080p", "480p", "webm", "mkv", "avi", "wmv", "mpg", "flv", "ts", "3gp"] { m[e] = "film" }
        m["svg"] = "scribble.variable"; m["pdf"] = "doc.richtext"; m["txt"] = "text.alignleft"; m["md"] = "doc.plaintext"
        m["html"] = "chevron.left.forwardslash.chevron.right"; m["xml"] = "chevron.left.forwardslash.chevron.right"
        m["json"] = "curlybraces"; m["yaml"] = "list.bullet.indent"; m["plist"] = "list.bullet.rectangle"
        for e in ["srt", "vtt", "ass", "sbv", "lrc"] { m[e] = "captions.bubble" }
        for e in ["extract", "zip", "7z", "tgz", "txz"] { m[e] = "archivebox" }
        for e in ["ttf", "otf", "woff"] { m[e] = "textformat" }
        for e in ["jsonl", "toml", "ini"] { m[e] = "curlybraces" }
        m["epub"] = "book"; m["cbz"] = "book"
        return m
    }()
}

struct Wheel: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// Modifiers held during a drag that open this wheel. Wheels sharing a trigger are cycled by tapping it again.
    var trigger: [Mod]
    var wedges: [Wedge]
    /// Names of other wheels whose wedges are added to this one's ring.
    var include: [String]?
    /// More keys that open this wheel during a drag.
    var altTriggers: [[Mod]]?
    /// Every combination of keys, in the order of the settings.
    var triggers: [[Mod]] {
        get { [trigger] + (altTriggers ?? []) }
        set {
            trigger = newValue.first ?? []
            altTriggers = newValue.count > 1 ? Array(newValue.dropFirst()) : nil
        }
    }
    /// Filled in at runtime from `include`.
    var extraRings: [[Wedge]] = []

    /// Centre ring first, then one outer ring per included wheel.
    /// One single ring: this wheel's wedges, then any `include`d wheels' wedges, all in the same ring.
    var rings: [[Wedge]] {
        let all = wedges + extraRings.flatMap { $0 }
        return all.isEmpty ? [] : [all]
    }
    var allWedges: [Wedge] { rings.flatMap { $0 } }
    /// A wheel of tools and apps only: it needs no files, so it opens from the hotkey with nothing selected.
    var isToolWheel: Bool { !wedges.isEmpty && wedges.allSatisfy { !$0.needsFiles } }
    var signature: String { rings.map { $0.map(\.signature).joined(separator: ";") }.joined(separator: "||") }

    enum CodingKeys: String, CodingKey { case name, trigger, wedges, include, altTriggers }

    func matches(_ flags: NSEvent.ModifierFlags) -> Bool {
        if !trigger.isEmpty, trigger.flags == flags { return true }
        return (altTriggers ?? []).contains { !$0.isEmpty && $0.flags == flags }
    }
}

struct Config: Codable, Equatable {
    var schema: Int?
    var finderHotkey: HotKeySpec?
    /// Modifier keys that do the same when they are tapped together, without another key.
    var keysAlone: [[Mod]]?
    var wheelScale: Double?
    var shelfEnabled: Bool?
    var haptics: Bool?
    var wheels: [Wheel]

    static let currentSchema = 8
    /// Opened the wheel before 2.2.0-beta.3.
    static let oldHotkey = HotKeySpec(modifiers: [.control, .option], key: "space")

    static var sample: Config {
        func fmt(_ to: String) -> Wedge { Wedge(type: "format", params: ["to": to]) }
        func act(_ name: String, title: String? = nil, extra: [String: String] = [:]) -> Wedge {
            Wedge(type: "action", title: title, params: ["name": name].merging(extra) { $1 })
        }
        return Config(
            schema: currentSchema,
            finderHotkey: HotKeySpec(modifiers: [.control, .option], key: "w"),
            keysAlone: [[.shift, .command]],
            wheelScale: 1, shelfEnabled: true, haptics: true,
            wheels: [
                Wheel(name: "Favourites", trigger: [.command], wedges: [
                    fmt("png"), fmt("jpeg"), fmt("pdf"),
                    act("airdrop"), act("copyPath"), act("reveal"), act("quicklook"),
                    act("shelf", title: "Hold"),
                    act("move", title: "To Desktop", extra: ["folder": "~/Desktop"]),
                ]),
                Wheel(name: "Convert", trigger: [.command], wedges: [Wedge(type: "autoConvert")],
                      altTriggers: [[.shift]]),
                moreFormatsWheel,
                Wheel(name: "Actions", trigger: [.command], wedges: [
                    act("airdrop"), act("mail"), act("copyPath"), act("reveal"), act("open"),
                    act("quicklook"), act("zip"), act("removeBackground"), act("shelf"), act("trash"), viewAndEdit,
                ], altTriggers: [[.control, .option]]),
            ] + toolWheels + [clipboardWheel, imagesWheel])
    }

    /// The formats that don't fit on the Convert wheel.
    static var moreFormatsWheel: Wheel {
        Wheel(name: "More formats", trigger: [.command],
              wedges: [Wedge(type: "autoConvert", params: ["limit": "24", "offset": "12"])], altTriggers: [[.shift, .option]])
    }
    /// What it had before version 2.2.
    static let oldMoreFormats = [Wedge(type: "autoConvert", params: ["limit": "12", "offset": "12"])]

    /// Wheels added by migrations (older configs get them appended).
    static var addedWheels: [Wheel] { [moreFormatsWheel] + toolWheels }

    /// Only opens for pictures: every action on it needs one.
    static var imagesWheel: Wheel {
        func image(_ name: String, title: String? = nil, extra: [String: String] = [:]) -> Wedge {
            Wedge(type: "action", title: title, params: ["name": name].merging(extra) { $1 })
        }
        return Wheel(name: "Images", trigger: [.command], wedges: [
            image("resizeImage", title: "Half Size", extra: ["size": "50%"]), image("resizeImage", title: "Fit 1920", extra: ["size": "1920"]),
            image("resizeImage", title: "Fit 1080", extra: ["size": "1080"]),
            image("compressImage"), image("removeLocation"), image("removeBackground"), editBackground,
        ])
    }

    /// Tools added to the Tools wheel since schema `old`.
    static func newTools(since old: Int) -> [Wedge] {
        ((old < 7 ? ["screenText", "autoClicker"] : []) + ["backgroundEditor", "fileDesk"]).map { Wedge(type: "builtin", params: ["name": $0]) }
    }

    /// Added to the Images and the Actions wheel in schema 8.
    static var editBackground: Wedge { Wedge(type: "action", params: ["name": "editBackground"]) }
    static var viewAndEdit: Wedge { Wedge(type: "action", params: ["name": "viewAndEdit"]) }

    static var clipboardWheel: Wheel {
        Wheel(name: "Clipboard", trigger: [], wedges: ["cleanLinks", "pasteClean", "pasteOneLine"].map {
            Wedge(type: "builtin", params: ["name": $0])
        })
    }

    /// Wheels that need no files (opened with the hotkey when nothing is selected), like Orbs' profiles.
    static var toolWheels: [Wheel] {
        func tool(_ name: String, title: String? = nil, extra: [String: String] = [:]) -> Wedge {
            Wedge(type: "builtin", title: title, params: ["name": name].merging(extra) { $1 })
        }
        func app(_ id: String) -> Wedge { Wedge(type: "app", params: ["app": id]) }
        return [
            Wheel(name: "Tools", trigger: [], wedges: [
                tool("timer", title: "Timer 5m", extra: ["minutes": "5"]),
                tool("timer", title: "Pomodoro", extra: ["minutes": "25"]),
                tool("colorPicker"), tool("calculator"), tool("caffeine"), tool("mirror"),
                tool("screenshot"), tool("plainClipboard"), tool("emoji"), tool("toggleShelf"),
            ] + newTools(since: 0)),
            Wheel(name: "Apps", trigger: [], wedges: [
                app("com.apple.finder"), app("com.apple.Safari"), app("com.apple.mail"), app("com.apple.Notes"),
                app("com.apple.MobileSMS"), app("com.apple.iCal"), app("com.apple.Music"), app("com.apple.Photos"),
                app("com.apple.Terminal"), app("com.apple.systempreferences"),
            ]),
            Wheel(name: "System", trigger: [], wedges: [
                tool("darkMode"), tool("sleepDisplay"), tool("screenSaver"), tool("missionControl"),
                tool("copyIP"), tool("emptyTrash"), tool("ejectDisks"), tool("reopenShelf"), tool("shelfFromClipboard"),
            ]),
        ]
    }
}

extension Color {
    init?(hex: String?) {
        guard var h = hex?.trimmingCharacters(in: .whitespaces), !h.isEmpty else { return nil }
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
    }

    var hexString: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .systemBlue
        return String(format: "#%02X%02X%02X", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
    }
}
