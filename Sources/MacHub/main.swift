import AppKit
import MacHubCore
import Carbon.HIToolbox
import Foundation
import SwiftUI
import ImageIO
import ModelIO
import UniformTypeIdentifiers

// Headless helpers for testing the engines without any UI:
//   Spoke --convert <file> <format>     Spoke --targets <file>     Spoke --calc "<sum>"
//   Spoke --render <png> [wheel#] [--no-files] [--dragging]    (draws the wheel; --no-files = the tool wheels)
let args = CommandLine.arguments
if args.count == 3, args[1] == "--speech-helper" {
    SpeechHelper.serve(args[2])      // not a test: Mac Hub starts this copy of itself for dictation
} else if args.contains("--hotkeys") {
    // Every default shortcut must register. Quit the three old apps first or they hold theirs.
    _ = NSApplication.shared
    var ok = true
    MainActor.assumeIsolated {
        for shortcut in Shortcut.allCases {
            let c = shortcut.standard
            let id = HotKeyCenter.shared.register(keyCode: c.code, modifiers: c.mods) {}
            ok = ok && id != nil
            print("\(c.label): \(id == nil ? "FAIL" : "OK")")
        }
    }
    exit(ok ? 0 : 1)
} else if let i = args.firstIndex(of: "--transcribe"), args.count > i + 1 {
    // Runs the installed Parakeet Ultra model on an audio file, then Ollama cleanup if Ollama is already up.
    _ = NSApplication.shared
    Task { @MainActor in
        do {
            let model = SpeechModel.catalog.first { $0.id == "parakeet-ultra" }!
            let provider = model.makeProvider()
            try await provider.prepare(model: model, download: false)
            let text = try await provider.transcribe(audioURL: URL(fileURLWithPath: args[i + 1]), language: "en", vocabulary: [])
            print("heard:", text)
            if await OllamaControl.isUp() {
                print("cleaned:", try await TranscriptPolisher.polish(text, system: TranscriptPolisher.system(vocabulary: [])) {
                    try await Ollama.chat(model: "llama3.2:3b", system: $0, user: $1, timeout: $2)
                } ?? "(not cleaned)")
            } else { print("Ollama is not running; cleanup skipped") }
            exit(0)
        } catch { print("ERROR:", error.localizedDescription); exit(1) }
    }
    dispatchMain()
} else if args.contains("--auto-clean") {
    _ = NSApplication.shared
    MainActor.assumeIsolated {
        let board = NSPasteboard.withUniqueName()
        @MainActor func trial(_ label: String, _ text: String, extra: String? = nil, from app: String? = nil) {
            board.clearContents()
            board.setString(text, forType: .string)
            if let extra { board.setData(Data([0]), forType: NSPasteboard.PasteboardType(extra)) }
            ClipboardWatcher.shared.clean(board, from: app)
            print("\(label): \(board.string(forType: .string) == text ? "unchanged" : String(reflecting: board.string(forType: .string) ?? ""))")
        }
        let link = "https://example.com/?utm_source=x&q=1"
        trial("link", link)
        trial("styled link", link, extra: "public.html")
        trial("password", link, extra: "org.nspasteboard.ConcealedType")
        trial("terminal junk", "\u{1B}[32mok\u{1B}[0m   \n│ done")
        trial("styled text", "a   \nb", extra: "public.rtf", from: "com.apple.TextEdit")
        trial("styled terminal", "a   \nb", extra: "public.rtf", from: "com.apple.Terminal")
        trial("commands", "git add -A\ngit commit -m x\ngit push")
        trial("code", "def f(a):\n    b = a\n    return b")
    }
} else if args.contains("--shortcuts") {
    // Removes and records every shortcut the way Settings does. Run under a throwaway CFFIXED_USER_HOME: it writes settings.
    _ = NSApplication.shared
    MainActor.assumeIsolated {
        let recorder = ShortcutRecorder.shared
        @MainActor func press(_ code: Int, _ flags: NSEvent.ModifierFlags, _ char: String) {
            recorder.capture(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                context: nil, characters: char, charactersIgnoringModifiers: char, isARepeat: false, keyCode: UInt16(code))!)
        }
        @MainActor func show(_ label: String) {
            print("\(label): " + Shortcut.allCases.map { "\($0.rawValue)=\($0.combo?.label ?? "none")" }.joined(separator: " | "))
        }
        ConfigStore.shared.load()
        show("start")
        Shortcut.allCases.forEach { recorder.remove($0) }
        ConfigStore.shared.load()
        show("all removed")
        for (i, shortcut) in Shortcut.allCases.enumerated() {
            let key = [(kVK_ANSI_1, "1"), (kVK_ANSI_2, "2"), (kVK_ANSI_3, "3"), (kVK_ANSI_4, "4"), (kVK_ANSI_5, "5"),
                       (kVK_ANSI_6, "6"), (kVK_ANSI_7, "7"), (kVK_ANSI_8, "8"), (kVK_ANSI_9, "9"), (kVK_ANSI_0, "0")][i]
            recorder.start(shortcut); press(key.0, [.control, .option], key.1)
        }
        show("recorded")
        recorder.start(.qr); press(kVK_ANSI_A, [], "a"); print("bare key: \(recorder.problem)")
        press(kVK_ANSI_3, [.control, .option], "3"); print("taken: \(recorder.problem)")
        press(kVK_Escape, [], "\u{1B}"); print("recording after Esc: \(recorder.recording?.rawValue ?? "none")")
        let menu = NSMenu()
        StatusMenu.shared.menuNeedsUpdate(menu)
        print("menu: " + menu.items.filter { !$0.keyEquivalent.isEmpty }.map { "\($0.title) [\($0.keyEquivalent)]" }.joined(separator: ", "))
    }
} else if args.contains("--menu") {
    // Prints the dropdown as it would open now.
    _ = NSApplication.shared
    MainActor.assumeIsolated {
        let menu = NSMenu()
        StatusMenu.shared.menuNeedsUpdate(menu)
        for item in menu.items {
            print(item.isSeparatorItem ? "---" : "\(item.image == nil ? "no-icon " : "")\(item.state == .on ? "✓ " : "")\(item.title)")
        }
    }
} else if args.contains("--capabilities") {
    // What this Mac can read and write (used to decide which converters to offer).
    func exts(_ ids: CFArray?) -> String {
        ((ids as? [String]) ?? []).compactMap { UTType($0)?.preferredFilenameExtension }.sorted().joined(separator: " ")
    }
    print("image write:", exts(CGImageDestinationCopyTypeIdentifiers()))
    print("image read: ", exts(CGImageSourceCopyTypeIdentifiers()))
    let model = ["obj", "stl", "ply", "usd", "usda", "usdc", "usdz", "abc", "dae", "scn", "glb", "gltf", "fbx", "3mf", "off"]
    print("3D import:  ", model.filter { MDLAsset.canImportFileExtension($0) }.joined(separator: " "))
    print("3D export:  ", model.filter { MDLAsset.canExportFileExtension($0) }.joined(separator: " "))
    let ic = MainActor.assumeIsolated { StatusMenu.icon }
    print("menu icon:", ic.size, "template:", ic.isTemplate, "from file:", NSImage(named: "MenuBarIcon") != nil)
} else if let i = args.firstIndex(of: "--render-shelf"), args.count > i + 1 {
    // Debug: draw the shelf window's contents to a PNG (layout check only; no dragging).
    _ = NSApplication.shared
    DispatchQueue.main.async {
        let files = ["/System/Library/CoreServices/Finder.app", "/etc/hosts", "/System/Library/Desktop Pictures/Solid Colors"]
        ShelfStore.shared.items = args.contains("--empty") ? [] : files.map { URL(fileURLWithPath: $0) }
        ShelfStore.shared.moveOnDrag = true
        let v = ShelfContentView(frame: NSRect(x: 0, y: 0, width: ShelfContentView.width, height: 190))
        v.reload()
        v.frame = NSRect(origin: .zero, size: v.preferredSize)
        v.appearance = NSAppearance(named: args.contains("--light") ? .aqua : .darkAqua)
        v.layoutSubtreeIfNeeded()
        v.display()
        if let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 1]))
        }
        exit(0)
    }
    NSApp.run()
} else if let i = args.firstIndex(of: "--render-settings"), args.count > i + 1 {
    // Debug: draw the Settings window to a PNG. Optional: --pane shelf|general|<wheel number>, or --welcome <page> for the guide; --height n for long pages
    _ = NSApplication.shared
    DispatchQueue.main.async {
        let store = ConfigStore.shared
        store.load()
        let ui = SettingsModel.shared
        if let j = args.firstIndex(of: "--pane"), args.count > j + 1 {
            switch args[j + 1] {
            case "shelf": ui.pane = .shelf
            case "general": ui.pane = .general
            case "menu": ui.pane = .menu
            case "dictation": ui.pane = .dictation
            case "capture": ui.pane = .capture
            case "clipboard": ui.pane = .clipboard
            case "permissions": ui.pane = .permissions
            case "news": ui.pane = .whatsNew
            default:
                let n = Int(args[j + 1]) ?? 0
                if store.config.wheels.indices.contains(n) { ui.pane = .wheel(store.config.wheels[n].id) }
            }
        }
        if let j = args.firstIndex(of: "--welcome"), args.count > j + 1 { Welcome.shared.page = Int(args[j + 1]) ?? 0 }
        let win = args.contains("--welcome") ? Welcome.shared.makeWindow() : StatusMenu.settingsWindow()
        let host = win.contentView!
        if case .wheel(let id)? = ui.pane { ui.selectedWedge = store.config.wheels.first { $0.id == id }?.wedges.first?.id }
        win.appearance = NSAppearance(named: args.contains("--dark") ? .darkAqua : .aqua)
        win.orderBack(nil)
        if let j = args.firstIndex(of: "--height"), args.count > j + 1 { host.setFrameSize(NSSize(width: 940, height: Int(args[j + 1]) ?? 680)) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 1]))
            }
            exit(0)
        }
    }
    NSApp.run()
} else if args.contains("--shelf-test") {
    // Checks what stays on the shelf after a drag out, for each operation. Run with a throwaway CFFIXED_USER_HOME.
    _ = NSApplication.shared
    let a = URL(fileURLWithPath: "/etc/hosts"), b = URL(fileURLWithPath: "/etc/paths")
    let shelf = ShelfStore.shared
    func trial(_ label: String, move: Bool, retain: Bool, op: NSDragOperation) {
        shelf.moveOnDrag = move; shelf.retainAfterDrag = retain; shelf.closeAfterDrag = false
        shelf.items = [a, b]
        shelf.dragEnded([a], operation: op)
        print("\(label): mask=\(shelf.dragMask.rawValue) left=\(shelf.items.map(\.lastPathComponent))")
    }
    trial("copy mode, copied, retain off", move: false, retain: false, op: .copy)
    trial("copy mode, copied, retain on ", move: false, retain: true, op: .copy)
    trial("move mode, moved             ", move: true, retain: true, op: .move)
    trial("move mode, copied (cross vol)", move: true, retain: false, op: .copy)
    trial("dropped nowhere              ", move: true, retain: false, op: [])
    print("copy mask is exactly .copy:", { shelf.moveOnDrag = false; return shelf.dragMask == .copy }())
} else if args.contains("--wheels") {
    // Loads wheels.json (running any migration) and lists the wheels.
    _ = NSApplication.shared
    let store = ConfigStore.shared
    store.load()
    print("schema \(store.config.schema ?? 0)")
    for w in store.config.wheels { print("\(w.isToolWheel ? "tool" : "file") \(w.name) (\(w.wedges.count) wedges)") }
    print("no files →", store.candidates(flags: nil, urls: []).map(\.name).joined(separator: ", "))
    print("one file →", store.candidates(flags: nil, urls: [URL(fileURLWithPath: "/etc/hosts")]).map(\.name).joined(separator: ", "))
} else if let i = args.firstIndex(of: "--calc"), args.count > i + 1 {
    print(Calc.evaluate(args[i + 1]).map(Calc.format) ?? "nil")
} else if let i = args.firstIndex(of: "--targets"), args.count > i + 1 {
    print(Converter.targets(for: URL(fileURLWithPath: args[i + 1])).joined(separator: " "))
} else if let i = args.firstIndex(of: "--remove-bg"), args.count > i + 1 {
    _ = NSApplication.shared
    DispatchQueue.global().async {
        do { print(try BackgroundRemoval.remove(URL(fileURLWithPath: args[i + 1])).path); fflush(stdout); _exit(0) }
        catch { print("ERROR: \(error.localizedDescription)"); fflush(stdout); _exit(1) }
    }
    dispatchMain()
} else if let i = args.firstIndex(of: "--render-editor"), args.count > i + 2 {
    // Debug: draw the Background Editor with a photo in it to a PNG. Optional: --keep (the Keep brush), --blur or --colour (a new background), --dark
    _ = NSApplication.shared
    DispatchQueue.main.async {
        let editor = BackgroundEditor.shared, win = editor.makeWindow(), host = win.contentView!
        win.appearance = NSAppearance(named: args.contains("--dark") ? .darkAqua : .aqua)
        win.orderBack(nil)
        editor.open(URL(fileURLWithPath: args[i + 2]))
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { timer in
            MainActor.assumeIsolated {
                guard editor.small != nil || editor.file == nil else { return }
                if args.contains("--keep") { editor.tool = .keep }
                if args.contains("--blur") { editor.use(.blur) }
                if args.contains("--colour") { editor.colour = .orange; editor.use(.colour) }
                timer.invalidate()
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    host.layoutSubtreeIfNeeded()
                    if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                        host.cacheDisplay(in: host.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 1]))
                    }
                    exit(editor.small == nil ? 1 : 0)
                }
            }
        }
    }
    NSApp.run()
} else if let i = args.firstIndex(of: "--render-files"), args.count > i + 1 {
    // Debug: draw the file window to a PNG. Optional: a file, --edit or --convert, --dark
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    DispatchQueue.main.async {
        let desk = FileDesk.shared, win = desk.makeWindow(), host = win.contentView!
        win.appearance = NSAppearance(named: args.contains("--dark") ? .darkAqua : .aqua)
        win.center()
        win.orderFrontRegardless()
        let file = args.count > i + 2 && !args[i + 2].hasPrefix("--") ? URL(fileURLWithPath: args[i + 2]) : nil
        if let file { desk.open([file], as: args.contains("--edit") ? .edit : args.contains("--convert") ? .convert : .view) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { timer in
                MainActor.assumeIsolated {
                    guard desk.status == nil else { return }
                    timer.invalidate()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                        // A picture of the real window has the parts in it that other processes draw.
                        let shot = Process()
                        shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                        shot.arguments = ["-x", "-o", "-l\(win.windowNumber)", args[i + 1]]
                        try? shot.run()
                        shot.waitUntilExit()
                        if !FileManager.default.fileExists(atPath: args[i + 1]), let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                            print("drawn without the screen")
                            host.cacheDisplay(in: host.bounds, to: rep)
                            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 1]))
                        }
                        if let problem = desk.problem { print("PROBLEM \(problem)") }
                        fflush(stdout)
                        exit(file != nil && desk.problem != nil ? 1 : 0)
                    }
                }
            }
        }
    }
    NSApp.run()
} else if let i = args.firstIndex(of: "--convert"), args.count > i + 2 {
    _ = NSApplication.shared
    DispatchQueue.global().async {
        do {
            for out in try Converter.convert(URL(fileURLWithPath: args[i + 1]), to: args[i + 2]) { print(out.path) }
            fflush(stdout); _exit(0)
        } catch { print("ERROR: \(error.localizedDescription)"); fflush(stdout); _exit(1) }
    }
    dispatchMain()
} else if let i = args.firstIndex(of: "--render"), args.count > i + 1 {
    // Debug: render the wheel UI to a PNG (no screen access needed).
    _ = NSApplication.shared
    DispatchQueue.main.async {
        let store = ConfigStore.shared
        store.config = .sample
        let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        var file = finder
        if let f = args.firstIndex(of: "--file"), args.count > f + 1 { file = URL(fileURLWithPath: args[f + 1]) }
        let urls = args.contains("--no-files") ? [] : [file]
        let wheels = store.candidates(flags: nil, urls: urls)
        let idx = args.count > i + 2 ? Int(args[i + 2]) ?? 0 : 0
        let state = WheelState()
        state.wheel = wheels[min(idx, wheels.count - 1)]
        state.names = wheels.map(\.name)
        state.currentIndex = idx
        state.fileCount = urls.count
        state.dragging = args.contains("--dragging")
        if let h = args.firstIndex(of: "--hover"), args.count > h + 1 { state.hovered = Int(args[h + 1]) }
        ShelfStore.shared.items = [finder]
        let view = WheelRoot(state: state).background(Color(white: 0.35)).environment(\.colorScheme, .dark)
        let r = ImageRenderer(content: view)
        r.scale = 2
        if let img = r.cgImage, let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: args[i + 1]))
        }
        exit(0)
    }
    NSApp.run()
} else {
    // First run: bring over the settings of the three apps this one replaces. Their keys don't collide.
    let defaults = UserDefaults.standard
    if !defaults.bool(forKey: "migratedDefaults") {
        for domain in ["app.spoke.Spoke", "local.quill.dictation", "local.scrollshot"] {
            for (key, value) in defaults.persistentDomain(forName: domain) ?? [:] where defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
        }
        defaults.set(true, forKey: "migratedDefaults")
    }
    MainActor.assumeIsolated { AppDelegate.main() }
}
