import AppKit

/// Finder-selection mode: asks Finder for its selection via Apple Events
/// (one-time Automation permission). No Accessibility needed.
enum FinderSelection {
    static func current() -> [URL] {
        let src = """
        tell application "Finder"
            set out to {}
            repeat with i in (get selection)
                set end of out to POSIX path of (i as alias)
            end repeat
            return out
        end tell
        """
        var err: NSDictionary?
        guard let script = NSAppleScript(source: src) else { return [] }
        let result = script.executeAndReturnError(&err)
        if let err {
            let code = err[NSAppleScript.errorNumber] as? Int
            Toast.show(code == -1743 ? "Allow Mac Hub to control Finder in System Settings → Privacy → Automation" : "Finder error \(code ?? 0)", ok: false)
            return []
        }
        guard result.numberOfItems > 0 else { return [] }
        return (1...result.numberOfItems).compactMap { result.atIndex($0)?.stringValue }.map { URL(fileURLWithPath: $0) }
    }
}
