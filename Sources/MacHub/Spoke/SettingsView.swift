import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

/// What the settings sidebar can show.
enum SettingsPane: Hashable {
    /// All wheels, or the page of one.
    case wheels, wheel(UUID)
    case shelf
    case general
    case menu, dictation, capture, clipboard, permissions, whatsNew
}

/// UI-only state lives here (SwiftUI's @State macro needs full Xcode; this builds with plain Command Line Tools too).
@Observable
final class SettingsModel {
    static let shared = SettingsModel()
    var pane = SettingsPane.wheels
    var selectedWheel: UUID?
    var selectedWedge: UUID?
    var dictationTab = 0
    /// Goes up when a permission may have changed, which redraws the Permissions page.
    var permissionChecks = 0
    var autoLinks = true { didSet { MainActor.assumeIsolated { ClipboardWatcher.cleanLinks = autoLinks } } }
    var autoTidy = true { didSet { MainActor.assumeIsolated { ClipboardWatcher.tidyText = autoTidy } } }
    var menuHidden = MenuEntries.hidden { didSet { MenuEntries.hidden = menuHidden } }
    var menuIcons = MenuEntries.icons { didSet { MenuEntries.icons = menuIcons } }
    var captureDestination = destination { didSet { destination = captureDestination } }
}

struct SettingsView: View {
    @Bindable var store: ConfigStore
    @Bindable var ui = SettingsModel.shared

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(ui: ui).frame(width: 236)
            Group {
            switch ui.pane {
            case .wheels:
                WheelsPane(store: store, ui: ui)
            case .wheel(let id):
                if let i = store.config.wheels.firstIndex(where: { $0.id == id }) {
                    WheelEditor(store: store, ui: ui, index: i)
                } else {
                    WheelsPane(store: store, ui: ui)
                }
            case .shelf:
                ShelfPane()
            case .general:
                GeneralPane()
            case .menu:
                MenuPane(ui: ui)
            case .dictation:
                DictationPane(ui: ui)
            case .capture:
                CapturePane(ui: ui)
            case .clipboard:
                ClipboardPane(ui: ui)
            case .permissions:
                PermissionsPane(ui: ui)
            case .whatsNew:
                WhatsNewPane()
            }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 900, minHeight: 620)
        .onChange(of: store.config) { _, _ in store.save() }
        .onAppear { NSApp.activate(ignoringOtherApps: true) }
    }
}

// MARK: - Sidebar

struct SettingsSidebar: View {
    @Bindable var ui: SettingsModel

    private static let pages: [(SettingsPane, String, String)] = [
        (.wheels, "Wheels", "circle.hexagongrid"), (.menu, "Menu Bar", "menubar.rectangle"), (.general, "General", "gearshape"), (.dictation, "Dictation", "mic"),
        (.capture, "Screen Capture", "camera.viewfinder"), (.clipboard, "Clipboard", "clipboard"), (.shelf, "Shelf", "tray.full"),
        (.permissions, "Permissions", "lock.shield"), (.whatsNew, "What's New", "sparkles"),
    ]

    /// The chosen page is blue like the slice you point at, also when another window is in front.
    private func row(_ pane: SettingsPane, _ symbol: String, _ label: String) -> some View {
        var on = ui.pane == pane
        if case .wheel = ui.pane, pane == .wheels { on = true }
        return Label { Text(label).foregroundStyle(on ? Color.white : .primary) } icon: { Image(systemName: symbol).foregroundStyle(on ? Color.white : .secondary) }
            .listRowBackground(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(on ? Color.accentColor : .clear).padding(.horizontal, 8))
            .tag(pane)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 38, height: 38).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Mac Hub").font(.title3.weight(.semibold))
                    Text(AppVersion.label).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
            list
        }
    }

    private var list: some View {
        // A single wheel's page has no line here, so a click on Wheels goes back to all of them.
        List(selection: Binding(get: { Optional(ui.pane) }, set: { if let pane = $0 { ui.pane = pane } })) {
            ForEach(Self.pages, id: \.0) { page in row(page.0, page.2, page.1) }
        }
        .listStyle(.sidebar).scrollContentBackground(.hidden)
    }
}

