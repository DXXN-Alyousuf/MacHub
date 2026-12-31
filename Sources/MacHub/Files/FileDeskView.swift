import SwiftUI

struct FileDeskView: View {
    @Bindable var desk: FileDesk

    var body: some View {
        Group {
            if desk.items.isEmpty { Dashboard(desk: desk) } else {
                HStack(spacing: 0) {
                    FileList(desk: desk).frame(width: 220)
                    VStack(spacing: 10) {
                        bar
                        content.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .padding(.trailing, 16).padding(.bottom, 16)
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard urls.contains(where: \.isFileURL) else { return false }
            if desk.cutting { desk.cutOut(urls) } else { desk.open(urls) }
            return true
        }
    }

    private var bar: some View {
        HStack(spacing: 10) {
            Picker("Mode", selection: Binding(get: { desk.mode }, set: { desk.choose($0) })) {
                ForEach(FileDesk.Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 260).disabled(desk.saving)
            Spacer()
            if desk.mode == .edit, let editor = desk.editor {
                if editor.hasHistory {
                    Button { editor.undo() } label: { Image(systemName: "arrow.uturn.backward") }.keyboardShortcut("z").disabled(!editor.canUndo || desk.busy)
                        .help("Undo").accessibilityLabel("Undo")
                    Button { editor.redo() } label: { Image(systemName: "arrow.uturn.forward") }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!editor.canRedo || desk.busy)
                        .help("Redo").accessibilityLabel("Redo")
                }
                if !desk.copies {
                    Button("Save a Copy") { desk.save(copy: true) }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(desk.busy)
                    Button("Save") { desk.save(copy: false) }.keyboardShortcut("s").buttonStyle(.borderedProminent).disabled(!desk.changed || desk.busy)
                } else {
                    Button("Save a Copy") { desk.save(copy: true) }.keyboardShortcut("s").buttonStyle(.borderedProminent).disabled(!desk.changed || desk.busy)
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let problem = desk.problem {
            VStack(spacing: 12) {
                Image(systemName: "questionmark.folder").font(.system(size: 40)).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(problem).multilineTextAlignment(.center).frame(maxWidth: 420).textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ZStack {
                switch desk.mode {
                case .view: FileViewer(desk: desk)
                case .edit: if let editor = desk.editor { EditorView(desk: desk, editor: editor) }
                case .convert: ConvertView(desk: desk)
                }
                if let status = desk.status ?? (desk.saving ? "Saving…" : desk.mode == .edit ? desk.editor?.status : nil) { Working(text: status, part: desk.part) }
            }
        }
    }
}

/// What is going on, with how far it is when that is known.
private struct Working: View {
    let text: String, part: Double?

    var body: some View {
        VStack(spacing: 10) {
            if let part { ProgressView(value: min(max(part, 0), 1)).frame(width: 180) } else { ProgressView() }
            Text(text)
        }
        .padding(20)
        .background(RoundedRectangle(cornerRadius: Look.corner, style: .continuous).fill(.regularMaterial))
    }
}

// MARK: - Dashboard

/// What the window shows without a file.
private struct Dashboard: View {
    @Bindable var desk: FileDesk

    var body: some View {
        VStack(spacing: 22) {
            VStack(spacing: 6) {
                HStack {
                    Text("File Editor & Viewer").font(.title.bold()).accessibilityAddTraits(.isHeader)
                    Text("Beta").font(.caption.bold()).padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(Color.accentColor.opacity(0.2)))
                }
                Text(desk.cutting ? "Drop photos here, or click to choose some." : "Drop files on what you want to do with them, or click to choose some.").foregroundStyle(.secondary)
            }
            HStack(spacing: 16) {
                if desk.cutting {
                    Button { desk.choosePhotos() } label: {
                        label("person.and.background.dotted", "Remove Background", "Choose who stays, correct the edge with a brush, and put something else behind", over: false)
                    }
                    .buttonStyle(.plain).frame(maxWidth: 420)
                } else {
                    tile(.view, "Nearly any file: pictures, documents, sound, video, archives, 3D models")
                    tile(.edit, "Text, tables, photos, PDFs, sound and video")
                    tile(.convert, "Into \(Converter.fileKinds) kinds of files, from many more")
                }
            }
            .frame(maxHeight: 240)
            if FileSettings.shared.recents, !shown.isEmpty { recents }
        }
        .padding(28)
        .frame(maxWidth: 940, maxHeight: .infinity)
        .frame(maxWidth: .infinity)
    }

    private func label(_ symbol: String, _ title: String, _ text: String, over: Bool) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 34)).foregroundStyle(Color.accentColor)
            Text(title).font(.title3.bold())
            Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: Look.corner, style: .continuous)
            .fill(over ? Color.accentColor.opacity(0.25) : Color(nsColor: Look.card))
            .stroke(over ? Color.accentColor : Color(nsColor: Look.edge), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
        .contentShape(Rectangle())
    }

    private func tile(_ mode: FileDesk.Mode, _ text: String) -> some View {
        Button { desk.choose(as: mode) } label: { label(mode.symbol, mode.rawValue, text, over: desk.over == mode) }
        .buttonStyle(.plain)
        .dropDestination(for: URL.self) { urls, _ in
            guard urls.contains(where: \.isFileURL) else { return false }
            desk.open(urls, as: mode)
            return true
        } isTargeted: { desk.over = $0 ? mode : desk.over == mode ? nil : desk.over }
    }

    private var shown: [URL] { desk.cutting ? desk.recents.filter { Converter.kind(of: $0) == .image } : desk.recents }

    private var recents: some View {
        Card(title: "Recent", symbol: "clock") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), alignment: .leading)], alignment: .leading, spacing: 8) {
                ForEach(shown, id: \.self) { url in
                    Button { if desk.cutting { desk.cutOut([url]) } else { desk.open([url]) } } label: { FileLabel(url: url) }.buttonStyle(.plain)
                }
            }
            Button("Clear") { desk.forgetRecents() }.controlSize(.small)
        }
    }
}

