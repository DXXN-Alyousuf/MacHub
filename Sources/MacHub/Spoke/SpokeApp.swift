import SwiftUI
import AppKit

struct SpokeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    // The menu bar item and the Settings window are AppKit (see StatusMenu); SwiftUI only needs a scene to exist.
    var body: some Scene {
        Settings { EmptyView() }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    static var shared: AppDelegate?
    let wheel = WheelController()
    lazy var monitor = DragMonitor(wheel: wheel)
    private var finderHotKeyID: UInt32?
    private lazy var quill = QuillController()

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        NSApp.setActivationPolicy(.accessory)
        let store = ConfigStore.shared
        store.onChange = { [weak self] in
            self?.registerFinderHotKey()
            if let problem = store.lastError { Toast.show(problem, ok: false) }
        }
        store.load()
        monitor.start()
        registerFinderHotKey()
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
        if Welcome.isFirstLaunch { Welcome.shared.show() } else { UpdateCheck.shared.checkIfDue() }
    }

    func registerFinderHotKey() {
        if let id = finderHotKeyID { HotKeyCenter.shared.unregister(id); finderHotKeyID = nil }
        guard let spec = ConfigStore.shared.config.finderHotkey, let code = spec.keyCode else { return }
        finderHotKeyID = HotKeyCenter.shared.register(keyCode: code, modifiers: spec.modifiers.carbonMask) { [weak self] in
            self?.showFromHotKey()
        }
    }

    /// The Tools / Apps / System wheels at the cursor, whatever Finder has selected.
    func showTools() {
        let store = ConfigStore.shared
        guard store.enabled else { return }
        store.reloadIfChanged()
        let wheels = store.candidates(flags: nil, urls: [])
        guard !wheels.isEmpty else { return }
        wheel.show(wheels: wheels, urls: [], at: NSEvent.mouseLocation, mode: .click)
    }

    /// Finder selection → file wheels at the cursor; nothing selected → the Tools / Apps / System wheels (like Orbs).
    func showFromHotKey() {
        let store = ConfigStore.shared
        guard store.enabled else { return }
        store.reloadIfChanged()
        let urls = FinderSelection.current()
        let wheels = store.candidates(flags: nil, urls: urls)
        guard !wheels.isEmpty else { return }
        wheel.show(wheels: wheels, urls: urls, at: NSEvent.mouseLocation, mode: .click)
    }
}