// MARK: - Wheels

/// Settings → Wheels: the keys that open them, the wheels themselves, and what they share.
struct WheelsPane: View {
    @Bindable var store: ConfigStore
    @Bindable var ui: SettingsModel

    var body: some View {
        Page(title: "Wheels") {
            Card {
                Toggle("Enable wheels", isOn: $store.enabled)
            }
            Card(title: "Keys", symbol: "command") {
                ShortcutRow(shortcut: .finder)
                Text("Opens the wheels for the files selected in Finder, or the tool wheels when nothing is selected. Asks for Automation permission once.")
                    .font(.caption).foregroundStyle(.secondary)
                ShortcutRow(shortcut: .tools)
                Text("Opens the tool wheels, also when files are selected in Finder. Click the middle or press Tab for the next wheel, and press the keys again to close it.")
                    .font(.caption).foregroundStyle(.secondary)
                KeyList(title: "Tap keys together", add: "Add Other Keys", keys: Binding(
                    get: { store.config.keysAlone ?? [] }, set: { store.config.keysAlone = $0 }))
                Text("Press two or more of these keys together and let go, without another key: it does the same as “Open wheel”.")
                    .font(.caption).foregroundStyle(.secondary)
                if !(store.config.keysAlone ?? []).filter({ $0.count > 1 }).isEmpty, !AXIsProcessTrusted() {
                    HStack {
                        Label("Needs Accessibility, so that Mac Hub can see these keys in other apps.", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                        Spacer()
                        Button("Allow…") { Task { await Permission.accessibility.request() } }
                    }
                }
            }
            Card(title: "Your wheels", symbol: "circle.hexagongrid") {
                List(selection: $ui.selectedWheel) {
                    ForEach(store.config.wheels) { w in
                        HStack(spacing: 10) {
                            Image(systemName: w.isToolWheel ? "wrench.and.screwdriver" : "circle.hexagongrid").frame(width: 22).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(w.name)
                                Text(Self.summary(w)).font(.caption).opacity(0.7)
                            }
                            Spacer()
                            Button("Edit") { ui.pane = .wheel(w.id) }.accessibilityLabel("Edit \(w.name)")
                        }
                        .frame(height: 36)
                        .tag(w.id)
                    }
                    .onMove { store.config.wheels.move(fromOffsets: $0, toOffset: $1) }
                }
                .contextMenu(forSelectionType: UUID.self) { _ in } primaryAction: { if let id = $0.first { ui.pane = .wheel(id) } }
                .scrollContentBackground(.hidden)
                .frame(height: CGFloat(store.config.wheels.count) * 44 + 20)
                HStack {
                    Button("New Wheel") { addWheel() }
                    Button("Delete") { removeSelected() }.disabled(!canRemove)
                    Spacer()
                    Button("Import…") { importWheel() }
                }
                if let m = store.message { Text(m).font(.caption).foregroundStyle(.secondary) }
                Text("Drag them into the order you want: wheels with the same keys follow each other in this order.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Card(title: "Look and feel", symbol: "slider.horizontal.3") {
                LabeledContent {
                    Slider(value: Binding(get: { store.config.wheelScale ?? 1 }, set: { store.config.wheelScale = $0 }),
                           in: 0.7...1.4)
                        .frame(maxWidth: 260).accessibilityLabel("Wheel size")
                } label: { Text("Size").accessibilityHidden(true) }
                Toggle("Shelf drop arc above the wheel (while dragging)", isOn: Binding(
                    get: { store.config.shelfEnabled ?? true }, set: { store.config.shelfEnabled = $0 }))
                Toggle("Haptic feedback", isOn: Binding(get: { store.config.haptics ?? true }, set: { store.config.haptics = $0 }))
            }
            Card(title: "Configuration", symbol: "doc.text") {
                HStack {
                    Button("Open wheels.json") { NSWorkspace.shared.open(store.url) }
                    Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([store.url]) }
                    Button("Reload") { store.load() }
                    Spacer()
                    Button("Reset to Defaults…", role: .destructive, action: reset)
                }
                if let err = store.lastError { Text(err).foregroundStyle(.red).font(.caption) }
            }
        }
    }

