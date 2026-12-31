import AppKit
import SwiftUI

/// One thing in Settings that the search can find. The pages take their titles and texts from here, so both always say the same.
struct Setting: Hashable {
    let pane: SettingsPane
    let title: String
    /// The text under it on its page.
    let about: String
    /// Other words that people may type.
    let words: String
    /// In Dictation: the tab it is on, and what is written there if that isn't the title.
    let tab: Int?, label: String

    init(_ pane: SettingsPane, _ title: String, _ about: String = "", words: String = "", tab: Int? = nil, label: String? = nil) {
        self.pane = pane; self.title = title; self.about = about; self.words = words; self.tab = tab; self.label = label ?? title
    }

    /// The page, as the search results show it.
    @MainActor var place: String { tab.map { "\(pane.name) · \(SettingsWindow.tabItems[$0])" } ?? pane.name }
}

// MARK: - What there is to find

extension Setting {
    static let login = Setting(.general, "Open at login", words: "start startup launch boot automatically")
    static let welcome = Setting(.general, "Show the Welcome Guide", words: "help tour introduction")
    static let updates = Setting(.general, "Updates", words: "version beta test check now install download release")
    static let autoUpdates = Setting(.general, "Check for updates automatically", "Asks GitHub once a day for the list of versions, also while Mac Hub stays open. The menu-bar icon turns blue when a new version is out. Mac Hub installs it only when you click, and only when it carries Mac Hub's own signature. GitHub sees your internet address, as any website does, and nothing else about you or this Mac.")

    static let resetMenu = Setting(.menu, "Reset Menu", "Icons are SF Symbol names. Leave a field empty for the default. Settings and Quit always show.")

    static let wheelsOn = Setting(.wheels, "Enable wheels", words: "disable turn on off")
    static let tapKeys = Setting(.wheels, "Tap keys together", "Press two or more of these keys together and let go, without another key: it does the same as “Open wheel”.", words: "shortcuts hotkeys modifiers accessibility")
    /// The search leads here for what is on the page of each wheel.
    static let yourWheels = Setting(.wheels, "Your wheels", "Drag them into the order you want: wheels with the same keys follow each other in this order.",
                                    words: "new add delete remove edit rename reorder import export share slices apps actions convert snippets links modifiers also opens when you drag files and hold include wedges from")
    static let wheelSize = Setting(.wheels, "Wheel size", words: "bigger smaller large small scale")
    static let dropArc = Setting(.wheels, "Shelf drop arc above the wheel (while dragging)")
    static let haptics = Setting(.wheels, "Haptic feedback", words: "vibration trackpad")
    static let configuration = Setting(.wheels, "Configuration", words: "wheels.json file open reveal reload reset defaults backup")

    static let edgeOpens = Setting(.shelf, "Open the shelf when a dragged file reaches a screen edge")
    static let edge = Setting(.shelf, "Edge", "Hold a dragged file at that edge for a moment and the shelf slides in next to the pointer.", words: "screen side left right top bottom")
    static let dragOut = Setting(.shelf, "Dragging a file out", "Copy leaves the original where it was. Move takes it out of its folder when you drop it. The same switch is in the shelf's header.", words: "copies moves")
    static let retain = Setting(.shelf, "Retain contents after dragging out", words: "keep files")
    static let closeShelf = Setting(.shelf, "Close shelf after dragging contents out", words: "hide")
    static let minimize = Setting(.shelf, "Minimize inactive shelf", "The shelf shrinks to its header while the pointer is away and opens again when it returns. The shelf closes by itself when it is empty.", words: "collapse smaller hide")
    static let showShelf = Setting(.shelf, "Show Shelf", words: "open reopen last")

    static let openIn = Setting(.fileDesk, "Files open in", "In Edit you can change them at once. A file that can't be edited opens in View.", words: "start default view edit mode open with finder")
    static let recentFiles = Setting(.fileDesk, "Show recent files", "The last 8 files, on the first page of the window. While this is off, new ones aren't remembered.", words: "history clear hide privacy last")
    static let saveCopies = Setting(.fileDesk, "Save puts your changes", "In the file itself, the version from before goes to the Trash. A photo without its background always becomes a new file.", words: "saving overwrite over original copy copies trash backup")
    static let convertTo = Setting(.fileDesk, "Converted files go", "For files that you convert in this window. The wheels always put them beside the original.", words: "convert folder output destination save location")
    static let stlThickness = Setting(.fileDesk, "Thickness of STL models", words: "3d print printing svg drawing plate height mm millimetres millimeters")
    static let stlSide = Setting(.fileDesk, "Longer side of STL models", "For drawings (SVG) that become models for 3D printing, also from the wheels. The longer side only counts for a drawing without a size of its own.", words: "3d print printing size width length mm millimetres millimeters")
    static let textSize = Setting(.fileDesk, "Text size", "For plain text, Markdown and code in Edit. Documents with styles keep their own sizes.", words: "font bigger smaller editor")
    static let cutOut = Setting(.fileDesk, "A cut-out starts with", "What is behind a photo when you remove its background in the editor. Remove Background on the wheels always leaves it see-through.", words: "background remove remover transparent colour color blur white picture photo")

