import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A key plus Carbon modifiers.
struct Combo: Equatable {
    var code: UInt32
    var mods: UInt32
    var label: String

    init(_ code: Int, _ mods: Int, _ label: String) { self.init(code: UInt32(code), mods: UInt32(mods), label: label) }
    init(code: UInt32, mods: UInt32, label: String) { self.code = code; self.mods = mods; self.label = label }

    var flags: NSEvent.ModifierFlags {
        var out: NSEvent.ModifierFlags = []
        for (carbon, flag) in [(controlKey, NSEvent.ModifierFlags.control), (optionKey, .option), (shiftKey, .shift), (cmdKey, .command)]
        where mods & UInt32(carbon) != 0 { out.insert(flag) }
        return out
    }
    /// What a menu item can show; nil for keys with no single character.
    var menuKey: String? {
        if code == UInt32(kVK_Space) { return " " }
        if code == UInt32(kVK_Return) { return "\r" }
        let name = label.drop { "⌃⌥⇧⌘ ".contains($0) }
        return name.count == 1 ? name.lowercased() : nil
    }
    /// macOS keeps some keys for itself, such as ⌃⌥Space with two keyboard languages. An app may still register them, but never hears of them.
    var usedByMacOS: Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let all = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        return all.contains {
            $0[kHISymbolicHotKeyEnabled as String] as? Bool == true && $0[kHISymbolicHotKeyCode as String] as? Int == Int(code)
                && $0[kHISymbolicHotKeyModifiers as String] as? Int == Int(mods)
        }
    }
}

/// Every keyboard shortcut the settings can record or remove. Removing one keeps its action.
@MainActor
enum Shortcut: String, CaseIterable {
    case dictate, finder, tools, scroll, qr, screenText, stop, cleanLinks, pasteClean, pasteOneLine

    var title: String {
        switch self {
        case .dictate: return "Dictate"
        case .finder: return "Open wheel"
        case .tools: return "Open tools wheel"
        case .scroll: return "Scrolling capture"
        case .qr: return "Read QR code"
        case .screenText: return "Copy text from the screen"
        case .stop: return "Stop capture"
        case .cleanLinks: return "Clean links on the clipboard"
        case .pasteClean: return "Paste cleaned"
        case .pasteOneLine: return "Paste as one line"
        }
    }

    var standard: Combo {
        switch self {
        case .dictate: return Combo(kVK_Space, optionKey, "⌥ Space")
        case .finder: return Combo(kVK_ANSI_W, controlKey | optionKey, "⌃⌥W")
        case .tools: return Combo(kVK_ANSI_E, controlKey | optionKey, "⌃⌥E")
        case .scroll: return Combo(kVK_ANSI_S, controlKey | optionKey, "⌃⌥S")
        case .qr: return Combo(kVK_ANSI_Q, controlKey | optionKey, "⌃⌥Q")
        case .screenText: return Combo(kVK_ANSI_T, controlKey | optionKey, "⌃⌥T")
        case .stop: return Combo(kVK_Return, 0, "Return")
        case .cleanLinks: return Combo(kVK_ANSI_U, controlKey | optionKey, "⌃⌥U")
        case .pasteClean: return Combo(kVK_ANSI_P, controlKey | cmdKey, "⌃⌘P")
        case .pasteOneLine: return Combo(kVK_ANSI_P, controlKey | optionKey | cmdKey, "⌃⌥⌘P")
        }
    }

    private static var saved: [String: [String: Any]] {
        get { UserDefaults.standard.dictionary(forKey: "shortcuts") as? [String: [String: Any]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "shortcuts") }
    }

