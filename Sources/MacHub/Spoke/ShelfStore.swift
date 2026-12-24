import AppKit
import Observation

extension Notification.Name {
    /// The shelf's files or settings changed: the open shelf window reloads.
    static let shelfChanged = Notification.Name("SpokeShelfChanged")
    /// The last file left the shelf: any open wheel closes, since there is nothing left to show.
    static let shelfEmptied = Notification.Name("SpokeShelfEmptied")
}

enum ShelfEdge: String, CaseIterable {
    case left, right, top, bottom
    var title: String { rawValue.capitalized }
}

/// Files parked on the shelf. Persisted as plain paths. Behaviour follows Dropshelf: dragging a file to a screen edge
/// opens the shelf, dragging out empties it unless "retain" is on, and the shelf can close itself after a drag-out.
@Observable
final class ShelfStore {
    static let shared = ShelfStore()
    var items: [URL] = []
    /// What was on the shelf before it was last cleared or emptied, for "Reopen Last Shelf".
    private(set) var lastItems: [URL] = []

    /// Dragging out prefers moving the files (Finder falls back to copying across volumes). Off: always copy.
    var moveOnDrag: Bool { didSet { save(moveOnDrag, "shelfMoveOnDrag") } }
    /// Keep the files on the shelf after they were dragged out (copy mode).
    var retainAfterDrag: Bool { didSet { save(retainAfterDrag, "shelfRetainAfterDrag") } }
    var closeAfterDrag: Bool { didSet { save(closeAfterDrag, "shelfCloseAfterDrag") } }
    /// Shrink the shelf to its header while the pointer is away (event-driven, no timer).
    var minimizeInactive: Bool {
        didSet { save(minimizeInactive, "shelfMinimizeInactive"); changed() }
    }
    /// Dragging a file to the screen edge opens the shelf.
    var edgeEnabled: Bool { didSet { save(edgeEnabled, "shelfEdgeEnabled") } }
    var edge: ShelfEdge { didSet { UserDefaults.standard.set(edge.rawValue, forKey: "shelfEdge") } }

    private let key = "shelfPaths"

    init() {
        let d = UserDefaults.standard
        let paths = d.stringArray(forKey: key) ?? []
        items = paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        moveOnDrag = d.object(forKey: "shelfMoveOnDrag") as? Bool ?? true
        retainAfterDrag = d.bool(forKey: "shelfRetainAfterDrag")
        closeAfterDrag = d.bool(forKey: "shelfCloseAfterDrag")
        minimizeInactive = d.bool(forKey: "shelfMinimizeInactive")
        edgeEnabled = d.object(forKey: "shelfEdgeEnabled") as? Bool ?? true
        edge = ShelfEdge(rawValue: d.string(forKey: "shelfEdge") ?? "") ?? .right
    }

    private func save(_ v: Bool, _ key: String) {
        UserDefaults.standard.set(v, forKey: key)
        NotificationCenter.default.post(name: .shelfChanged, object: nil)
    }

    /// What a drag out of the shelf offers the destination.
    var dragMask: NSDragOperation { moveOnDrag ? [.move, .copy] : .copy }

    // MARK: Changing the shelf

    /// `reveal`: also open the shelf so the user sees where the files went.
    func add(_ urls: [URL], reveal: Bool = true) {
        for u in urls where !items.contains(u) { items.append(u) }
        persist()
        changed()
        if reveal { ShelfController.shared.show() }
    }

    func remove(_ url: URL) { remove([url]) }

    func remove(_ urls: [URL]) {
        let before = items
        items.removeAll { urls.contains($0) }
        guard items != before else { return }
        afterRemoval(before: before)
    }

    func clear() {
        let before = items
        items = []
        afterRemoval(before: before)
    }

    /// Put back whatever was on the shelf before it was last emptied.
    func reopenLast() {
        guard !lastItems.isEmpty else { Toast.show("No previous shelf", ok: false); return }
        add(lastItems.filter { FileManager.default.fileExists(atPath: $0.path) })
    }

    func prune() {
        let kept = items.filter { FileManager.default.fileExists(atPath: $0.path) }
        if kept.count != items.count { items = kept; persist(); changed() }
    }

    // MARK: Drag out

    /// A drag out of the shelf finished with `operation` (empty = dropped nowhere).
    func dragEnded(_ urls: [URL], operation: NSDragOperation) {
        guard !operation.isEmpty else { return }
        // Moved files are gone from where they were, so they leave the shelf. Copies leave unless "retain" is on.
        if operation.contains(.move) || !retainAfterDrag { remove(urls) }
        if closeAfterDrag {
            // Deferred: this runs inside the drag source's callback, which belongs to the window being released.
            DispatchQueue.main.async { ShelfController.shared.hide() }
        }
    }

    // MARK: Helpers

    private func afterRemoval(before: [URL]) {
        if items.isEmpty, !before.isEmpty { lastItems = before }
        persist()
        changed()
        if items.isEmpty {
            NotificationCenter.default.post(name: .shelfEmptied, object: nil)
            // The shelf disappears as soon as it is empty.
            DispatchQueue.main.async { ShelfController.shared.hide() }
        }
    }

    private func changed() { NotificationCenter.default.post(name: .shelfChanged, object: nil) }

    private func persist() { UserDefaults.standard.set(items.map(\.path), forKey: key) }
}
