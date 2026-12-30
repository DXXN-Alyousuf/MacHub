import AppKit
import os

enum ActionRunner {
    static func run(_ wedge: Wedge, urls: [URL]) {
        if urls.isEmpty, wedge.needsFiles { Toast.show("No files", ok: false); return }
        switch wedge.type {
        case "format":
            let target = wedge.params?["to"] ?? ""
            background(urls) { u in try Converter.convert(u, to: target).count } done: { made, errors in
                errors.isEmpty ? "Converted → \(plural(made))" + (target == "gif" && urls.contains(where: MediaDocs.isLongerThanGIF) ? " · first 10 seconds only" : "")
                               : (made > 0 ? "\(made) done · " : "") + errors[0]
            }
        case "tool", "app":
            guard let app = Wedge.appURL(wedge.params?["app"] ?? "") else { Toast.show("App not found", ok: false); return }
            if urls.isEmpty || wedge.type == "app" {
                NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
            } else {
                NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            }
        case "builtin":
            Tools.run(wedge.params?["name"] ?? "", params: wedge.params ?? [:])
        case "shell":
            guard let command = wedge.params?["command"], !command.isEmpty else { Toast.show("Shell needs a “command”", ok: false); return }
            // Files arrive as "$@" (and $1, $2…); the command runs in zsh.
            jobs += 1
            Task.detached {
                let (succeeded, out) = await OwnThread.run { () -> (Bool, String) in
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
                    p.arguments = ["-c", command, "spoke"] + urls.map(\.path)
                    let pipe = Pipe()
                    p.standardOutput = pipe
                    p.standardError = pipe
                    do { try p.run() } catch { return (false, error.localizedDescription) }
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    p.waitUntilExit()
                    return (p.terminationStatus == 0, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
                }
                let line = out.split(separator: "\n").first.map(String.init) ?? (succeeded ? "Done" : "Command failed")
                await MainActor.run { jobs -= 1; Toast.show(line, ok: succeeded) }
            }
        case "url":
            guard var raw = wedge.params?["url"], !raw.isEmpty else { Toast.show("Link needs a “url”", ok: false); return }
            if !raw.contains("://") { raw = "https://" + raw }
            if let u = URL(string: raw) { NSWorkspace.shared.open(u) } else { Toast.show("Not a valid link", ok: false) }
        case "snippet":
            guard let text = wedge.params?["text"], !text.isEmpty else { Toast.show("Snippet needs “text”", ok: false); return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            Toast.show("Snippet copied")
        case "shortcut":
            guard let name = wedge.params?["name"], !name.isEmpty else { Toast.show("Shortcut needs a “name”", ok: false); return }
            let inputs = urls.flatMap { ["-i", $0.path] }
            Tools.process("/usr/bin/shortcuts", ["run", name] + inputs, success: "Ran “\(name)”", failure: "Shortcut “\(name)” failed")
        case "action":
            action(wedge.params?["name"] ?? "", wedge: wedge, urls: urls)
        default:
            Toast.show("Unknown wedge type “\(wedge.type)”", ok: false)
        }
    }

    /// "2 of 5 · clip.mov · 43%"
    static func progressText(_ name: String, index: Int, of count: Int, part: Double?) -> String {
        [count > 1 ? "\(index + 1) of \(count)" : nil, name.count > 40 ? name.prefix(24) + "…" + name.suffix(12) : name,
         part.map { "\(Int(min(max($0, 0), 1) * 100))%" }].compactMap { $0 }.joined(separator: " · ")
    }

    /// Work that a restart would cut off: conversions, shell commands and model downloads. Changed on the main thread only.
    static var jobs = 0

    /// Runs `work` on each file off the main thread, then shows one summary toast. Work that takes over a second shows how far it is.
    private static func background(_ urls: [URL], work: @escaping (URL) throws -> Int,
                                   done: @escaping (Int, [String]) -> String) {
        jobs += 1
        Task.detached(priority: .userInitiated) {
            var made = 0
            var errors: [String] = []
            let state = OSAllocatedUnfairLock(initialState: "")
            let ticker = Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                while !Task.isCancelled {
                    Toast.show(state.withLock { $0 }, working: true)
                    try? await Task.sleep(for: .milliseconds(400))
                }
            }
            for (i, u) in urls.enumerated() {
                let report: @Sendable (Double?) -> Void = { part in
                    state.withLock { $0 = progressText(u.lastPathComponent, index: i, of: urls.count, part: part) }
                }
                report(nil)
                do {
                    let new = try await OwnThread.run { try Converter.$progress.withValue({ report($0) }) { try work(u) } }
                    made += new
                } catch { errors.append(error.localizedDescription) }
            }
            ticker.cancel()
            let msg = done(made, errors)
            let ok = errors.isEmpty
            await MainActor.run { jobs -= 1; Toast.show(msg, ok: ok) }
        }
    }

    private static func plural(_ n: Int) -> String { "\(n) file\(n == 1 ? "" : "s")" }

    private static func action(_ name: String, wedge: Wedge, urls: [URL]) {
        switch name {
        case "airdrop":
            NSApp.activate(ignoringOtherApps: true)
            NSSharingService(named: .sendViaAirDrop)?.perform(withItems: urls)
        case "mail":
            NSApp.activate(ignoringOtherApps: true)
            NSSharingService(named: .composeEmail)?.perform(withItems: urls)
        case "copy":
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects(urls as [NSURL])
            Toast.show("Copied \(plural(urls.count))")
        case "copyPath":
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
            Toast.show("Path copied")
        case "copyName":
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(urls.map(\.lastPathComponent).joined(separator: "\n"), forType: .string)
            Toast.show("Name copied")
        case "reveal":
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        case "open":
            urls.forEach { NSWorkspace.shared.open($0) }
        case "viewAndEdit":
            MainActor.assumeIsolated { FileDesk.shared.show(urls, as: .view) }
        case "terminal":
            let dir = urls[0].hasDirectoryPath ? urls[0] : urls[0].deletingLastPathComponent()
            shell("/usr/bin/open", ["-a", "Terminal", dir.path])
        case "quicklook":
            shell("/usr/bin/qlmanage", ["-p"] + urls.map(\.path))
        case "shelf":
            ShelfStore.shared.add(urls)
            Toast.show("Added \(plural(urls.count)) to the shelf")
        case "trash":
            NSWorkspace.shared.recycle(urls) { trashed, error in
                Toast.show(error == nil ? "Moved \(plural(trashed.count)) to Trash" : "Couldn't trash: \(error!.localizedDescription)",
                           ok: error == nil)
            }
        case "zip":
            background(urls) { u in
                let out = Converter.uniqueURL(dir: u.deletingLastPathComponent(), base: u.deletingPathExtension().lastPathComponent, ext: "zip")
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                p.arguments = ["-c", "-k", "--keepParent", u.path, out.path]
                try p.run()
                p.waitUntilExit()
                guard p.terminationStatus == 0 else { throw Converter.Failure(message: "Couldn't compress \(u.lastPathComponent)") }
                return 1
            } done: { made, errors in errors.isEmpty ? "Compressed \(plural(made))" : errors[0] }
        case "mergePDF":
            background([urls[0]]) { _ in _ = try Converter.mergePDF(urls); return 1 } done: { _, errors in
                errors.isEmpty ? "Merged into one PDF" : errors[0]
            }
        case "removeBackground":
            background(urls) { u in _ = try BackgroundRemoval.remove(u); return 1 } done: { made, errors in
                errors.isEmpty ? "Removed background from \(plural(made))" : errors[0]
            }
        case "editBackground":
            MainActor.assumeIsolated { BackgroundEditor.shared.show(urls[0]) }
            if urls.count > 1 { Toast.show("Opened the first of \(urls.count) pictures") }
        case "resizeImage":
            let size = wedge.params?["size"] ?? "50%"
            background(urls) { u in _ = try ImageTools.resize(u, to: size); return 1 } done: { made, errors in
                errors.isEmpty ? "Resized \(plural(made))" : (made > 0 ? "\(made) done · " : "") + errors[0]
            }
        case "compressImage":
            background(urls) { u in _ = try ImageTools.compress(u); return 1 } done: { made, errors in
                errors.isEmpty ? "Made \(plural(made)) smaller" : (made > 0 ? "\(made) done · " : "") + errors[0]
            }
        case "removeLocation":
            background(urls) { u in _ = try ImageTools.removeLocation(u); return 1 } done: { made, errors in
                errors.isEmpty ? "Removed the location from \(plural(made))" : (made > 0 ? "\(made) done · " : "") + errors[0]
            }
        case "move":
            guard let folder = wedge.params?["folder"] else { Toast.show("Move needs a “folder”", ok: false); return }
            let dest = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath, isDirectory: true)
            let (moved, already) = move(urls, to: dest)
            Toast.show(already == urls.count ? "Already there" : "Moved \(moved) of \(urls.count)" + (already > 0 ? " · \(already) already there" : ""),
                       ok: moved + already == urls.count)
        default:
            Toast.show("Unknown action “\(name)”", ok: false)
        }
    }