    /// nil means the user removed it.
    var combo: Combo? {
        get {
            switch self {
            case .dictate:
                let p = Prefs.shared
                return p.shortcutLabel.isEmpty ? nil : Combo(code: p.keyCode, mods: p.modifiers, label: p.shortcutLabel)
            case .finder:
                return ConfigStore.shared.config.finderHotkey?.combo
            default:
                guard let v = Self.saved[rawValue] else {
                    // Newer than the others, so they give way to a shortcut that already uses these keys.
                    // They don't ask each other about their standard keys, or the asking would never end.
                    let newer = [Shortcut.tools, .screenText]
                    let taken = newer.contains(self) && Self.allCases.contains {
                        guard $0 != self, !newer.contains($0) || Self.saved[$0.rawValue] != nil, let other = $0.combo else { return false }
                        return other.code == standard.code && other.mods == standard.mods
                    }
                    return taken ? nil : standard
                }
                guard let code = v["code"] as? Int, let mods = v["mods"] as? Int, let label = v["label"] as? String else { return nil }
                return Combo(code, mods, label)
            }
        }
        nonmutating set {
            switch self {
            case .dictate:
                let p = Prefs.shared
                if let c = newValue { p.keyCode = c.code; p.modifiers = c.mods }
                p.shortcutLabel = newValue?.label ?? ""
            case .finder:
                // wheels.json stores the key by name, so only the names it knows can be used here.
                ConfigStore.shared.config.finderHotkey = newValue.flatMap { c in
                    KeyCodes.map.first { $0.value == c.code }.map { name in
                        HotKeySpec(modifiers: Mod.allCases.filter { c.mods & $0.carbon != 0 }, key: name.key)
                    }
                }
            default:
                Self.saved[rawValue] = newValue.map { ["code": Int($0.code), "mods": Int($0.mods), "label": $0.label] } ?? [:]
            }
        }
    }

    /// The other shortcut that already has these keys.
    static func holder(of keys: Combo, besides one: Shortcut) -> Shortcut? {
        allCases.first { $0 != one && $0.combo?.code == keys.code && $0.combo?.mods == keys.mods }
    }

    private static var registered: [UInt32] = []

    /// The always-on shortcuts. Dictation, the wheel and Stop register themselves where they are used.
    static func registerGlobal() {
        registered.forEach { HotKeyCenter.shared.unregister($0) }
        registered = []
        let actions: [(Shortcut, () -> Void)] = [
            (.tools, { AppDelegate.shared?.showTools() }),
            (.scroll, { ScrollShot.shared.begin() }),
            (.qr, { ScrollShot.shared.begin(.qr) }),
            (.screenText, { ScrollShot.shared.begin(.text) }),
            (.cleanLinks, { ClipboardActions.cleanLinks() }),
            (.pasteClean, { ClipboardActions.paste() }),
            (.pasteOneLine, { ClipboardActions.paste(oneLine: true) }),
        ]
        for (shortcut, action) in actions {
            guard let c = shortcut.combo else { continue }
            if let id = HotKeyCenter.shared.register(keyCode: c.code, modifiers: c.mods, handler: { MainActor.assumeIsolated { action() } }) {
                registered.append(id)
            } else {
                Toast.show("\(c.label) is used by another app", ok: false)
            }
        }
    }
}

/// Records the next key press for one shortcut. All global shortcuts are off meanwhile, so they reach the window.
@MainActor @Observable
final class ShortcutRecorder {
    static let shared = ShortcutRecorder()
    private(set) var recording: Shortcut?
    private(set) var problem = ""
    private(set) var changes = 0   // lets views redraw after a change
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []

    func start(_ shortcut: Shortcut) {
        cancel()
        problem = ""
        recording = shortcut
        NSApp.keyWindow?.makeFirstResponder(nil)      // so that a click in the search field ends the recording
        HotKeyCenter.shared.pause()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.capture(event) }
            return nil
        }
        // Never leave the shortcuts off: leaving the window or the app ends recording.
        observers = [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification, NSApplication.didResignActiveNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { ShortcutRecorder.shared.cancel() }
            }
        }
    }

    func cancel() {
        guard recording != nil else { return }
        recording = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        HotKeyCenter.shared.resume()
    }

    func remove(_ shortcut: Shortcut) {
        cancel()
        problem = ""
        apply(nil, to: shortcut)
    }

    func capture(_ event: NSEvent) {
        guard let shortcut = recording else { return }
        if event.keyCode == UInt16(kVK_Escape) { return cancel() }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // A bare key would hijack typing. Stop only listens while a capture runs, and F-keys type nothing.
        let isFunctionKey = event.modifierFlags.contains(.function) && Self.name(for: event).hasPrefix("F")
        if shortcut != .stop, !isFunctionKey, flags.isDisjoint(with: [.command, .option, .control]) {
            problem = "Use ⌃, ⌥ or ⌘ with a key"
            return NSSound.beep()
        }
        var mods = 0, symbols = ""
        for (flag, carbon, symbol) in [(NSEvent.ModifierFlags.control, controlKey, "⌃"), (.option, optionKey, "⌥"),
                                       (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")] where flags.contains(flag) {
            mods |= carbon; symbols += symbol
        }
        let combo = Combo(code: UInt32(event.keyCode), mods: UInt32(mods), label: symbols + (symbols.isEmpty ? "" : " ") + Self.name(for: event))
        if let other = Shortcut.holder(of: combo, besides: shortcut) {
            problem = "\(combo.label) is already used by \(other.title)"
            return NSSound.beep()
        }
        if shortcut == .finder, !KeyCodes.map.values.contains(combo.code) {
            problem = "The wheel needs a letter, number, Space, Tab or Return"
            return NSSound.beep()
        }
        cancel()
        problem = ""
        apply(combo, to: shortcut)
    }

    private func apply(_ combo: Combo?, to shortcut: Shortcut) {
        shortcut.combo = combo
        switch shortcut {
        case .dictate: SettingsWindow.shared.onShortcut?()
        case .finder: ConfigStore.shared.save()   // writes wheels.json and re-registers the hotkey
        default: break
        }
        Shortcut.registerGlobal()      // always: keys that became free may belong to a newer shortcut
        changes += 1
    }

    private static func name(for event: NSEvent) -> String {
        let named: [Int: String] = [kVK_Space: "Space", kVK_Return: "Return", kVK_Tab: "Tab", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
                                    kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
        if let name = named[Int(event.keyCode)] { return name }
        let keys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
        if let i = keys.firstIndex(of: Int(event.keyCode)) { return "F\(i + 1)" }
        return (event.characters(byApplyingModifiers: []) ?? "?").uppercased()
    }
}

/// Click the shortcut to record a new one; ✕ removes it and keeps the action.
struct ShortcutField: View {
    let shortcut: Shortcut
    private var recorder: ShortcutRecorder { .shared }

    var body: some View {
        let _ = recorder.changes
        let combo = shortcut.combo
        HStack(spacing: 6) {
            Button {
                recorder.recording == shortcut ? recorder.cancel() : recorder.start(shortcut)
            } label: {
                Text(recorder.recording == shortcut ? "Press keys… (Esc cancels)" : combo?.label ?? "Record shortcut")
                    .foregroundStyle(combo == nil && recorder.recording != shortcut ? .secondary : .primary)
                    .frame(minWidth: 130)
            }
            Button { recorder.remove(shortcut) } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .opacity(combo == nil ? 0 : 1).disabled(combo == nil)
                .help("Remove this shortcut").accessibilityLabel("Remove shortcut")
        }
        .fixedSize()
        // Switching panes does not resign the window, and the shortcuts are off while recording.
        .onDisappear { if recorder.recording == shortcut { recorder.cancel() } }
    }
}

/// A titled row, with what went wrong under the one being recorded.
struct ShortcutRow: View {
    let shortcut: Shortcut

    var body: some View {
        let _ = ShortcutRecorder.shared.changes
        LabeledContent(shortcut.title) {
            VStack(alignment: .trailing) {
                ShortcutField(shortcut: shortcut)
                if ShortcutRecorder.shared.recording == shortcut, !ShortcutRecorder.shared.problem.isEmpty {
                    Text(ShortcutRecorder.shared.problem).font(.caption).foregroundStyle(.red)
                } else if shortcut.combo?.usedByMacOS == true {
                    Text("macOS uses these keys itself. Choose others.").font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .setting(Setting(shortcut))
    }
}