private struct FileLabel: View {
    let url: URL
    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 20, height: 20).accessibilityHidden(true)
            Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
        }
        .contentShape(Rectangle())
        .help(url.path)
    }
}

// MARK: - List

private struct FileList: View {
    let desk: FileDesk

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            List {
                ForEach(desk.items) { item in
                    let on = item == desk.current
                    HStack(spacing: 4) {
                        Button { desk.select(item) } label: {
                            HStack(spacing: 0) {
                                FileLabel(url: item.url).foregroundStyle(on ? Color.white : .primary)
                                Spacer(minLength: 0)
                                if on, desk.changed { Circle().fill(.white).frame(width: 7, height: 7).accessibilityLabel("Not saved") }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                        Button { desk.close(item) } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain).foregroundStyle(on ? Color.white.opacity(0.8) : .secondary).help("Take off the list").accessibilityLabel("Close \(item.url.lastPathComponent)")
                    }
                    .padding(.vertical, 3)
                    .listRowBackground(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(on ? Color.accentColor : .clear).padding(.horizontal, 8))
                }
            }
            .listStyle(.sidebar).scrollContentBackground(.hidden)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(desk.facts) { fact in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(fact.name).font(.caption2).foregroundStyle(.secondary)
                        Text(fact.value).font(.caption).lineLimit(2).textSelection(.enabled)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.horizontal, 16)
            HStack {
                Button("Open…") { desk.choose() }.keyboardShortcut("o")
                Spacer()
                Button { if let url = desk.current?.url { NSWorkspace.shared.activateFileViewerSelecting([url]) } } label: { Image(systemName: "folder") }
                    .help("Show in Finder").accessibilityLabel("Show in Finder")
            }
            .padding(.horizontal, 16).padding(.bottom, 14)
        }
    }
}

/// Viewing and converting take the file from the disk.
private struct Unsaved: View {
    let desk: FileDesk

    var body: some View {
        HStack {
            Label("Your changes aren't saved yet. This is the file without them.", systemImage: "pencil.circle").font(.callout)
            Spacer()
            Button("Save") { desk.save(copy: desk.copies) }.keyboardShortcut("s").disabled(desk.busy)
        }
    }
}

// MARK: - View

private struct FileViewer: View {
    let desk: FileDesk