    /// Moves files into a folder. Files that are in it already stay as they are.
    static func move(_ urls: [URL], to dest: URL) -> (moved: Int, already: Int) {
        func real(_ url: URL) -> String? { try? url.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath }
        var moved = 0, already = 0
        for u in urls {
            if let folder = real(dest), real(u.deletingLastPathComponent()) == folder { already += 1; continue }
            let target = Converter.uniqueURL(dir: dest, base: u.deletingPathExtension().lastPathComponent, ext: u.pathExtension)
            if (try? FileManager.default.moveItem(at: u, to: target)) != nil { moved += 1 }
        }
        return (moved, already)
    }

    private static func shell(_ path: String, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }
}

/// Tiny non-activating HUD for results. Built on demand and released after it fades.
enum Toast {
    private static var panel: NSPanel?
    private static var token = 0
    private static var working = false

    /// `working` is for progress: it stays until the next toast, and never covers a message that is still showing.
    static func show(_ text: String, ok: Bool = true, working: Bool = false) {
        DispatchQueue.main.async {
            if working, panel != nil, !self.working { return }
            self.working = working
            let label = NSTextField(labelWithString: text)
            label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            label.textColor = .labelColor
            label.sizeToFit()
            let icon = NSImageView(image: NSImage(systemSymbolName: working ? "hourglass" : ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                                                  accessibilityDescription: nil) ?? NSImage())
            icon.contentTintColor = working ? .secondaryLabelColor : ok ? .systemGreen : .systemOrange
            let size = NSSize(width: label.frame.width + 56, height: 40)
            let effect = GlassView(frame: NSRect(origin: .zero, size: size), radius: 20)
            icon.frame = NSRect(x: 14, y: 10, width: 20, height: 20)
            label.frame.origin = NSPoint(x: 40, y: (size.height - label.frame.height) / 2)
            effect.addSubview(icon)
            effect.addSubview(label)
            // Progress reuses the panel, so it doesn't flicker.
            let p = panel ?? NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isFloatingPanel = true
            p.level = .statusBar
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.contentView = effect
            if let s = NSScreen.main {
                p.setFrame(NSRect(origin: NSPoint(x: s.frame.midX - size.width / 2, y: s.visibleFrame.minY + 80), size: size), display: true)
            }
            p.orderFrontRegardless()
            panel = p
            token += 1
            let mine = token
            guard !working else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                guard mine == token else { return }
                panel?.orderOut(nil)
                panel = nil     // release the window while idle
            }
        }
    }
}