    static let autoLinks = Setting(.clipboard, "Clean links as you copy them", "Tracking parameters are removed with the ClearURLs rules; affiliate tags are kept. Passwords, files, pictures and styled text are left alone.", words: "automatic urls privacy")
    static let autoTidy = Setting(.clipboard, "Tidy copied text (colour codes, borders, prompts)", "Line breaks are kept. To join wrapped lines, use Paste cleaned.", words: "automatic color terminal")

    static let saveTo = Setting(.capture, "Save captures to", words: "desktop clipboard pdf png screenshots folder destination")

    static let mode = Setting(.dictation, "Dictation mode", words: "hold to talk press to toggle push", tab: 0, label: "Mode")
    static let microphone = Setting(.dictation, "Microphone", words: "input audio device", tab: 0)
    static let speechModel = Setting(.dictation, "Speech model", "Speech is transcribed on this Mac, and cleanup runs on a local Ollama model, unless you turn on OpenRouter below.", words: "parakeet apple download recognition", tab: 0)
    static let cleanupModel = Setting(.dictation, "Cleanup model", words: "ollama ai local tidy", tab: 0)
    static let language = Setting(.dictation, "Language", words: "spoken english arabic", tab: 0)
    static let apiKey = Setting(.dictation, "OpenRouter API key", "Use your own OpenRouter account for either job or both. What you tick is sent to OpenRouter and to the company that runs the model: your recording for speech, your text and your Cleanup notes for tidying, and your vocabulary with either. OpenRouter charges your account.", words: "online cloud", tab: 0, label: "API key")
    static let onlineSpeech = Setting(.dictation, "Recognise speech online", words: "openrouter recognize cloud internet", tab: 0, label: "Recognise speech online with")
    static let onlineTidy = Setting(.dictation, "Tidy text online", words: "openrouter cleanup cloud internet ai", tab: 0, label: "Tidy text online with")
    static let floatingBar = Setting(.dictation, "Show the floating bar", "The capsule that appears while you dictate.", words: "overlay", tab: 0)
    static let barPosition = Setting(.dictation, "Floating bar position", words: "overlay top bottom left right center", tab: 0, label: "Position")
    static let bubble = Setting(.dictation, "Text bubble above the floating bar", words: "overlay show", tab: 0, label: "Show the text bubble above it")
    static let barButtons = Setting(.dictation, "Show ✕ cancel and ✓ done buttons", words: "floating bar overlay", tab: 0)
    static let output = Setting(.dictation, "After dictating", words: "output paste copy clipboard", tab: 0)
    static let notes = Setting(.dictation, "Cleanup notes", words: "prompt instructions ai", tab: 0)
    static let cleanupLevel = Setting(.dictation, "Cleanup you choose", words: "none light medium ums filler", tab: 1)
    static let tone = Setting(.dictation, "A style for every app", "Mac Hub picks the tone from the app you dictate into. Casual drops the final period, very casual drops capitals too, and formal leaves your words alone. Tones apply to English.", words: "personal work email", tab: 1)
    static let vocabulary = Setting(.dictation, "Vocabulary", "Fix names and jargon. “post gress” → “Postgres”. Replacements run after cleanup, and your words also guide the cleanup model.", words: "dictionary spelling", tab: 2)
    static let history = Setting(.dictation, "History", "Dictations stay on this Mac, with the raw and the cleaned text.", words: "past copy original delete clear", tab: 3)
    static let insights = Setting(.dictation, "Insights", "Counted from your history on this Mac.", words: "statistics numbers", tab: 4)

