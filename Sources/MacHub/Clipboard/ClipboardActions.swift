import AppKit
import Carbon.HIToolbox
import MacHubCore

/// On-demand clipboard cleaning. Nothing watches the clipboard in the background.
@MainActor
enum ClipboardActions {
    static let formatter = ClipboardFormatter()
    // Loaded on first use only.
    static let urls: URLCleaner? = Bundle.main.url(forResource: "clearurls-rules", withExtension: "json")
        .flatMap { try? Data(contentsOf: $0) }.flatMap { URLCleaner(rules: $0) }

    private static func clipboardText() -> String? {
        let board = NSPasteboard.general
        // Password managers mark secrets; leave those alone.
        if board.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) == true {
            Toast.show("Clipboard holds a password", ok: false); return nil
        }
        guard let text = board.string(forType: .string), !text.isEmpty else {
            Toast.show("No text on the clipboard", ok: false); return nil
        }
        return text
    }

    static func cleanLinks() {
        guard let text = clipboardText() else { return }
        guard let urls else { return Toast.show("Link rules are missing", ok: false) }
        let clean = urls.cleanLinks(in: text)
        guard clean != text else { return Toast.show("Nothing to clean", ok: true) }
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(clean, forType: .string)
        board.setData(Data(), forType: ClipboardIntegration.ownType)
        if clean.lowercased().hasPrefix("http"), !clean.contains(where: \.isWhitespace) {
            board.setString(clean, forType: .URL)
        }
        Toast.show("Links cleaned", ok: true)
    }

    /// Pastes the repaired text into the frontmost app; the cleaned copy stays on the clipboard.
    static func paste(oneLine: Bool = false) {
        guard let text = clipboardText() else { return }
        let target = NSWorkspace.shared.frontmostApplication
        var clean = formatter.clean(text, oneLine: oneLine)
        clean = urls?.cleanLinks(in: clean) ?? clean
        guard !clean.isEmpty else { return }
        Task {
            do {
                if try await FocusedAppIntegration(keepsCopy: true).deliver(clean, to: target) == .copiedForManualPaste {
                    Toast.show(AXIsProcessTrusted() ? "Copied. Press ⌘V to paste" : "Copied. Press ⌘V, or allow pasting in Settings → Permissions", ok: true)
                }
            } catch { Toast.show("Couldn't write the clipboard", ok: false) }
        }
    }
}
