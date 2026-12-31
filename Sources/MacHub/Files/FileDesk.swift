import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The "File Editor & Viewer" window: one place to look at files, change them and convert them.
@MainActor @Observable
final class FileDesk: NSObject, NSWindowDelegate {
    static let shared = FileDesk()

    enum Mode: String, CaseIterable, Identifiable {
        case view = "View", edit = "Edit", convert = "Convert"
        var id: String { rawValue }
        var symbol: String { switch self { case .view: "eye"; case .edit: "pencil"; case .convert: "arrow.triangle.2.circlepath" } }
    }
    struct Item: Identifiable, Equatable { let url: URL; var id: URL { url } }

    private(set) var items: [Item] = []
    private(set) var current: Item?
    private(set) var mode = Mode.view
    private(set) var facts: [FilePreview.Fact] = []

    private(set) var preview: FilePreview?
    private(set) var note: String?
    private(set) var editor: (any FileEditor)?
    private(set) var targets: [String] = []
    /// What is being worked on, or why there is nothing to see.
    private(set) var status: String?
    private(set) var problem: String?
    private(set) var part: Double?
    /// While this is on, the file and the editor stay as they are.
    private(set) var saving = false

    /// Convert every file in the list, and not only the one on show.
    var together = false { didSet { findTargets() } }
    private(set) var converting: String?
    private(set) var results: [URL] = []
    private(set) var failures: [String] = []
    /// The tile that a file is held over.
    var over: Mode?
    /// The window asks for a photo, to take its background away.
    private(set) var cutting = false
    private(set) var recents: [URL] = FileDesk.savedRecents

    private var savedVersion = 0
    @ObservationIgnored private var backedUp = false
    @ObservationIgnored private var overwritten = false
    /// Work that is somewhere else already, or that nobody did by hand: it can be left without a question.
    @ObservationIgnored private var mayLeave: Int?
    /// Photos that lose their background when the editor opens them.
    @ObservationIgnored private var toCut: Set<URL> = []
    /// Edit comes from the settings and not from a click, so a file that can't be edited is shown and there is no message.
    @ObservationIgnored private var gentle = false
    /// That has happened: the file on show is in View, and the next one opens in Edit again.
    @ObservationIgnored private var instead = false
    private var wanted: Mode { instead ? .edit : mode }
    private var start: Mode { FileSettings.shared.edits ? .edit : .view }
    @ObservationIgnored private var stamp: [String] = []
    /// Goes up with every file and mode, so that late results for the one before are dropped.
    @ObservationIgnored private var visit = 0
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var window: NSWindow?
    @ObservationIgnored private var closing = false
    @ObservationIgnored private lazy var work: URL? = try? DataDocs.tempDir()

    var busy: Bool { status != nil || saving || editor?.status != nil }
    /// As it was opened (version 0) there is nothing to save, unless the file was written over since.
    var changed: Bool { editor.map { $0.version != savedVersion && ($0.version != 0 || overwritten) } ?? false }
    /// Leaving the file would lose something.
    var unsaved: Bool { changed && editor?.version != mayLeave }
    func mayLeave(_ editor: any FileEditor, _ version: Int) { if editor === self.editor { mayLeave = version } }

    // MARK: Window

    /// Files from outside open as the settings say.
    func show(_ urls: [URL] = []) {
        NSApp.activate(ignoringOtherApps: true)
        if window == nil {
            let w = makeWindow()
            w.delegate = self
            if !w.setFrameUsingName("MacHubFiles") { w.center() }
            w.setFrameAutosaveName("MacHubFiles")
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        cutting = false
        if !urls.isEmpty { open(urls, as: start, gently: true) }
    }

    /// The window with the background of these photos taken away, or that of the photo on show. Without any it asks for one.
    func cutOut(_ urls: [URL] = []) {
        let photos = urls.filter { Converter.kind(of: $0) == .image }.map(\.standardizedFileURL)
        if photos.isEmpty, let other = urls.first { return Toast.show("\(other.lastPathComponent) isn't a photo", ok: false) }
        show()
        cut(photos)
    }

    func cut(_ photos: [URL]) {
        if !photos.isEmpty {
            toCut.formUnion(photos)
            open(photos, as: .edit)
        } else if let url = current?.url, Converter.kind(of: url) == .image {
            toCut.insert(url)
            choose(.edit)
        } else if items.isEmpty { cutting = true } else { choosePhotos() }
        cutIfAsked()      // the editor may have it already
    }

    func choosePhotos() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK { cutOut(panel.urls) }
    }

