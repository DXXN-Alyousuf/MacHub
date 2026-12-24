import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// QuickLook thumbnails for shelf rows, cached while the shelf is open.
final class ThumbCache {
    static let shared = ThumbCache()
    private var images: [URL: NSImage] = [:]
    private var pending = Set<URL>()

    func load(_ url: URL, size: CGFloat, completion: @escaping (NSImage) -> Void) {
        if let img = images[url] { completion(img); return }
        guard pending.insert(url).inserted else { return }
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size),
                                               scale: NSScreen.main?.backingScaleFactor ?? 2,
                                               representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            DispatchQueue.main.async {
                self.pending.remove(url)
                guard let cg = rep?.cgImage else { return }
                let img = NSImage(cgImage: cg, size: NSSize(width: size, height: size))
                self.images[url] = img
                completion(img)
            }
        }
    }

    func clear() { images = [:]; pending = [] }
}

// MARK: - Controller

/// The shelf window, modelled on Dropshelf: a small floating list docked at a screen edge. Drag a file to the edge
/// and it slides in; drop files on it; drag one row, or several, back out. Built on demand and released when hidden.
final class ShelfController {
    static let shared = ShelfController()
    private var panel: ShelfPanel?
    private var content: ShelfContentView?
    private var observer: NSObjectProtocol?
    /// Opened by dragging to the edge: it closes again if that drag ends with nothing dropped on it.
    private var autoOpened = false
    var isVisible: Bool { panel?.isVisible ?? false }

    func toggle() { isVisible ? hide() : show() }

    func show() {
        ShelfStore.shared.prune()
        autoOpened = false
        let existed = isVisible
        guard let c = ensurePanel() else { return }
        c.reload()
        if !existed, panel?.setFrameUsingName("SpokeShelf2") != true || !isOnScreen(panel?.frame ?? .zero),
           let s = NSScreen.main?.visibleFrame {
            let size = c.preferredSize
            panel?.setFrame(NSRect(x: s.maxX - size.width - 12, y: s.midY - size.height / 2, width: size.width, height: size.height),
                            display: false)
        }
        resize(to: c.preferredSize)
        reveal(fade: !existed)
    }

    /// Dragging a file to the screen edge: the shelf opens there, next to the pointer.
    func showAtEdge(_ edge: ShelfEdge, screen: NSScreen, pointer: NSPoint) {
        guard !isVisible else { return }
        ShelfStore.shared.prune()
        autoOpened = true
        guard let c = ensurePanel() else { return }
        c.reload()
        let size = c.preferredSize
        let f = screen.visibleFrame
        var o = NSPoint.zero
        switch edge {
        case .right: o = NSPoint(x: f.maxX - size.width - 8, y: pointer.y - size.height / 2)
        case .left: o = NSPoint(x: f.minX + 8, y: pointer.y - size.height / 2)
        case .top: o = NSPoint(x: pointer.x - size.width / 2, y: f.maxY - size.height - 8)
        case .bottom: o = NSPoint(x: pointer.x - size.width / 2, y: f.minY + 8)
        }
        o.x = min(max(o.x, f.minX + 8), f.maxX - size.width - 8)
        o.y = min(max(o.y, f.minY + 8), f.maxY - size.height - 8)
        panel?.setFrame(NSRect(origin: o, size: size), display: false)
        reveal(fade: true)
    }

    /// A file drag ended. A shelf that opened by itself for it, and got nothing, goes away again.
    func dragFinished() {
        defer { autoOpened = false }
        if autoOpened, ShelfStore.shared.items.isEmpty { hide() }
    }

    func refresh() {
        guard isVisible, let c = content else { return }
        c.reload()
        resize(to: c.preferredSize)
    }

    func hide() {
        if let o = observer { NotificationCenter.default.removeObserver(o) }
        observer = nil
        panel?.orderOut(nil)
        panel?.contentView = nil      // release the views while idle
        panel = nil
        content = nil
        autoOpened = false
        ThumbCache.shared.clear()
    }

    // MARK: Internals