    static let fixed = [
        login, welcome, updates, autoUpdates, resetMenu, wheelsOn, tapKeys, yourWheels, wheelSize, dropArc, haptics, configuration,
        edgeOpens, edge, dragOut, retain, closeShelf, minimize, showShelf, openIn, recentFiles, saveCopies, convertTo, stlThickness, stlSide, textSize, cutOut, mode, microphone, speechModel, cleanupModel, language,
        apiKey, onlineSpeech, onlineTidy, floatingBar, barPosition, bubble, barButtons, output, notes, cleanupLevel, tone, vocabulary,
        history, insights, autoLinks, autoTidy, saveTo,
    ]

    @MainActor init(_ shortcut: Shortcut) {
        let keys = "shortcuts hotkeys keyboard "
        switch shortcut {
        case .dictate:
            self.init(.dictation, shortcut.title, "Hold the shortcut and release, or press once to start and again to stop. The text lands in the app you were using.", words: keys, tab: 0, label: "Shortcut")
        case .finder:
            self.init(.wheels, shortcut.title, "Opens the wheels for the files selected in Finder, or the tool wheels when nothing is selected. Asks for Automation permission once.", words: keys)
        case .tools:
            self.init(.wheels, shortcut.title, "Opens the tool wheels, also when files are selected in Finder. Click the middle or press Tab for the next wheel, and press the keys again to close it.", words: keys)
        case .scroll: self.init(.capture, shortcut.title, words: keys + "screenshot long page")
        case .qr: self.init(.capture, shortcut.title, words: keys + "scan")
        case .screenText: self.init(.capture, shortcut.title, words: keys + "ocr recognise recognize")
        case .stop: self.init(.capture, shortcut.title, words: keys)
        case .cleanLinks, .pasteClean, .pasteOneLine: self.init(.clipboard, shortcut.title, words: keys)
        }
    }

    init(_ permission: Permission) { self.init(.permissions, permission.title, permission.purpose, words: "allow access privacy" + (permission == .accessibility ? " accessibility" : "")) }   // its name before macOS 27
    init(_ entry: MenuEntry) { self.init(.menu, entry.title, words: "icons symbols show hide") }
    init(_ wheel: Wheel) { self.init(.wheel(wheel.id), wheel.name) }

    /// In the order of the results: pages first, and last the menu lines, which repeat what the pages call the same.
    @MainActor static func all(_ wheels: [Wheel]) -> [Setting] {
        SettingsPane.pages.map { Setting($0, $0.name, words: $0.words) } + wheels.map(Setting.init) + Shortcut.allCases.map(Setting.init) + fixed
            + Permission.allCases.map(Setting.init) + MenuEntries.all.map(Setting.init)
    }

    /// Everything that has all the typed words: first in its title, then in its text, its page or its other words. Those count from
    /// their beginning, so that "edge" doesn't find "wedges".
    @MainActor static func hits(_ typed: String, _ wheels: [Wheel]) -> [Setting] {
        func parts(_ text: String) -> [Substring] { text.split { $0.isWhitespace || $0.isPunctuation } }
        let query = parts(typed)
        guard !query.isEmpty else { return [] }
        let all = all(wheels)
        let named = all.filter { one in query.allSatisfy { one.title.localizedStandardContains($0) } }
        let related = all.filter { one in
            let text = " " + parts([one.title, one.label, one.about, one.words, one.place].joined(separator: " ")).joined(separator: " ")
            return !named.contains(one) && query.allSatisfy { text.localizedStandardContains(" " + $0) }
        }
        return named + related
    }
}

extension SettingsPane {
    static let app: [SettingsPane] = [.general, .menu, .permissions], files: [SettingsPane] = [.wheels, .shelf, .fileDesk]
    static let text: [SettingsPane] = [.dictation, .clipboard, .capture], about: [SettingsPane] = [.whatsNew]
    static let pages = app + files + text + about

    var name: String {
        switch self {
        case .wheels, .wheel: "Wheels"
        case .shelf: "Shelf"
        case .fileDesk: "File Editor & Viewer"
        case .general: "General"
        case .menu: "Menu Bar"
        case .dictation: "Dictation"
        case .capture: "Screen Capture"
        case .clipboard: "Clipboard"
        case .permissions: "Permissions"
        case .whatsNew: "What's New"
        }
    }
    var symbol: String {
        switch self {
        case .wheels, .wheel: "circle.hexagongrid"
        case .shelf: "tray.full"
        case .fileDesk: "doc.text.magnifyingglass"
        case .general: "gearshape"
        case .menu: "menubar.rectangle"
        case .dictation: "mic"
        case .capture: "camera.viewfinder"
        case .clipboard: "clipboard"
        case .permissions: "lock.shield"
        case .whatsNew: "sparkles"
        }
    }
    fileprivate var words: String {
        switch self {
        case .dictation: "speech voice"
        case .fileDesk: "background editor remover convert converter photos"
        case .capture: "screenshots"
        case .permissions: "privacy security allow access"
        case .whatsNew: "whats versions changes roadmap planned releases about"
        default: ""
        }
    }
}

