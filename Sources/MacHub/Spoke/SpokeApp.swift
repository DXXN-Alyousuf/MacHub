import AppKit

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    static var shared: AppDelegate?
    let wheel = WheelController()
    lazy var monitor = DragMonitor(wheel: wheel)
    private var finderHotKeyID: UInt32?
    /// Quitting goes on although a file has changes: the user has said so.
    private var leavingFiles = false
    private lazy var quill = QuillController()

    /// Plain AppKit: a SwiftUI `App` needs a scene, and its placeholder opened an empty Settings window at every start.
    static func main() {
        let delegate = AppDelegate()
        shared = delegate
        NSApplication.shared.delegate = delegate
        NSApp.mainMenu = mainMenu()
        NSApp.run()
    }

    /// Never on screen (Mac Hub lives in the menu bar), but it is what makes ⌘C, ⌘V and ⌘W work in the app's windows.
    static func mainMenu() -> NSMenu {
        let app = NSMenu(), edit = NSMenu(title: "Edit"), window = NSMenu(title: "Window")
        let settings = BlockMenuItem("Settings…") { StatusMenu.shared.showSettings() }
        settings.keyEquivalent = ","
        app.addItem(settings)
        app.addItem(withTitle: "Quit Mac Hub", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
        // In the text editor. The numbers say what each one does.
        for (title, action, key) in [("Find…", NSTextFinder.Action.showFindInterface, "f"), ("Find Next", .nextMatch, "g"), ("Find Previous", .previousMatch, "G"), ("Replace…", .showReplaceInterface, "")] {
            edit.addItem(withTitle: title, action: #selector(NSResponder.performTextFinderAction(_:)), keyEquivalent: key).tag = action.rawValue
        }
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize), keyEquivalent: "m")
        let bar = NSMenu()
        for menu in [app, edit, window] {
            let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            item.submenu = menu
            bar.addItem(item)
        }
        return bar
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        NSApp.setActivationPolicy(.accessory)
        let store = ConfigStore.shared
        store.onChange = { [weak self] in
            self?.registerFinderHotKey()
            KeysAlone.shared.update()
            if let problem = store.lastError { Toast.show(problem, ok: false) }
        }
        store.load()
        monitor.start()
        registerFinderHotKey()
        KeysAlone.shared.update()
        StatusMenu.shared.install(quill: quill)
        ScrollShot.shared.start()
        quill.start()
        Shortcut.registerGlobal()
        ClipboardWatcher.shared.update()
        // macOS lets two apps hold the same shortcut, so the replaced apps have to be spotted by name.
        let old = ["app.spoke.Spoke", "local.quill.dictation", "local.scrollshot"]
            .flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }.compactMap(\.localizedName)
        if !old.isEmpty { Toast.show("Quit \(old.joined(separator: ", ")): same shortcuts", ok: false) }

        // Debug: Spoke --show-wheel <file> opens the wheels for that file at the cursor in click mode.
        if let i = args.firstIndex(of: "--show-wheel"), args.count > i + 1 {
            let urls = [URL(fileURLWithPath: args[i + 1])]
            wheel.show(wheels: store.candidates(flags: nil, urls: urls), urls: urls, at: NSEvent.mouseLocation, mode: .click)
        }
        if Welcome.isFirstLaunch { Welcome.shared.show() }
        UpdateCheck.shared.start()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if FileDesk.shared.changed || FileDesk.shared.saving, !leavingFiles {
            // Saving takes a moment, so quitting starts again after it. "Don't Save" is only meant for this time: something else may still stop it.
            DispatchQueue.main.async {
                FileDesk.shared.leave { [self] in
                    leavingFiles = true
                    NSApp.terminate(nil)
                    leavingFiles = false
                }
            }
            return .terminateCancel
        }
        guard BackgroundEditor.shared.mayDiscard() else { return .terminateCancel }
        guard ActionRunner.jobs > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Mac Hub is still working"
        alert.informativeText = "If you quit now, the files it is making won't be there. Your originals stay as they are."
        alert.addButton(withTitle: "Keep Working")
        alert.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) { FFmpeg.stopAll() }

    /// "Open With" in Finder, or a file dropped on the app.
    func application(_ application: NSApplication, open urls: [URL]) {
        DispatchQueue.main.async { FileDesk.shared.show(urls.filter(\.isFileURL), as: .view) }
    }

    func registerFinderHotKey() {
        if let id = finderHotKeyID { HotKeyCenter.shared.unregister(id); finderHotKeyID = nil }
        guard let spec = ConfigStore.shared.config.finderHotkey, let code = spec.keyCode else { return }
        finderHotKeyID = HotKeyCenter.shared.register(keyCode: code, modifiers: spec.modifiers.carbonMask) { [weak self] in
            self?.showFromHotKey()
        }
    }

    /// The Tools / Apps / System wheels at the cursor, whatever Finder has selected. Closes them when they are open.
    func showTools() {
        if wheel.isVisible, wheel.mode == .click, wheel.urls.isEmpty { return wheel.hide() }
        let store = ConfigStore.shared
        guard store.enabled else { return }
        store.reloadIfChanged()
        let wheels = store.candidates(flags: nil, urls: [])
        guard !wheels.isEmpty else { return }
        wheel.show(wheels: wheels, urls: [], at: NSEvent.mouseLocation, mode: .click)
    }

    /// Finder selection → file wheels at the cursor; nothing selected → the Tools / Apps / System wheels (like Orbs).
    /// Pressed again, it closes them.
    func showFromHotKey() {
        if wheel.isVisible, wheel.mode == .click { return wheel.hide() }
        let store = ConfigStore.shared
        guard store.enabled else { return }
        store.reloadIfChanged()
        let urls = FinderSelection.current()
        let wheels = store.candidates(flags: nil, urls: urls)
        guard !wheels.isEmpty else { return }
        wheel.show(wheels: wheels, urls: urls, at: NSEvent.mouseLocation, mode: .click)
    }
}