    private static func summary(_ w: Wheel) -> String {
        let keys = w.triggers.map(\.symbols).filter { !$0.isEmpty }
        if w.isToolWheel { return "Tools · \(w.wedges.count)" }
        return (keys.isEmpty ? "No keys" : "Hold " + keys.joined(separator: " or ")) + " · \(w.wedges.count)"
    }

    private var canRemove: Bool {
        store.config.wheels.count > 1 && store.config.wheels.contains { $0.id == ui.selectedWheel }
    }

    private func addWheel() {
        let w = Wheel(name: "New Wheel", trigger: [], wedges: [Wedge(type: "action", params: ["name": "copyPath"])])
        store.config.wheels.append(w)
        ui.pane = .wheel(w.id)
    }

    private func removeSelected() {
        store.config.wheels.removeAll { $0.id == ui.selectedWheel }
        ui.selectedWheel = nil
    }

    private func importWheel() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.json]
        guard p.runModal() == .OK, let url = p.url else { return }
        do { store.message = "Imported \(try store.importWheels(from: url)) wheel(s)" }
        catch { store.message = "Import failed: \(error.localizedDescription)" }
    }

    private func reset() {
        let a = NSAlert()
        a.messageText = "Reset all wheels to the defaults?"
        a.informativeText = "Your current wheels.json will be replaced."
        a.addButton(withTitle: "Reset")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        var fresh = Config.sample
        if let keys = fresh.finderHotkey?.combo, Shortcut.holder(of: keys, besides: .finder) != nil { fresh.finderHotkey = store.config.finderHotkey }
        store.config = fresh
    }
}

/// The wheel as it will look, drawn with the real wheel view on a dark card.
struct WheelPreview: View {
    let wheel: Wheel
    let store: ConfigStore

    var body: some View {
        let sample = wheel.isToolWheel ? [] : [URL(fileURLWithPath: "/tmp/sample.png")]
        let state = WheelState()
        let _ = configure(state, sample)
        let layout = state.layout
        let k: CGFloat = 0.85
        HStack {
            Spacer()
            WheelRoot(state: state)
                .environment(\.colorScheme, .dark)
                .scaleEffect(k)
                .frame(width: layout.radius * 2 * k, height: layout.radius * 2 * k)
            Spacer()
        }
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(white: 0.11)))
    }

    private func configure(_ state: WheelState, _ urls: [URL]) {
        state.wheel = store.resolved(wheel, urls: urls)
        state.names = []
        state.fileCount = urls.count
        state.currentIndex = 0
    }
}

// MARK: - Wheel editor

struct WheelEditor: View {
    @Bindable var store: ConfigStore
    @Bindable var ui: SettingsModel
    let index: Int