    private func ensurePanel() -> ShelfContentView? {
        if let c = content, panel != nil { return c }
        let c = ShelfContentView(frame: NSRect(x: 0, y: 0, width: ShelfContentView.width, height: 190))
        let p = ShelfPanel(contentRect: c.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.contentView = c
        p.setFrameAutosaveName("SpokeShelf2")
        panel = p
        content = c
        observer = NotificationCenter.default.addObserver(forName: .shelfChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        return c
    }

    private func reveal(fade: Bool) {
        guard let p = panel else { return }
        if fade {
            p.alphaValue = 0
            p.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.14; p.animator().alphaValue = 1 }
        } else {
            p.orderFrontRegardless()
        }
    }

    /// Keeps the top-left corner fixed while the list grows or shrinks.
    private func resize(to size: NSSize) {
        guard let p = panel else { return }
        let top = p.frame.maxY
        p.setFrame(NSRect(x: p.frame.minX, y: top - size.height, width: size.width, height: size.height), display: true)
    }

    private func isOnScreen(_ r: NSRect) -> Bool {
        NSScreen.screens.contains { $0.visibleFrame.intersects(r) }
    }
}

final class ShelfPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - Content

final class BlockMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(_ title: String, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { handler() }
}

final class ShelfTableView: NSTableView {
    var onDelete: (() -> Void)?
    var menuProvider: ((Int) -> NSMenu?)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 { onDelete?() } else { super.keyDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let r = row(at: convert(event.locationInWindow, from: nil))
        guard r >= 0 else { return nil }
        if !selectedRowIndexes.contains(r) { selectRowIndexes([r], byExtendingSelection: false) }
        return menuProvider?(r)
    }
}

final class ShelfCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("ShelfCell")
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let remove = NSButton()
    private var url: URL?
    private var onRemove: ((URL) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.id
        icon.imageScaling = .scaleProportionallyUpOrDown
        name.font = .systemFont(ofSize: 13, weight: .medium)
        name.lineBreakMode = .byTruncatingMiddle
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        remove.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Remove")
        remove.isBordered = false
        remove.contentTintColor = .tertiaryLabelColor
        remove.target = self
        remove.action = #selector(removeTapped)
        remove.toolTip = "Remove from shelf"
        [icon, name, detail, remove].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        icon.frame = NSRect(x: 12, y: (h - 34) / 2, width: 34, height: 34)
        remove.frame = NSRect(x: w - 30, y: (h - 18) / 2, width: 18, height: 18)
        let textW = max(40, w - 12 - 34 - 10 - 38)
        name.frame = NSRect(x: 56, y: h / 2 + 1, width: textW, height: 17)
        detail.frame = NSRect(x: 56, y: h / 2 - 17, width: textW, height: 15)
    }

    func configure(_ url: URL, onRemove: @escaping (URL) -> Void) {
        self.url = url
        self.onRemove = onRemove
        name.stringValue = url.lastPathComponent
        icon.image = NSWorkspace.shared.icon(forFile: url.path)
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .fileSizeKey, .localizedTypeDescriptionKey])
        if !FileManager.default.fileExists(atPath: url.path) {
            detail.stringValue = "Missing"
        } else if v?.isDirectory == true, v?.isPackage != true {
            detail.stringValue = "Folder"
        } else {
            let size = ByteCountFormatter.string(fromByteCount: Int64(v?.fileSize ?? 0), countStyle: .file)
            detail.stringValue = [size, v?.localizedTypeDescription].compactMap { $0 }.joined(separator: " · ")
        }
        ThumbCache.shared.load(url, size: 68) { [weak self] img in
            if self?.url == url { self?.icon.image = img }
        }
    }

    @objc private func removeTapped() { if let u = url { onRemove?(u) } }
}

/// "Drag all": one drag carrying every file on the shelf.
final class ShelfDragAllView: NSView, NSDraggingSource {
    var urls: () -> [URL] = { [] }
    var onSession: ((Bool) -> Void)?
    private var carried: [URL] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.1).cgColor
        let img = NSImageView(image: NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: nil) ?? NSImage())
        img.contentTintColor = .secondaryLabelColor
        img.frame = NSRect(x: 10, y: 5, width: 16, height: 16)
        let label = NSTextField(labelWithString: "Drag all")
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.frame = NSRect(x: 30, y: 5, width: 70, height: 16)
        addSubview(img)
        addSubview(label)
        toolTip = "Drag every item at once"
    }
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// The shelf moves by its background; without this the button counts as background and the drag moves the shelf.
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        carried = urls()
        guard !carried.isEmpty else { return }
        let items = carried.enumerated().map { i, u -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: u as NSURL)
            item.setDraggingFrame(NSRect(x: CGFloat(i % 5) * 6, y: CGFloat(i % 5) * -6, width: 40, height: 40),
                                  contents: NSWorkspace.shared.icon(forFile: u.path))
            return item
        }
        onSession?(true)
        beginDraggingSession(with: items, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? ShelfStore.shared.dragMask : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onSession?(false)
        ShelfStore.shared.dragEnded(carried, operation: operation)
        carried = []
    }
}

