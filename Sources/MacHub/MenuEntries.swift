import AppKit
import Carbon.HIToolbox

/// One line of the menu-bar menu. Settings → Menu Bar chooses which show and their icons.
struct MenuEntry: Identifiable {
    let id: String
    /// The app it came from; the menu puts a separator between groups.
    let group: String
    let title: String
    let symbol: String
    var shown = true
}

enum MenuEntries {
    static let groups = ["Shelf & Wheels", "Dictation", "Screen Capture", "Links", "Paste"]

    static let all: [MenuEntry] = [
        .init(id: "tools", group: groups[0], title: "Show / Hide Tools Wheel", symbol: "wrench.and.screwdriver"),
        .init(id: "shelf", group: groups[0], title: "Show / Hide Shelf", symbol: "tray.full"),
        .init(id: "fileDesk", group: groups[0], title: "File Editor & Viewer", symbol: "doc.text.magnifyingglass"),
        .init(id: "reopenShelf", group: groups[0], title: "Reopen Last Shelf", symbol: "arrow.uturn.backward", shown: false),
        .init(id: "clipboardShelf", group: groups[0], title: "New Shelf from Clipboard", symbol: "tray.and.arrow.down", shown: false),
        .init(id: "wheels", group: groups[0], title: "Wheels Enabled", symbol: "circle.hexagongrid", shown: false),
        .init(id: "openJSON", group: groups[0], title: "Open wheels.json", symbol: "doc.text", shown: false),
        .init(id: "reloadJSON", group: groups[0], title: "Reload wheels.json", symbol: "arrow.clockwise", shown: false),
        .init(id: "dictate", group: groups[1], title: "Dictate", symbol: "mic"),
        .init(id: "scroll", group: groups[2], title: "Scrolling Capture", symbol: "arrow.down.to.line.compact"),
        .init(id: "qr", group: groups[2], title: "Read QR Code", symbol: "qrcode.viewfinder"),
        .init(id: "screenText", group: groups[2], title: "Copy Text from Screen", symbol: "text.viewfinder"),
        .init(id: "toDesktop", group: groups[2], title: "Save to Desktop", symbol: "menubar.dock.rectangle", shown: false),
        .init(id: "toClipboard", group: groups[2], title: "Copy to Clipboard", symbol: "clipboard", shown: false),
        .init(id: "autoLinks", group: groups[3], title: "Auto Clean Links", symbol: "wand.and.stars"),
        .init(id: "cleanLinks", group: groups[3], title: "Clean Links", symbol: "link"),
        .init(id: "autoPaste", group: groups[4], title: "Auto Tidy Copied Text", symbol: "wand.and.stars"),
        .init(id: "pasteClean", group: groups[4], title: "Paste Cleaned", symbol: "doc.on.clipboard"),
        .init(id: "pasteOneLine", group: groups[4], title: "Paste as One Line", symbol: "arrow.right.to.line"),
    ]

    static var hidden: Set<String> {
        get { UserDefaults.standard.stringArray(forKey: "menuHidden").map(Set.init) ?? Set(all.filter { !$0.shown }.map(\.id)) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: "menuHidden") }
    }
    static var icons: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "menuIcons") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "menuIcons") }
    }

    /// The chosen symbol, or the default when it names nothing.
    static func image(_ entry: MenuEntry) -> NSImage? {
        icons[entry.id].flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: entry.title) }
            ?? NSImage(systemSymbolName: entry.symbol, accessibilityDescription: entry.title)
    }
}