    var body: some View {
        let wheel = $store.config.wheels[index]
        Page(title: wheel.wrappedValue.name, back: .wheels) {
            Card {
                WheelPreview(wheel: wheel.wrappedValue, store: store)
            }
            Card(title: "Wheel") {
                Field(title: "Name", text: Binding(get: { wheel.wrappedValue.name }, set: { store.rename(wheel.wrappedValue.id, to: $0) }))
                if store.config.wheels.contains(where: { $0.id != wheel.wrappedValue.id && $0.name == wheel.wrappedValue.name }) {
                    Text("Another wheel has this name. Wheels need different names to be included in each other.")
                        .font(.caption).foregroundStyle(.orange)
                }
                if wheel.wrappedValue.isToolWheel { ShortcutRow(shortcut: .tools) }
                KeyList(title: wheel.wrappedValue.isToolWheel ? "Also opens when you drag files and hold" : "Opens when you drag files and hold", add: "Add Other Keys", keys: wheel.triggers)
                Text(wheel.wrappedValue.isToolWheel
                     ? "This wheel needs no files. All tool wheels share the shortcut above: click the middle or press Tab for the next one. The keys to hold only work while you drag files."
                     : "One key or several together, and as many combinations as you like. If wheels share the same keys, tap them again to go to the next wheel.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Card(title: "Also include wedges from") {
                ForEach(store.config.wheels.filter { $0.id != wheel.wrappedValue.id }) { other in
                    Toggle(other.name, isOn: includeBinding(wheel, store.includeName(other)))
                }
            }
            Card(title: "Wedges") {
                List(selection: $ui.selectedWedge) {
                    ForEach(wheel.wedges) { $w in
                        HStack {
                            Image(systemName: w.display.icon).frame(width: 22).foregroundStyle(w.display.color)
                            Text(w.display.title)
                            Spacer()
                            Text(Self.kindLabel(w)).font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(w.id)
                    }
                    .onMove { wheel.wrappedValue.wedges.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { wheel.wrappedValue.wedges.remove(atOffsets: $0) }
                }
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 28)
                .frame(height: max(140, CGFloat(wheel.wrappedValue.wedges.count) * 28 + 20))
                HStack {
                    Menu("Add Wedge") {
                        Menu("Quick convert") {
                            ForEach(Converter.allTargets, id: \.self) { t in
                                Button(Converter.displayTitle(t)) { add(wheel, Wedge(type: "format", params: ["to": t])) }
                            }
                        }
                        Button("Smart convert (adapts to the file)") { add(wheel, Wedge(type: "autoConvert")) }
                        Menu("Action") {
                            ForEach(Wedge.actionNames, id: \.self) { n in
                                Button(Wedge.actionDefaults[n]?.0 ?? n) { add(wheel, Wedge(type: "action", params: ["name": n])) }
                            }
                        }
                        Button("Open files in app…") { chooseApp(wheel, type: "tool") }
                        Divider()
                        Menu("Tool") {
                            ForEach(Wedge.builtinNames, id: \.self) { n in
                                Button(Wedge.builtinDefaults[n]?.0 ?? n) { add(wheel, Wedge(type: "builtin", params: ["name": n])) }
                            }
                        }
                        Button("App launcher…") { chooseApp(wheel, type: "app") }
                        Button("Shell command") { add(wheel, Wedge(type: "shell", title: "Shell", params: ["command": "echo hello"])) }
                        Button("Open link") { add(wheel, Wedge(type: "url", params: ["url": "https://"])) }
                        Button("Text snippet") { add(wheel, Wedge(type: "snippet", params: ["text": "Your text"])) }
                        Button("macOS Shortcut") { add(wheel, Wedge(type: "shortcut", params: ["name": "My Shortcut"])) }
                    }
                    .fixedSize()
                    Button("Remove") { removeSelectedWedge(wheel) }.disabled(ui.selectedWedge == nil)
                    Spacer()
                    Button("Export Wheel…") { export(wheel.wrappedValue) }
                }
            }
            if let wi = wheel.wedges.wrappedValue.firstIndex(where: { $0.id == ui.selectedWedge }) {
                WedgeEditor(wedge: wheel.wedges[wi])
            }
        }
    }

    static func kindLabel(_ w: Wedge) -> String {
        switch w.type {
        case "format": return "Convert"
        case "autoConvert": return "Smart convert"
        case "tool": return "Open with"
        case "app": return "App"
        case "builtin": return "Tool"
        case "shell": return "Shell"
        case "url": return "Link"
        case "snippet": return "Snippet"
        case "shortcut": return "Shortcut"
        default: return "Action"
        }
    }

    private func add(_ wheel: Binding<Wheel>, _ w: Wedge) {
        wheel.wrappedValue.wedges.append(w)
        ui.selectedWedge = w.id
    }

    private func removeSelectedWedge(_ wheel: Binding<Wheel>) {
        wheel.wrappedValue.wedges.removeAll { $0.id == ui.selectedWedge }
        ui.selectedWedge = nil
    }

    private func chooseApp(_ wheel: Binding<Wheel>, type: String) {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.application]
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        guard p.runModal() == .OK, let url = p.url else { return }
        add(wheel, Wedge(type: type, params: ["app": Bundle(url: url)?.bundleIdentifier ?? url.path]))
    }

    private func export(_ w: Wheel) {
        let p = NSSavePanel()
        p.nameFieldStringValue = "\(w.name).wheel.json"
        p.allowedContentTypes = [.json]
        guard p.runModal() == .OK, let url = p.url else { return }
        do { try store.export(w, to: url); store.message = "Exported “\(w.name)”" }
        catch { store.message = error.localizedDescription }
    }

    private func includeBinding(_ wheel: Binding<Wheel>, _ name: String) -> Binding<Bool> {
        Binding(get: { wheel.wrappedValue.include?.contains(name) ?? false },
                set: { on in
                    var list = wheel.wrappedValue.include ?? []
                    list.removeAll { $0 == name }
                    if on { list.append(name) }
                    wheel.wrappedValue.include = list.isEmpty ? nil : list
                })
    }
}

/// Any number of key combinations, each on its own line.
struct KeyList: View {
    let title: String
    let add: String
    @Binding var keys: [[Mod]]

