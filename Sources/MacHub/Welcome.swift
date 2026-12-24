import AppKit
import MacHubCore
import SwiftUI

/// The guide shown at first launch, and again from Settings → General. It asks for nothing by itself.
@MainActor @Observable
final class Welcome: NSObject, NSWindowDelegate {
    static let shared = Welcome()
    static let pages = 4

    var page = 0
    var model = Prefs.shared.speechModel
    /// nil when nothing is downloading.
    private(set) var progress: Double?
    private(set) var status = ""
    @ObservationIgnored private var window: NSWindow?

    static var isFirstLaunch: Bool { !UserDefaults.standard.bool(forKey: "launched") }

    func show() {
        UserDefaults.standard.set(true, forKey: "launched")
        NSApp.activate(ignoringOtherApps: true)
        if let window { window.makeKeyAndOrderFront(nil); return }
        page = 0
        model = Prefs.shared.speechModel
        if progress == nil { status = "" }
        let w = NSWindow(contentViewController: NSHostingController(rootView: WelcomeView(guide: self)))
        w.title = "Welcome to Mac Hub"
        w.styleMask = [.titled, .closable]
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        window = w
        w.makeKeyAndOrderFront(nil)
    }

    var isOpen: Bool { window != nil }
    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        let w = window
        window = nil
        DispatchQueue.main.async { w?.contentViewController = nil }
        UpdateCheck.shared.checkIfDue()
    }

    var isDownloaded: Bool { SpeechModel.catalog.first { $0.id == model }.map { ParakeetProvider.isInstalled($0) } ?? false }

    func download() {
        guard progress == nil, let model = SpeechModel.catalog.first(where: { $0.id == model }) else { return }
        progress = 0
        status = isDownloaded ? "Loading \(model.name)…" : "Downloading \(model.name)…"
        let prefs = Prefs.shared
        Task {
            defer { progress = nil }
            if !prefs.hasChosenLanguage {
                let known = model.engine == .apple ? await AppleSpeechProvider.languages() : model.languages ?? ["en"]
                if let i = SettingsWindow.closest(to: Locale.current.identifier, in: known) { prefs.language = known[i] }
            }
            do {
                try await model.install(language: prefs.language) { self.progress = $0 }
                prefs.speechModel = model.id
                SettingsWindow.shared.onSpeechModel?()
                status = "\(model.name) is ready."
            } catch { status = "Download failed: \(error.localizedDescription)" }
        }
    }
}

struct WelcomeView: View {
    @Bindable var guide: Welcome

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch guide.page {
                case 0: tour
                case 1: permissions
                case 2: speech
                default: ready
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 32).padding(.top, 26)
            Divider()
            HStack {
                Button("Back") { guide.page -= 1 }.opacity(guide.page == 0 ? 0 : 1).disabled(guide.page == 0)
                Spacer()
                HStack(spacing: 6) {
                    ForEach(0..<Welcome.pages, id: \.self) { i in
                        Circle().fill(i == guide.page ? Color.accentColor : Color.secondary.opacity(0.35)).frame(width: 7, height: 7)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Page \(guide.page + 1) of \(Welcome.pages)")
                Spacer()
                if guide.page < Welcome.pages - 1 {
                    Button("Continue") { guide.page += 1 }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Done") { guide.close() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
        }
        .frame(width: 640, height: 580)
    }

    private func heading(_ title: String, _ text: String) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.title.bold())
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 16)
    }

    private func row(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.system(size: 20)).foregroundStyle(Color.accentColor).frame(width: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    /// "Press ⌥ Space", or where to find it when the shortcut was removed.
    private func press(_ shortcut: Shortcut) -> String {
        shortcut.combo.map { "Press \($0.label)" } ?? "Use the menu-bar menu"
    }

    private var tour: some View {
        VStack(spacing: 0) {
            heading("Welcome to Mac Hub", "Small tools for your files, your voice, your screen and your clipboard. They all live in the menu bar.")
            VStack(alignment: .leading, spacing: 16) {
                row("circle.hexagongrid.fill", "Wheels", "Drag files and hold ⌘ to convert, shrink, share or move them. \(press(.finder)) for a timer, colour picker, auto clicker, your apps and more.")
                row("mic.fill", "Dictation", "\(QuillController.hint()). Your words appear in the app you are using.")
                row("text.viewfinder", "Screen", "\(press(.screenText)) to copy text from the screen, \(press(.scroll).lowercasedFirst) to capture a long page, \(press(.qr).lowercasedFirst) to read a QR code.")
                row("tray.full.fill", "Shelf", "Drag files to the edge of the screen and hold them there. The shelf keeps them until you need them.")
                row("wand.and.stars", "Clipboard", "Tracking codes are removed from links you copy, and text copied from a terminal is tidied.")
            }
        }
    }

    private var permissions: some View {
        VStack(spacing: 0) {
            heading("Permissions", "Allow the ones for the features you want. The rest can wait: Mac Hub asks when a feature needs one.")
            VStack(spacing: 10) {
                ForEach(Permission.allCases) { permission in
                    PermissionRow(permission: permission, ui: .shared)
                    if permission != Permission.allCases.last { Divider() }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in SettingsModel.shared.permissionChecks += 1 }
    }

    private var speech: some View {
        let busy = guide.progress != nil
        return VStack(spacing: 0) {
            heading("Speech model", "Dictation needs one of these. It is downloaded once, and then your voice is turned into text on this Mac.")
            Picker("Speech model", selection: $guide.model) {
                ForEach(SpeechModel.catalog) { model in
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(Text(model.name).font(.headline))  \(Text(model.sizeLabel).foregroundStyle(.secondary))")
                        Text(model.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 3)
                    .tag(model.id)
                }
            }
            .pickerStyle(.radioGroup).labelsHidden().disabled(busy)
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 12) {
                Button(guide.isDownloaded ? "Use This One" : "Download") { guide.download() }.disabled(busy)
                if let progress = guide.progress { ProgressView(value: progress).frame(width: 140).accessibilityLabel("Download progress") }
                Text(guide.status).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
            }
            .padding(.top, 14)
        }
    }

    private var ready: some View {
        VStack(spacing: 0) {
            heading("You’re ready", "Mac Hub has no Dock icon. Look for it at the top right, in the menu bar.")
            VStack(alignment: .leading, spacing: 18) {
                row("circle.hexagongrid.fill", "Try the wheel", "\(press(.finder)). Point at a slice to see its name, then click it. Click the middle for the next wheel, or press Esc to close.")
                row("mic.fill", "Try dictation", "Click in any text field. \(QuillController.hint()).")
                row("gearshape.fill", "Make it yours", "Settings changes every wheel, shortcut and menu line.")
                if guide.progress != nil { row("arrow.down.circle", "Still downloading", "The speech model keeps downloading after you close this window.") }
                Divider()
                Toggle("Tell me when a new version is out", isOn: Bindable(UpdateCheck.shared).automatic)
                Text("Asks GitHub once a day for the list of versions. GitHub sees your internet address, as any website does, and nothing else about you or this Mac.")
                    .font(.caption).foregroundStyle(.secondary).padding(.top, -12)
                Button("Open Settings…") { guide.close(); StatusMenu.shared.showSettings(.general) }
            }
        }
    }
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