final class ShelfContentView: NSVisualEffectView, NSTableViewDataSource, NSTableViewDelegate {
    static let width: CGFloat = 288
    private static let headerH: CGFloat = 46
    private static let footerH: CGFloat = 40
    private static let rowH: CGFloat = 48

    private let store = ShelfStore.shared
    private let title = NSTextField(labelWithString: "Shelf")
    private let count = NSTextField(labelWithString: "")
    private let mode = NSSegmentedControl(labels: ["Copy", "Move"], trackingMode: .selectOne, target: nil, action: nil)
    private let clearButton = NSButton()
    private let closeButton = NSButton()
    private let scroll = NSScrollView()
    private let table = ShelfTableView()
    private let empty = NSTextField(labelWithString: "Drop files here")
    private let dragAll = ShelfDragAllView(frame: NSRect(x: 0, y: 0, width: 104, height: 26))

    private var hovering = true
    private var targeted = false {
        didSet { layer?.borderWidth = targeted ? 2 : 0 }
    }
    private var draggingOut = false
    private var wasCollapsed = false
    private var dragged: [URL] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.masksToBounds = true
        layer?.borderColor = NSColor.controlAccentColor.cgColor

        title.font = .systemFont(ofSize: 14, weight: .semibold)
        count.font = .systemFont(ofSize: 11)
        count.textColor = .secondaryLabelColor

        mode.segmentStyle = .rounded
        mode.controlSize = .small
        mode.font = .systemFont(ofSize: 11)
        mode.target = self
        mode.action = #selector(modeChanged)
        mode.toolTip = "Copy: dragging a file out copies it. Move: it moves the file out of its folder."

        clearButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "Clear shelf")
        clearButton.isBordered = false
        clearButton.contentTintColor = .secondaryLabelColor
        clearButton.target = self
        clearButton.action = #selector(clearTapped)
        clearButton.toolTip = "Clear shelf"
        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")
        closeButton.isBordered = false
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(closeTapped)
        closeButton.toolTip = "Close shelf (the files stay)"

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = Self.rowH
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.allowsMultipleSelection = true
        table.style = .plain
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openClicked)
        table.registerForDraggedTypes([.fileURL])
        table.draggingDestinationFeedbackStyle = .none
        table.setDraggingSourceOperationMask([], forLocal: true)
        table.onDelete = { [weak self] in self?.removeSelected() }
        table.menuProvider = { [weak self] row in self?.menu(for: row) }

        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        empty.font = .systemFont(ofSize: 13)
        empty.textColor = .secondaryLabelColor
        empty.alignment = .center

        dragAll.urls = { [weak self] in self?.store.items ?? [] }
        dragAll.onSession = { [weak self] on in
            self?.draggingOut = on
            if !on { self?.updateCollapse() }
        }

        [title, count, mode, clearButton, closeButton, scroll, empty, dragAll].forEach(addSubview)
        registerForDraggedTypes([.fileURL])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Size and layout

    private var collapsed: Bool { store.minimizeInactive && !hovering && !targeted && !draggingOut }

    var preferredSize: NSSize {
        if collapsed { return NSSize(width: Self.width, height: Self.headerH) }
        let n = store.items.count
        if n == 0 { return NSSize(width: Self.width, height: 190) }
        return NSSize(width: Self.width, height: Self.headerH + CGFloat(min(n, 7)) * Self.rowH + 6 + Self.footerH)
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let hasItems = !store.items.isEmpty
        let top = h - Self.headerH
        closeButton.frame = NSRect(x: w - 34, y: top + 14, width: 20, height: 20)
        clearButton.frame = NSRect(x: w - 60, y: top + 14, width: 20, height: 20)
        mode.frame = NSRect(x: w - 60 - 8 - 104, y: top + 13, width: 104, height: 22)
        title.frame = NSRect(x: 16, y: top + 23, width: 96, height: 18)
        count.frame = NSRect(x: 16, y: top + 7, width: 96, height: 15)
        let hideBody = collapsed
        scroll.isHidden = hideBody || !hasItems
        dragAll.isHidden = hideBody || !hasItems
        empty.isHidden = hideBody || hasItems
        scroll.frame = NSRect(x: 0, y: Self.footerH, width: w, height: max(0, top - Self.footerH - 6))
        dragAll.frame = NSRect(x: 14, y: 7, width: 104, height: 26)
        empty.frame = NSRect(x: 10, y: top / 2 - 10, width: w - 20, height: 20)
    }

    func reload() {
        table.reloadData()
        let n = store.items.count
        count.stringValue = n == 1 ? "1 Item" : "\(n) Items"
        mode.selectedSegment = store.moveOnDrag ? 1 : 0
        table.setDraggingSourceOperationMask(store.dragMask, forLocal: false)
        wasCollapsed = collapsed
        needsLayout = true
    }

    private func updateCollapse() {
        let now = collapsed
        if now != wasCollapsed {
            wasCollapsed = now
            ShelfController.shared.refresh()
        }
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; updateCollapse() }
    override func mouseExited(with event: NSEvent) { hovering = false; updateCollapse() }

    // MARK: Actions

    @objc private func modeChanged() {
        store.moveOnDrag = mode.selectedSegment == 1
        table.setDraggingSourceOperationMask(store.dragMask, forLocal: false)
    }
    @objc private func clearTapped() { store.clear() }
    @objc private func closeTapped() { ShelfController.shared.hide() }

    @objc private func openClicked() {
        let r = table.clickedRow
        guard r >= 0, r < store.items.count else { return }
        NSWorkspace.shared.open(store.items[r])
    }

    private func removeSelected() {
        let urls = table.selectedRowIndexes.compactMap { store.items.indices.contains($0) ? store.items[$0] : nil }
        store.remove(urls)
    }

    private func selectedURLs() -> [URL] {
        table.selectedRowIndexes.compactMap { store.items.indices.contains($0) ? store.items[$0] : nil }
    }

    private func menu(for row: Int) -> NSMenu? {
        let urls = selectedURLs()
        guard !urls.isEmpty else { return nil }
        let m = NSMenu()
        m.addItem(BlockMenuItem("Open") { urls.forEach { NSWorkspace.shared.open($0) } })
        m.addItem(BlockMenuItem("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(urls) })
        m.addItem(BlockMenuItem("Quick Look") { Tools.process("/usr/bin/qlmanage", ["-p"] + urls.map(\.path), success: nil, failure: nil) })
        m.addItem(BlockMenuItem("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
            Toast.show("Path copied")
        })
        m.addItem(.separator())
        m.addItem(BlockMenuItem("Remove from Shelf") { ShelfStore.shared.remove(urls) })
        return m
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { store.items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard store.items.indices.contains(row) else { return nil }
        let cell = (tableView.makeView(withIdentifier: ShelfCell.id, owner: self) as? ShelfCell) ?? ShelfCell(frame: .zero)
        cell.configure(store.items[row]) { [weak self] url in self?.store.remove(url) }
        return cell
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        store.items.indices.contains(row) ? store.items[row] as NSURL : nil
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
                   forRowIndexes rowIndexes: IndexSet) {
        dragged = rowIndexes.compactMap { store.items.indices.contains($0) ? store.items[$0] : nil }
        draggingOut = true
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
                   operation: NSDragOperation) {
        draggingOut = false
        let urls = dragged
        dragged = []
        store.dragEnded(urls, operation: operation)
        updateCollapse()
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        if info.draggingSource is NSTableView || info.draggingSource is ShelfDragAllView { return [] }
        tableView.setDropRow(-1, dropOperation: .on)
        targeted = true
        return .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        targeted = false
        return accept(info)
    }

    // MARK: Dropping files on the shelf

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingSource is NSTableView || sender.draggingSource is ShelfDragAllView { return [] }
        targeted = true
        updateCollapse()
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { targeted = false; updateCollapse() }
    override func draggingEnded(_ sender: NSDraggingInfo) { targeted = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        targeted = false
        return accept(sender)
    }

    private func accept(_ info: NSDraggingInfo) -> Bool {
        let urls = (info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                        options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else { return false }
        store.add(urls, reveal: false)
        return true
    }
}