    var body: some View {
        // By position: a combination has no name, and two can be the same while they are being chosen.
        ForEach(Array(keys.indices), id: \.self) { i in
            HStack(spacing: 8) {
                ModifierPicker(title: i == 0 ? title : "or", mods: Binding(
                    get: { keys.indices.contains(i) ? keys[i] : [] }, set: { if keys.indices.contains(i) { keys[i] = $0 } }))
                Button { if keys.indices.contains(i) { keys.remove(at: i) } } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("Remove these keys").accessibilityLabel("Remove these keys")
            }
        }
        Button(keys.isEmpty ? title + "…" : add) { keys.append([]) }.disabled(keys.contains([]))
    }
}

struct ModifierPicker: View {
    let title: String
    @Binding var mods: [Mod]

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 10) {
                ForEach(Mod.allCases, id: \.self) { m in
                    Toggle(m.symbol, isOn: Binding(
                        get: { mods.contains(m) },
                        set: { on in
                            mods.removeAll { $0 == m }
                            if on { mods.append(m) }
                        }))
                    .toggleStyle(.button)
                    .help(m.title)
                }
            }
        }
    }
}

struct WedgeEditor: View {
    @Binding var wedge: Wedge

    private func param(_ key: String) -> Binding<String> {
        Binding(get: { wedge.params?[key] ?? "" },
                set: { v in
                    var p = wedge.params ?? [:]
                    if v.isEmpty { p.removeValue(forKey: key) } else { p[key] = v }
                    wedge.params = p.isEmpty ? nil : p
                })
    }
    private var title: Binding<String> {
        Binding(get: { wedge.title ?? "" }, set: { wedge.title = $0.isEmpty ? nil : $0 })
    }
    private var icon: Binding<String> {
        Binding(get: { wedge.icon ?? "" }, set: { wedge.icon = $0.isEmpty ? nil : $0 })
    }
    private var color: Binding<Color> {
        Binding(get: { wedge.display.color }, set: { wedge.color = $0.hexString })
    }