// MARK: - Showing what was found

@MainActor extension SettingsModel {
    var hits: [Setting] { Setting.hits(search, ConfigStore.shared.config.wheels) }

    /// Opens the page of a setting. The page scrolls to it, and it stays marked for a moment.
    func show(_ setting: Setting) {
        pane = setting.pane
        if let tab = setting.tab { dictationTab = tab }
        found = setting
        marking = true
        finds += 1
        let mine = finds
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if self.finds == mine { self.marking = false } }
    }

    /// From the search field: 0 opens the chosen result or the first one, 1 the next and -1 the one before.
    func step(_ by: Int) {
        let hits = hits
        guard !hits.isEmpty else { return }
        let now = found.flatMap { hits.firstIndex(of: $0) } ?? -1
        let hit = hits[min(max(now + by, 0), hits.count - 1)]
        show(hit)
        AccessibilityNotification.Announcement("\(hit.title), \(hit.place)").post()      // the focus stays in the field
    }
}

extension View {
    /// Lets the search scroll to this and mark it.
    func setting(_ setting: Setting) -> some View {
        let on = SettingsModel.shared.marking && SettingsModel.shared.found == setting
        return background {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(on ? 0.3 : 0)).padding(-6)
                .animation(.easeInOut(duration: 0.3), value: on)
        }
        .id(setting)
    }
}

/// The text under a setting.
struct About: View {
    let setting: Setting
    init(_ setting: Setting) { self.setting = setting }
    var body: some View { Text(setting.about).font(.caption).foregroundStyle(.secondary) }
}

struct SearchResults: View {
    @Bindable var ui: SettingsModel

    var body: some View {
        let hits = ui.hits
        if hits.isEmpty {
            ContentUnavailableView.search(text: ui.search).frame(maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                List {
                    ForEach(hits, id: \.self) { hit in
                        let on = ui.found == hit && ui.pane == hit.pane
                        // A button and not the list's own selection: that ignores a second click on the same line.
                        Button { ui.show(hit) } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(hit.title).lineLimit(3)
                                    if hit.place != hit.title { Text(hit.place).font(.caption).opacity(0.7) }
                                }
                                .foregroundStyle(on ? Color.white : .primary)
                            } icon: { Image(systemName: hit.pane.symbol).foregroundStyle(on ? Color.white : .secondary) }
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                        .listRowBackground(SidebarMark(on: on))
                    }
                }
                .listStyle(.sidebar).scrollContentBackground(.hidden)
                .onChange(of: ui.found) { _, now in if let now { proxy.scrollTo(now) } }
            }
        }
    }
}

/// The blue behind the chosen line of the sidebar.
struct SidebarMark: View {
    let on: Bool
    var body: some View { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(on ? Color.accentColor : .clear).padding(.horizontal, 8) }
}

/// AppKit's own search field: the ✕, Esc and the name for VoiceOver come with it.
struct SearchField: NSViewRepresentable {
    let ui: SettingsModel

    final class Field: NSSearchField {
        /// ⌘F, by what the keyboard types with ⌘: other alphabets have no F of their own.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
                  event.characters(byApplyingModifiers: .command)?.lowercased() == "f" else { return super.performKeyEquivalent(with: event) }
            return window?.makeFirstResponder(self) ?? false
        }
        override func becomeFirstResponder() -> Bool {
            ShortcutRecorder.shared.cancel()      // it would take what is typed here
            return super.becomeFirstResponder()
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        let ui: SettingsModel
        init(_ ui: SettingsModel) { self.ui = ui }
        @objc func typed(_ field: NSSearchField) { if ui.search != field.stringValue { ui.search = field.stringValue } }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.insertNewline): ui.step(0)
            case #selector(NSResponder.moveDown): ui.step(1)
            case #selector(NSResponder.moveUp): ui.step(-1)
            default: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(ui) }
    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.placeholderString = "Search"
        field.sendsSearchStringImmediately = true
        field.target = context.coordinator
        field.action = #selector(Coordinator.typed)
        field.delegate = context.coordinator
        return field
    }
    func updateNSView(_ field: Field, context: Context) { if field.stringValue != ui.search { field.stringValue = ui.search } }
}
