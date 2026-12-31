import SwiftUI

/// Settings → Menu Bar: what the dropdown shows, and with which icons.
struct MenuPane: View {
    @Bindable var ui: SettingsModel

    var body: some View {
        Page(title: "Menu Bar") {
            ForEach(MenuEntries.groups, id: \.self) { group in
                Card(title: group) {
                    ForEach(MenuEntries.all.filter { $0.group == group }) { entry in
                        HStack {
                            Image(nsImage: image(entry)).frame(width: 22)
                            Toggle(entry.title, isOn: shown(entry))
                            TextField("Icon", text: icon(entry), prompt: Text(entry.symbol))
                                .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 200)
                        }
                        .setting(Setting(entry))
                    }
                }
            }
            Card {
                About(.resetMenu)
                Button(Setting.resetMenu.title) {
                    ui.menuIcons = [:]
                    ui.menuHidden = Set(MenuEntries.all.filter { !$0.shown }.map(\.id))
                }
            }
            .setting(.resetMenu)
        }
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
        VStack(alignment: .leading, spacing: 14) {
            Text("Dictation").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Picker("Section", selection: $ui.dictationTab) {
                ForEach(Array(SettingsWindow.tabItems.enumerated()), id: \.offset) { Text($0.element).tag($0.offset) }
            }
            .pickerStyle(.segmented).labelsHidden()
            DictationTabs(tab: ui.dictationTab, finds: ui.finds)
        }
        .padding([.horizontal, .bottom], 20)
        .onDisappear { SettingsWindow.shared.commit() }
    }
}

private struct DictationTabs: NSViewRepresentable {
    let tab: Int, finds: Int
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ host: NSView, context: Context) {
        let ui = SettingsModel.shared
        if ui.marking, let found = ui.found, found.tab == tab {      // from the search
            DispatchQueue.main.async { SettingsWindow.shared.mark(found.label) }
        }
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
        Page(title: "Screen Capture") {
            Card {
                Choice(title: Setting.saveTo.title, selection: $ui.captureDestination) {
                    Text("Desktop (PDF)").tag(Destination.desktop)
                    Text("Clipboard (PNG)").tag(Destination.clipboard)
                }
                .pickerStyle(.radioGroup)
                .setting(.saveTo)
            }
            Card(title: "Shortcuts") {
                ForEach([Shortcut.scroll, .qr, .screenText, .stop], id: \.self) { ShortcutRow(shortcut: $0) }
            }
        }
        .onAppear { ui.captureDestination = destination }
    }
}

struct ClipboardPane: View {
    @Bindable var ui: SettingsModel

    var body: some View {
        Page(title: "Clipboard") {
            Card(title: "Automatic") {
                Toggle(Setting.autoLinks.title, isOn: $ui.autoLinks).setting(.autoLinks)
                Toggle(Setting.autoTidy.title, isOn: $ui.autoTidy).setting(.autoTidy)
                About(.autoTidy)
            }
            Card(title: "Shortcuts") {
                ForEach([Shortcut.cleanLinks, .pasteClean, .pasteOneLine], id: \.self) { ShortcutRow(shortcut: $0) }
            }
            Card {
                About(.autoLinks)
            }
        }
        .onAppear { ui.autoLinks = ClipboardWatcher.cleanLinks; ui.autoTidy = ClipboardWatcher.tidyText }
    }
}

/// Settings → File Editor & Viewer.
struct FilesPane: View {
    @Bindable var files = FileSettings.shared

    var body: some View {
        Page(title: "File Editor & Viewer") {
            Card(title: "Opening", symbol: "doc") {
                Choice(title: Setting.openIn.title, selection: $files.edits) {
                    Text("View").tag(false)
                    Text("Edit").tag(true)
                }
                .pickerStyle(.segmented)
                .setting(.openIn)
                About(.openIn)
                Toggle(Setting.recentFiles.title, isOn: $files.recents).setting(.recentFiles)
                About(.recentFiles)
                Button("Clear Recent Files") { FileDesk.shared.forgetRecents() }.disabled(FileDesk.shared.recents.isEmpty)
            }
            Card(title: "Saving", symbol: "square.and.arrow.down") {
                Choice(title: Setting.saveCopies.title, selection: $files.copies) {
                    Text("In the file itself").tag(false)
                    Text("In a copy beside it").tag(true)
                }
                .setting(.saveCopies)
                About(.saveCopies)
            }
            Card(title: "Converting", symbol: "arrow.triangle.2.circlepath") {
                LabeledContent(Setting.convertTo.title) {
                    HStack {
                        Text(files.folder?.lastPathComponent ?? "Beside the original").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(files.folder?.path ?? "")
                        if files.folder != nil { Button("Beside the Original") { files.folder = nil } }
                        Button("Choose a Folder…") { chooseFolder() }
                    }
                }
                .setting(.convertTo)
                About(.convertTo)
                Millimetres(title: Setting.stlThickness.title, value: $files.thickness, range: Converter.SolidSize.thicknesses, step: 0.5).setting(.stlThickness)
                Millimetres(title: Setting.stlSide.title, value: $files.side, range: Converter.SolidSize.sides, step: 10).setting(.stlSide)
                About(.stlSide)
            }
            Card(title: "Text", symbol: "textformat.size") {
                LabeledContent(Setting.textSize.title) {
                    Stepper(value: $files.textSize, in: 9...36) { Text("\(Int(files.textSize)) pt").monospacedDigit() }
                }
                .setting(.textSize)
                About(.textSize)
            }
            Card(title: "Photo background", symbol: "person.and.background.dotted") {
                Choice(title: Setting.cutOut.title, selection: $files.fill) {
                    ForEach([PhotoBackground.Fill.none, .colour, .blur], id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .setting(.cutOut)
                if files.fill == .colour { LabeledContent("Colour") { ColourWell(title: "Colour", colour: files.colour) { files.colour = $0 }.labelsHidden() } }
                About(.cutOut)
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = files.folder
        if panel.runModal() == .OK, let url = panel.url { files.folder = url }
    }
}

/// A length that can be typed. What is out of range becomes the nearest that is in it.
private struct Millimetres: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>, step: Double

    var body: some View {
        LabeledContent {
            HStack(spacing: 4) {
                TextField(title, value: Binding(get: { value }, set: { value = min(max($0, range.lowerBound), range.upperBound) }), format: .number.precision(.fractionLength(0...2)))
                    .labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 64)
                Text("mm").foregroundStyle(.secondary)
                Stepper(title, value: $value, in: range, step: step).labelsHidden()
            }
        } label: { Text(title).accessibilityHidden(true) }      // the field says it
    }
}