    var body: some View {
        Card(title: "Selected wedge") {
            switch wedge.type {
            case "format":
                Choice(title: "Convert to", selection: param("to")) {
                    ForEach(Converter.allTargets, id: \.self) { Text(Converter.displayTitle($0)).tag($0) }
                }
            case "autoConvert":
                Stepper("Show up to \(Int(wedge.params?["limit"] ?? "") ?? 12) formats",
                        value: Binding(get: { Int(wedge.params?["limit"] ?? "") ?? 12 },
                                       set: { v in var p = wedge.params ?? [:]; p["limit"] = String(v); wedge.params = p }), in: 1...24)
                Stepper("Skip the first \(Int(wedge.params?["offset"] ?? "") ?? 0)",
                        value: Binding(get: { Int(wedge.params?["offset"] ?? "") ?? 0 },
                                       set: { v in var p = wedge.params ?? [:]; p["offset"] = v == 0 ? nil : String(v); wedge.params = p.isEmpty ? nil : p }),
                        in: 0...40)
                Text("Offers only what the dragged file can become. Skip lets a second wheel (More formats) show the rest. Nothing possible? The wheel falls back to actions.")
                    .font(.caption).foregroundStyle(.secondary)
            case "tool", "app":
                Field(title: "App (bundle ID or path)", text: param("app"))
                if wedge.type == "tool" {
                    Text("Opens the dragged files in this app. With no files it just launches it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            case "builtin":
                Choice(title: "Tool", selection: param("name")) {
                    ForEach(Wedge.builtinNames, id: \.self) { Text(Wedge.builtinDefaults[$0]?.0 ?? $0).tag($0) }
                }
                if wedge.params?["name"] == "timer" {
                    Field(title: "Minutes", text: param("minutes"), prompt: "5")
                }
                if wedge.params?["name"] == "autoClicker" {
                    Field(title: "Clicks per second", text: param("speed"), prompt: "10")
                    Field(title: "Number of clicks", text: param("count"), prompt: "100")
                    Text("0.1 to 50 clicks per second, and at most 100,000 clicks. Starts after 3 seconds, so you can place the pointer. Esc or moving the mouse stops it. Some games and websites forbid auto clickers.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            case "shell":
                Field(title: "Command", text: param("command"), axis: .vertical)
                Text("Runs in zsh. Dragged files arrive as \"$@\" (and $1, $2…). The first line of output is shown.")
                    .font(.caption).foregroundStyle(.secondary)
            case "url":
                Field(title: "Link", text: param("url"), prompt: "https://example.com")
            case "snippet":
                Field(title: "Text", text: param("text"), axis: .vertical)
                Text("Copies the text to the clipboard.")
                    .font(.caption).foregroundStyle(.secondary)
            case "shortcut":
                Field(title: "Shortcut name", text: param("name"))
                Text("Runs a macOS Shortcut by name. Dragged files are passed as its input.")
                    .font(.caption).foregroundStyle(.secondary)
            default:
                Choice(title: "Action", selection: param("name")) {
                    ForEach(Wedge.actionNames, id: \.self) { Text(Wedge.actionDefaults[$0]?.0 ?? $0).tag($0) }
                }
                if wedge.params?["name"] == "move" { Field(title: "Folder", text: param("folder"), prompt: "~/Desktop") }
                if wedge.params?["name"] == "resizeImage" { Field(title: "Size", text: param("size"), prompt: "50% or 1920") }
            }
            Field(title: "Title", text: title, prompt: wedge.display.title)
            HStack {
                Field(title: "SF Symbol", text: icon, prompt: wedge.display.icon)
                Menu("Pick…") {
                    ForEach(["star", "heart", "bolt", "folder", "tray", "paperplane", "square.and.arrow.up", "printer",
                             "scissors", "wand.and.stars", "photo", "doc", "film", "music.note", "lock", "cloud"], id: \.self) { s in
                        Button { wedge.icon = s } label: { Label(s, systemImage: s) }
                    }
                }
                .fixedSize()
            }
            HStack {
                Text("Highlight colour").accessibilityHidden(true)
                Spacer()
                ColorPicker("Highlight colour", selection: color, supportsOpacity: false).labelsHidden()
                Button("Reset") { wedge.color = nil }.disabled(wedge.color == nil)
            }
        }
    }
}

// MARK: - Shelf

struct ShelfPane: View {
    private var shelf: ShelfStore { ShelfStore.shared }

    var body: some View {
        Page(title: "Shelf") {
            Card(title: "Opening", symbol: "arrow.right.to.line") {
                Toggle("Open the shelf when a dragged file reaches a screen edge", isOn: Binding(
                    get: { shelf.edgeEnabled }, set: { shelf.edgeEnabled = $0 }))
                Choice(title: "Edge", selection: Binding(get: { shelf.edge }, set: { shelf.edge = $0 })) {
                    ForEach(ShelfEdge.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(!shelf.edgeEnabled)
                Text("Hold a dragged file at that edge for a moment and the shelf slides in next to the pointer.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Card(title: "Dragging out", symbol: "arrow.up.right.square") {
                Choice(title: "Dragging a file out", selection: Binding(get: { shelf.moveOnDrag }, set: { shelf.moveOnDrag = $0 })) {
                    Text("Copies it").tag(false)
                    Text("Moves it").tag(true)
                }
                .pickerStyle(.segmented)
                Text("Copy leaves the original where it was. Move takes it out of its folder when you drop it. The same switch is in the shelf's header.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Retain contents after dragging out", isOn: Binding(
                    get: { shelf.retainAfterDrag }, set: { shelf.retainAfterDrag = $0 }))
                Toggle("Close shelf after dragging contents out", isOn: Binding(
                    get: { shelf.closeAfterDrag }, set: { shelf.closeAfterDrag = $0 }))
            }
            Card(title: "Behaviour", symbol: "rectangle.compress.vertical") {
                Toggle("Minimize inactive shelf", isOn: Binding(
                    get: { shelf.minimizeInactive }, set: { shelf.minimizeInactive = $0 }))
                Text("The shelf shrinks to its header while the pointer is away and opens again when it returns. The shelf closes by itself when it is empty.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Card {
                HStack {
                    Button("Show Shelf") { ShelfController.shared.show() }
                    Button("Reopen Last Shelf") { ShelfStore.shared.reopenLast() }
                    Spacer()
                }
            }
        }
    }
}

// MARK: - General

struct GeneralPane: View {
    @Bindable var updates = UpdateCheck.shared

    var body: some View {
        Page(title: "General") {
            Card {
                Toggle("Open at login", isOn: Binding(get: { SMAppService.mainApp.status == .enabled }, set: setLogin))
            }
            Card(title: "Updates", symbol: "arrow.down.circle") {
                LabeledContent("Mac Hub") { Text(AppVersion.label).foregroundStyle(.secondary) }
                Button("Show the Welcome Guide") { Welcome.shared.show() }
                Toggle("Check for updates automatically", isOn: $updates.automatic)
                HStack {
                    Button("Check Now") { Task { await updates.check(manual: true) } }
                    if let update = updates.available {
                        Button("Install \(update.version) and Restart") { Task { await updates.install() } }.disabled(updates.installing)
                        Button("Open Release Page") { updates.openPage() }
                    }
                    Spacer()
                }
                if !updates.status.isEmpty { Text(updates.status).font(.caption).foregroundStyle(.secondary) }
                if AppVersion.short.contains("-") {
                    Text("You have a beta. You get every new one, and the finished version when it is out.").font(.caption).foregroundStyle(.secondary)
                } else {
                    HStack {
                        Text("Try new features before they are finished.").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Update to Beta…") { Task { await updates.updateToBeta() } }.disabled(updates.installing)
                    }
                }
                Text("Asks GitHub once a day for the list of versions, also while Mac Hub stays open. The menu-bar icon turns blue when a new version is out. Mac Hub installs it only when you click, and only when it carries Mac Hub's own signature. GitHub sees your internet address, as any website does, and nothing else about you or this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func setLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { Toast.show("Open at login failed: \(error.localizedDescription)", ok: false) }
    }
}
