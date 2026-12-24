import AppKit
import SwiftUI

/// The menu bar item, built with AppKit so the wheel logo is a real template image: the menu bar tints it for
/// light and dark mode. Also owns the Settings window, which exists only while it is open.
@MainActor final class StatusMenu: NSObject, NSMenuDelegate, NSWindowDelegate {
    static let shared = StatusMenu()
    private var item: NSStatusItem?
    private var settings: NSWindow?

    // Dictation and capture each own a part of the title, so one clearing doesn't wipe the other.
    var dictationTitle = "" { didSet { updateTitle() } }
    var captureTitle = "" { didSet { updateTitle() } }
    private func updateTitle() {
        let title = [dictationTitle, captureTitle].filter { !$0.isEmpty }.joined(separator: " ")
        item?.button?.title = title.isEmpty ? "" : " " + title
        item?.button?.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
    }

    private var quill: QuillController?

    /// The wheel mark, black on transparent, flagged as a template.
    static var icon: NSImage {
        let img = NSImage(named: "MenuBarIcon")
            ?? NSImage(systemSymbolName: "circle.hexagongrid", accessibilityDescription: "Mac Hub") ?? NSImage()
        img.isTemplate = true
        img.size = NSSize(width: 18, height: 18)
        return img
    }

    func install(quill: QuillController) {
        guard item == nil else { return }
        self.quill = quill
        let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        it.button?.image = Self.icon
        it.button?.toolTip = "Mac Hub"
        let menu = NSMenu()
        menu.delegate = self
        it.menu = menu
        item = it
    }

    // Rebuilt on every open, so choices made in Settings apply at once.
    func menuNeedsUpdate(_ menu: NSMenu) {
        UpdateCheck.shared.checkIfDue()
        menu.removeAllItems()
        if let update = UpdateCheck.shared.available {
            let item = BlockMenuItem("Update to \(update.version)…") { UpdateCheck.shared.openPage() }
            item.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
            menu.addItem(item)
            menu.addItem(.separator())
        }
        let capture = ScrollShot.shared
        if capture.capturing {
            menu.addItem(capture.stopItem)
            menu.addItem(.separator())
        }
        if let quill, quill.canRetry {
            let item = BlockMenuItem("Retry Last Dictation") { MainActor.assumeIsolated { quill.retry() } }
            item.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
            menu.addItem(item)
            menu.addItem(.separator())
        }
        let hidden = MenuEntries.hidden
        for group in MenuEntries.groups {
            let entries = MenuEntries.all.filter { $0.group == group && !hidden.contains($0.id) }
            guard !entries.isEmpty else { continue }
            entries.forEach { menu.addItem(menuItem($0)) }
            menu.addItem(.separator())
        }
        let prefs = BlockMenuItem("Settings…") { [weak self] in self?.showSettings() }
        prefs.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        prefs.keyEquivalent = ","
        menu.addItem(prefs)
        let quit = BlockMenuItem("Quit Mac Hub") { NSApp.terminate(nil) }
        quit.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }

    private func menuItem(_ entry: MenuEntry) -> NSMenuItem {
        let item = BlockMenuItem(entry.title) { [weak self] in MainActor.assumeIsolated { self?.perform(entry.id) } }
        item.image = MenuEntries.image(entry)
        // Menu ids match Shortcut cases, so the menu always shows the shortcut as it is now.
        if let combo = Shortcut(rawValue: entry.id)?.combo {
            if let key = combo.menuKey {
                item.keyEquivalent = key
                item.keyEquivalentModifierMask = combo.flags
            } else {
                item.title += "  \(combo.label)"
            }
        }
        switch entry.id {
        case "autoLinks": item.state = ClipboardWatcher.cleanLinks ? .on : .off
        case "autoPaste": item.state = ClipboardWatcher.tidyText ? .on : .off
        case "wheels": item.state = ConfigStore.shared.enabled ? .on : .off
        case "toDesktop": item.state = destination == .desktop ? .on : .off
        case "toClipboard": item.state = destination == .clipboard ? .on : .off
        case "dictate":
            if quill?.isRecording == true { item.title = "Stop Dictation" }
        default: break
        }
        return item
    }

    private func perform(_ id: String) {
        switch id {
        case "tools": AppDelegate.shared?.showTools()
        case "shelf": ShelfController.shared.toggle()
        case "reopenShelf": ShelfStore.shared.reopenLast()
        case "clipboardShelf": Tools.run("shelfFromClipboard", params: [:])
        case "wheels": ConfigStore.shared.enabled.toggle()
        case "openJSON": NSWorkspace.shared.open(ConfigStore.shared.url)
        case "reloadJSON": ConfigStore.shared.load()
        case "dictate": quill?.toggleDictation()
        case "scroll": ScrollShot.shared.begin()
        case "qr": ScrollShot.shared.begin(.qr)
        case "screenText": ScrollShot.shared.begin(.text)
        case "toDesktop": destination = .desktop
        case "toClipboard": destination = .clipboard
        case "autoLinks": ClipboardWatcher.cleanLinks.toggle()
        case "autoPaste": ClipboardWatcher.tidyText.toggle()
        case "cleanLinks": ClipboardActions.cleanLinks()
        case "pasteClean": ClipboardActions.paste()
        case "pasteOneLine": ClipboardActions.paste(oneLine: true)
        default: break
        }
    }

    // MARK: Settings window

    func showSettings(_ pane: SettingsPane? = nil) {
        if let pane { SettingsModel.shared.pane = pane }
        NSApp.activate(ignoringOtherApps: true)
        if let w = settings { w.makeKeyAndOrderFront(nil); return }
        let host = NSHostingController(rootView: SettingsView(store: ConfigStore.shared))
        let w = NSWindow(contentViewController: host)
        w.title = "Mac Hub Settings"
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        w.setContentSize(NSSize(width: 940, height: 680))
        w.isReleasedWhenClosed = false
        w.delegate = self
        if !w.setFrameUsingName("SpokeSettings") { w.center() }
        w.setFrameAutosaveName("SpokeSettings")
        settings = w
        w.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        SettingsWindow.shared.commit()
        // Release the window and its SwiftUI tree so idle memory stays low.
        let w = settings
        settings = nil
        DispatchQueue.main.async { w?.contentViewController = nil }
    }
}
