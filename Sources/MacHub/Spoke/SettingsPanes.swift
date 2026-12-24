import SwiftUI

/// Settings → Menu Bar: what the dropdown shows, and with which icons.
struct MenuPane: View {
    @Bindable var ui: SettingsModel

    var body: some View {
        Form {
            ForEach(MenuEntries.groups, id: \.self) { group in
                Section(group) {
                    ForEach(MenuEntries.all.filter { $0.group == group }) { entry in
                        HStack {
                            Image(nsImage: image(entry)).frame(width: 22)
                            Toggle(entry.title, isOn: shown(entry))
                            Spacer()
                            TextField("Icon", text: icon(entry), prompt: Text(entry.symbol))
                                .labelsHidden().frame(width: 220)
                        }
                    }
                }
            }
            Section {
                Text("Icons are SF Symbol names. Leave a field empty for the default. Settings and Quit always show.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Reset Menu") {
                    ui.menuIcons = [:]
                    ui.menuHidden = Set(MenuEntries.all.filter { !$0.shown }.map(\.id))
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Menu Bar")
    }

    private func image(_ entry: MenuEntry) -> NSImage {
        _ = ui.menuIcons   // redraw when the choice changes
        return MenuEntries.image(entry) ?? NSImage()
    }
    private func shown(_ entry: MenuEntry) -> Binding<Bool> {
        Binding(get: { !ui.menuHidden.contains(entry.id) },
                set: { if $0 { ui.menuHidden.remove(entry.id) } else { ui.menuHidden.insert(entry.id) } })
    }
    private func icon(_ entry: MenuEntry) -> Binding<String> {
        Binding(get: { ui.menuIcons[entry.id] ?? "" }, set: { ui.menuIcons[entry.id] = $0.isEmpty ? nil : $0 })
    }
}

/// Quill's settings tabs (AppKit), shown inside this window.
struct DictationPane: View {
    @Bindable var ui: SettingsModel

    var body: some View {
        VStack(spacing: 12) {
            Picker("Section", selection: $ui.dictationTab) {
                ForEach(Array(SettingsWindow.tabItems.enumerated()), id: \.offset) { Text($0.element).tag($0.offset) }
            }
            .pickerStyle(.segmented).labelsHidden()
            DictationTabs(tab: ui.dictationTab)
        }
        .padding(18)
        .navigationTitle("Dictation")
        .onDisappear { SettingsWindow.shared.commit() }
    }
}

private struct DictationTabs: NSViewRepresentable {
    let tab: Int
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ host: NSView, context: Context) {
        let content = SettingsWindow.shared.view(forTab: tab)
        guard content.superview !== host else { return }
        host.addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: host.topAnchor), content.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: host.leadingAnchor), content.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        ])
    }
}

struct CapturePane: View {
    @Bindable var ui: SettingsModel

    var body: some View {
        Form {
            Section {
                Picker("Save captures to", selection: $ui.captureDestination) {
                    Text("Desktop (PDF)").tag(Destination.desktop)
                    Text("Clipboard (PNG)").tag(Destination.clipboard)
                }
                .pickerStyle(.radioGroup)
            }
            Section("Shortcuts") {
                ForEach([Shortcut.scroll, .qr, .screenText, .stop], id: \.self) { ShortcutRow(shortcut: $0) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Screen Capture")
        .onAppear { ui.captureDestination = destination }
    }
}

struct ClipboardPane: View {
    @Bindable var ui: SettingsModel

    var body: some View {
        Form {
            Section("Automatic") {
                Toggle("Clean links as you copy them", isOn: $ui.autoLinks)
                Toggle("Tidy copied text (colour codes, borders, prompts)", isOn: $ui.autoTidy)
                Text("Line breaks are kept. To join wrapped lines, use Paste cleaned.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Shortcuts") {
                ForEach([Shortcut.cleanLinks, .pasteClean, .pasteOneLine], id: \.self) { ShortcutRow(shortcut: $0) }
            }
            Section {
                Text("Tracking parameters are removed with the ClearURLs rules; affiliate tags are kept. Passwords, files, pictures and styled text are left alone.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Clipboard")
        .onAppear { ui.autoLinks = ClipboardWatcher.cleanLinks; ui.autoTidy = ClipboardWatcher.tidyText }
    }
}