    var body: some View {
        VStack(spacing: 8) {
            if desk.changed { Unsaved(desk: desk) }
            Group {
                switch desk.preview {
                case .look(let url)?: LookView(url: url)
                case .text(let text)?: ReadOnlyText(text: text)
                case .list(let items)?: ArchiveList(items: items)
                case nil: Color.clear
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Look.corner, style: .continuous))
            if let note = desk.note { Hint(note) }
        }
    }
}

private struct ArchiveList: View {
    let items: [Archives.Item]

    var body: some View {
        // A list of a hundred thousand names helps nobody.
        List(Array(items.prefix(5000).enumerated()), id: \.offset) { _, item in
            HStack {
                Image(systemName: item.folder ? "folder" : "doc").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(item.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer()
                if !item.folder { Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)).foregroundStyle(.secondary).monospacedDigit() }
            }
        }
        .scrollContentBackground(.hidden)
    }
}

// MARK: - Edit

private struct EditorView: View {
    let desk: FileDesk
    let editor: any FileEditor

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            editor.canvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: Look.corner, style: .continuous).fill(Color(nsColor: Look.card)))
                .clipShape(RoundedRectangle(cornerRadius: Look.corner, style: .continuous))
            ScrollView {
                VStack(spacing: 12) {
                    if let why = editor.copyOnly { Card { Label(why, systemImage: "doc.on.doc").font(.caption) } }
                    editor.panel
                    if editor.copyOnly == nil {
                        Hint(desk.copies ? "Your changes go into a copy beside the file, as you chose in Settings." : "Save writes over the file. The version from before your first change goes to the Trash.")
                    }
                }
            }
            .scrollIndicators(.never)
            .frame(width: 280)
        }
        .disabled(desk.busy)
        .id(ObjectIdentifier(editor))
    }
}

// MARK: - Convert

private struct ConvertView: View {
    @Bindable var desk: FileDesk
    private var solid: Converter.SolidSize { .init(thickness: FileSettings.shared.thickness, side: FileSettings.shared.side) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if desk.changed { Unsaved(desk: desk) }
                Card(title: "Convert \(desk.together ? "\(desk.items.count) files" : desk.current?.url.lastPathComponent ?? "") to", symbol: "arrow.triangle.2.circlepath") {
                    if desk.items.count > 1 { Toggle("All files in the list", isOn: $desk.together).toggleStyle(RowToggle()) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 8)], spacing: 8) {
                        ForEach(desk.targets, id: \.self) { target in
                            Button { desk.convert(to: target) } label: {
                                Label(Converter.displayTitle(target), systemImage: Wedge.formatIcons[target] ?? "doc").lineLimit(1).frame(maxWidth: .infinity)
                            }
                            .controlSize(.large)
                        }
                    }
                    .disabled(desk.converting != nil)
                    if desk.makesSolids { Hint("STL turns the drawing into a plate \(solid.thickness.formatted()) mm thick, for 3D printing. It keeps the size in the file; without one, its longer side is \(solid.side.formatted()) mm.") }
                    Hint(FileSettings.shared.folder.map { "The new file goes into the folder “\($0.lastPathComponent)”. The original stays as it is." } ?? "The new file goes beside the original, which stays as it is.")
                }
                if let label = desk.converting {
                    Card {
                        HStack(spacing: 12) {
                            if let part = desk.part { ProgressView(value: min(max(part, 0), 1)).frame(width: 160) } else { ProgressView().controlSize(.small) }
                            Text(label).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Stop") { desk.stopConverting() }.keyboardShortcut(.cancelAction)
                        }
                    }
                }
                if !desk.results.isEmpty || !desk.failures.isEmpty {
                    Card(title: "Done", symbol: "checkmark.circle") {
                        ForEach(Array(desk.failures.enumerated()), id: \.offset) { _, text in
                            Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
                        }
                        ForEach(desk.results.prefix(100), id: \.self) { url in
                            HStack {
                                FileLabel(url: url).onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
                                Spacer()
                                Button("View") { desk.open([url], as: .view) }
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                            }
                        }
                        HStack {
                            Hint("Drag a file from here to wherever you need it.")
                            Spacer()
                            Button("Clear the List") { desk.clearResults() }.controlSize(.small)
                        }
                    }
                }
            }
        }
        .scrollIndicators(.never)
    }
}