    private func cutIfAsked() {
        guard mode == .edit, let url = current?.url, let photo = editor as? PhotoEditor, toCut.remove(url) != nil else { return }
        let clean = !unsaved
        photo.removeBackground { [self] in if clean { mayLeave(photo, photo.version) } }
    }

    func makeWindow() -> NSWindow {
        let w = Look.window("File Editor & Viewer", size: NSSize(width: 1120, height: 740), FileDeskView(desk: self))
        w.styleMask.insert(.resizable)
        w.contentMinSize = NSSize(width: 860, height: 560)
        return w
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard unsaved || saving, !closing else { return true }
        leave { [self] in closing = true; window?.close() }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        closing = false
        job?.cancel()
        clear()
        (items, current, results, failures, mode, toCut) = ([], nil, [], [], .view, [])
        if let work { try? FileManager.default.removeItem(at: work) }
        work = nil
        let w = window
        window = nil
        DispatchQueue.main.async { w?.contentViewController = nil }
    }

    /// Asks what to do with changes, then goes on. "Cancel" doesn't go on.
    func leave(_ then: @escaping () -> Void) {
        if saving { return Toast.show("Mac Hub is still saving. Try again in a moment", ok: false) }
        guard unsaved, let current else { return then() }
        if let status = editor?.status { return Toast.show("\(status) Try again in a moment", ok: false) }
        let alert = NSAlert()
        alert.messageText = "Save your changes to “\(current.url.lastPathComponent)”?"
        alert.informativeText = copies ? "They go into a copy." : "The version before them goes to the Trash."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don't Save").hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn: save(copy: copies) { [self] in if $0 { leave(then) } }      // asks again if something came in meanwhile
        case .alertThirdButtonReturn: then()
        default: break
        }
    }

    // MARK: Files

    func choose(as mode: Mode? = nil) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK else { return }
        open(panel.urls, as: mode)
    }

    /// Adds the files to the list and shows the first of them.
    func open(_ urls: [URL], as mode: Mode? = nil, gently: Bool = false) {
        let new = urls.filter(\.isFileURL).map(\.standardizedFileURL).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let first = new.first else { return Toast.show("That file isn't there any more", ok: false) }
        cutting = false
        let next = mode ?? (items.isEmpty ? start : wanted)
        gentle = FileSettings.shared.edits && (gently || mode == nil)
        for url in new where !items.contains(where: { $0.url == url }) { items.append(Item(url: url)) }
        if new.count > 1, mode == .convert { together = true }
        remember(new)
        go(to: Item(url: first), next)
    }

    func select(_ item: Item) {
        guard item != current else { return }
        gentle = FileSettings.shared.edits
        go(to: item, wanted)
    }

    func choose(_ new: Mode) {
        gentle = false
        change(to: new)
    }

    private func change(to new: Mode) {
        guard new != mode, !saving else { return }
        (mode, instead) = (new, false)
        load()
    }

    private func go(to item: Item, _ new: Mode) {
        if item == current { return change(to: new) }
        leave { [self] in
            clear()
            current = item
            (mode, instead) = (new, false)
            findFacts()
            load()
        }
    }

    /// Reads the file again, for example after it was cut shorter.
    func reopen() {
        guard current != nil else { return }
        clear()
        findFacts()
        load()
    }

    func close(_ item: Item) {
        let remove = { [self] in
            items.removeAll { $0 == item }
            toCut.remove(item.url)
            if item == current {
                clear()
                current = nil
                if let next = items.first { select(next) } else { (mode, results, failures, together) = (.view, [], [], false) }
            } else { findTargets() }
        }
        if item == current { leave(remove) } else { remove() }
    }

    private func clear() {
        visit += 1
        loading?.cancel()
        editor?.close()
        (editor, preview, note, status, problem, part, targets, facts, savedVersion, backedUp, mayLeave) = (nil, nil, nil, nil, nil, nil, [], [], 0, false, nil)
    }

    // MARK: Recent files

    private static var savedRecents: [URL] {
        (UserDefaults.standard.stringArray(forKey: "filesRecent") ?? []).map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func remember(_ urls: [URL]) {
        guard FileSettings.shared.recents else { return }
        recents = Array((urls.prefix(8) + recents.filter { !urls.contains($0) }).prefix(8))
        UserDefaults.standard.set(recents.map(\.path), forKey: "filesRecent")
    }

    func forgetRecents() {
        recents = []
        UserDefaults.standard.removeObject(forKey: "filesRecent")
    }

    // MARK: Loading

    /// Does `job` away from the main thread. `then` isn't called when something else has been opened since.
    private func run<T>(_ label: String, _ job: @escaping @Sendable () throws -> T, then: @escaping @MainActor (T) -> Void) {
        let mine = visit
        (status, problem, part) = (label, nil, nil)
        loading?.cancel()
        loading = Task.detached(priority: .userInitiated) {
            let report: @Sendable (Double) -> Void = { share in Task { @MainActor in if mine == FileDesk.shared.visit { FileDesk.shared.part = share } } }
            let result = await OwnThread.run { Converter.$progress.withValue(report) { Result { try job() } } }
            if Task.isCancelled { return }
            await MainActor.run {
                guard mine == FileDesk.shared.visit else { return }
                (FileDesk.shared.status, FileDesk.shared.part) = (nil, nil)
                switch result {
                case .success(let value): then(value)
                case .failure(let error): FileDesk.shared.failed(error.localizedDescription)
                }
            }
        }
    }

    private func failed(_ why: String) {
        guard gentle, mode == .edit else { return problem = why }
        (mode, instead) = (.view, true)
        load()
    }

    private func findFacts() {
        guard let url = current?.url else { return }
        let mine = visit
        Task.detached(priority: .utility) {
            let facts = await OwnThread.run { FilePreview.facts(url) }
            await MainActor.run { if mine == FileDesk.shared.visit { FileDesk.shared.facts = facts } }
        }
    }

    private func load() {
        guard let url = current?.url else { return }
        // A slow start of the mode before may still be running.
        visit += 1
        loading?.cancel()
        (status, problem, part) = (nil, nil, nil)
        if facts.isEmpty { findFacts() }
        guard FileManager.default.fileExists(atPath: url.path) else { return problem = "\(url.lastPathComponent) isn't there any more" }
        switch mode {
        case .view:
            guard preview == nil else { return }
            work = work ?? (try? DataDocs.tempDir())
            guard let work else { return problem = "The disk is full" }
            run("Opening…") { try FilePreview.make(url, work: work) } then: { [self] made in (preview, note) = (made.preview, made.note) }
        case .edit: if editor == nil { startEditor(url) }
        case .convert: findTargets()
        }
    }

    private func start(_ new: any FileEditor, _ url: URL) {
        editor = new
        savedVersion = new.version
        stamp = SafeSave.stamp(url)
        (backedUp, overwritten) = (false, false)
        cutIfAsked()
    }

    private func startEditor(_ url: URL) {
        let kind = Converter.kind(of: url), ext = url.pathExtension.lowercased()
        switch kind {
        case .image:
            run("Opening the photo…") { try PhotoEditor.load(url) } then: { [self] in start(PhotoEditor($0, source: url), url) }
        case .pdf:
            do { start(PDFEditor(try PDFEditor.load(url), ext: ext), url) } catch { failed(error.localizedDescription) }
        case .spreadsheet:
            run("Opening the table…") { try TableEditor.load(url) } then: { [self] in start(TableEditor($0, source: url), url) }
        case .audio, .video:
            work = work ?? (try? DataDocs.tempDir())
            guard let work else { return problem = "The disk is full" }
            run("Getting it ready to play…") { try MediaEditor.load(url, isVideo: kind == .video, work: work) } then: { [self] in start(MediaEditor($0, source: url), url) }
        case .plainText, .markdown, .data, .subtitle, .richText,
             .other where !url.hasDirectoryPath,
             .svg where ext == "svg":
            run("Opening the text…") { try TextFileEditor.load(url, kind: kind) } then: { [self] in start(TextFileEditor($0, ext: ext), url) }
        default:
            let first = Converter.targets(for: url).prefix(3).map(Converter.displayTitle).joined(separator: ", ")
            failed("Mac Hub can't edit this kind of file. You can view it" + (first.isEmpty ? "." : ", or convert it, for example to \(first)."))
        }
    }

    // MARK: Saving

    /// The file itself isn't written, only a copy.
    var copies: Bool { editor?.copyOnly != nil || FileSettings.shared.copies }

    /// Over the file, or as a copy beside it. `done` hears whether it worked.
    func save(copy wanted: Bool, done: @escaping (Bool) -> Void = { _ in }) {
        guard let editor, let url = current?.url, !busy else { return done(false) }
        let copy = wanted || copies
        if !copy, SafeSave.stamp(url) != stamp, !mayOverwrite(url) { return done(false) }
        let write: (URL) throws -> Void
        do { write = try editor.output() } catch { Toast.show(error.localizedDescription, ok: false); return done(false) }
        let version = editor.version, backup = !backedUp, ext = editor.ext, added = editor.added
        saving = true
        part = nil
        ActionRunner.jobs += 1
        // Not cancelled by going to another file.
        Task.detached(priority: .userInitiated) {
            let report: @Sendable (Double) -> Void = { share in Task { @MainActor in if FileDesk.shared.saving { FileDesk.shared.part = share } } }
            let result = await OwnThread.run {
                Converter.$progress.withValue(report) {
                    Result { () throws -> URL in
                        guard copy else { try SafeSave.replace(url, backup: backup, write: write); return url }
                        let out = Converter.uniqueURL(dir: url.deletingLastPathComponent(), base: url.deletingPathExtension().lastPathComponent + added, ext: ext)
                        try SafeSave.create(out, write: write)
                        return out
                    }
                }
            }
            await MainActor.run { FileDesk.shared.saved(result, editor, version, copy: copy, done) }
        }
    }

    private func saved(_ result: Result<URL, Error>, _ editor: any FileEditor, _ version: Int, copy: Bool, _ done: (Bool) -> Void) {
        ActionRunner.jobs -= 1
        (saving, part) = (false, nil)
        switch result {
        case .failure(let error):
            Toast.show(error.localizedDescription, ok: false)
            done(false)
        case .success(let url):
            Toast.show("Saved \(url.lastPathComponent)")
            if editor === self.editor {
                savedVersion = version
                if !copy {
                    (backedUp, overwritten) = (true, true)
                    stamp = SafeSave.stamp(url)
                    preview = nil
                    findFacts()
                }
                editor.saved(over: !copy)
                if editor === self.editor, mode == .view { load() }
            }
            if copy { items.append(Item(url: url)) }
            done(true)
        }
    }

    private func mayOverwrite(_ url: URL) -> Bool {
        let alert = NSAlert()
        let gone = !FileManager.default.fileExists(atPath: url.path)
        alert.messageText = gone ? "“\(url.lastPathComponent)” isn't there any more" : "“\(url.lastPathComponent)” was changed by another app"
        alert.informativeText = gone ? "Use Save a Copy to keep your changes." : "Saving puts your version in its place, without the changes of the other app. That version goes to the Trash."
        alert.addButton(withTitle: gone ? "OK" : "Cancel")
        if !gone { alert.addButton(withTitle: "Save Anyway") }
        guard alert.runModal() == .alertSecondButtonReturn else { return false }
        backedUp = false
        return true
    }

    // MARK: Converting

    var convertible: [URL] { together ? items.map(\.url) : current.map { [$0.url] } ?? [] }

    private func findTargets() {
        guard mode == .convert else { return }
        targets = Converter.commonTargets(for: convertible)
        problem = !targets.isEmpty || converting != nil ? nil
            : together ? "These files have no format in common. Turn off “All files” to convert one of them." : "Mac Hub can't convert this kind of file."
    }

    /// A drawing among the files can become a model.
    var makesSolids: Bool { targets.contains("stl") && convertible.contains { Converter.kind(of: $0) == .svg } }

    func convert(to target: String) {
        let urls = convertible, folder = FileSettings.shared.folder
        guard converting == nil, !urls.isEmpty else { return }
        converting = "Starting…"
        failures = []
        part = nil
        ActionRunner.jobs += 1
        job = Task.detached(priority: .userInitiated) {
            for (i, url) in urls.enumerated() {
                if Task.isCancelled { break }
                let label = ActionRunner.progressText(url.lastPathComponent, index: i, of: urls.count, part: nil)
                await MainActor.run { FileDesk.shared.converting = label; FileDesk.shared.part = nil }
                let report: @Sendable (Double) -> Void = { share in Task { @MainActor in if FileDesk.shared.converting == label { FileDesk.shared.part = share } } }
                let result = await OwnThread.run { Converter.$progress.withValue(report) { Result { try Converter.convert(url, to: target, into: folder) } } }
                await MainActor.run {
                    switch result {
                    case .success(let made): FileDesk.shared.results = made + FileDesk.shared.results
                    case .failure(let error): if !(error is CancellationError) { FileDesk.shared.failures.append(error.localizedDescription) }
                    }
                }
            }
            await MainActor.run {
                ActionRunner.jobs -= 1
                (FileDesk.shared.converting, FileDesk.shared.part, FileDesk.shared.job) = (nil, nil, nil)
            }
        }
    }

    func stopConverting() { job?.cancel() }
    func clearResults() { (results, failures) = ([], []) }
}
