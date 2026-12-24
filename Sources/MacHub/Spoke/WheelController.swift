import AppKit
import SwiftUI

final class WheelPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Receives drops/clicks and maps the point to the shelf or a wedge.
final class WheelDropView: NSView {
    weak var controller: WheelController?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, .URL, NSPasteboard.PasteboardType("NSFilenamesPboardType")])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    private var layout: WheelLayout? { controller?.state.layout }

    private func region(_ p: NSPoint) -> WheelLayout.Region {
        guard let l = layout else { return .none }
        return l.region(dx: p.x - l.center.x, dy: p.y - l.center.y)
    }
    private func index(_ p: NSPoint) -> Int? {
        guard let l = layout else { return nil }
        return l.g.index(dx: p.x - l.center.x, dy: p.y - l.center.y)
    }

    // Only the shelf arc is interactive SwiftUI (drag icons out); everywhere else this view handles events itself.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return region(local) == .shelf ? super.hitTest(point) : self
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Pick an operation the drag source actually allows (Finder often offers move-only on the same volume).
    private func operation(_ s: NSDraggingInfo) -> NSDragOperation {
        let m = s.draggingSourceOperationMask
        for op in [NSDragOperation.copy, .generic, .link, .move] where m.contains(op) { return op }
        return .copy
    }

    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { draggingUpdated(s) }
    override func draggingUpdated(_ s: NSDraggingInfo) -> NSDragOperation {
        let p = convert(s.draggingLocation, from: nil)
        switch region(p) {
        case .shelf:
            controller?.state.shelfHot = true
            controller?.state.hovered = nil
            return operation(s)
        case .wheel:
            controller?.state.shelfHot = false
            let i = index(p)
            if controller?.state.hovered != i { controller?.state.hovered = i }
            return i == nil ? [] : operation(s)
        default:
            controller?.state.shelfHot = false
            controller?.state.hovered = nil
            return []
        }
    }
    override func draggingExited(_ s: NSDraggingInfo?) {
        controller?.state.hovered = nil
        controller?.state.shelfHot = false
    }
    override func prepareForDragOperation(_ s: NSDraggingInfo) -> Bool {
        let p = convert(s.draggingLocation, from: nil)
        return region(p) == .shelf || index(p) != nil
    }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        let p = convert(s.draggingLocation, from: nil)
        let urls = (s.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                    options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? controller?.urls ?? []
        if region(p) == .shelf {
            ShelfStore.shared.add(urls)
            Toast.show("Added \(urls.count) to the shelf")
            controller?.hide()
            return true
        }
        guard let i = index(p) else { return false }
        controller?.run(i, urls: urls)
        return true
    }

    override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil), i = index(p), hub = region(p) == .hub
        // Only real changes, so the wheel isn't redrawn for every pixel.
        if controller?.state.hovered != i { controller?.state.hovered = i }
        if controller?.state.overHub != hub { controller?.state.overHub = hub }
    }
    override func mouseExited(with e: NSEvent) { controller?.state.hovered = nil; controller?.state.overHub = false }
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if let i = index(p) { controller?.run(i, urls: controller?.urls ?? []) }
        else if region(p) == .hub, (controller?.state.names.count ?? 0) > 1 { controller?.cycle() }
        else { controller?.hide() }
    }
}

final class WheelController {
    enum Mode { case drag, click }

    let state = WheelState()
    private var panel: WheelPanel?
    private var dropView: WheelDropView?
    private var teardown: DispatchWorkItem?
    private(set) var urls: [URL] = []
    private var candidates: [Wheel] = []
    private var current = 0
    private var anchor = NSPoint.zero
    private(set) var mode: Mode = .drag
    private var hotKeyIDs: [UInt32] = []
    var isVisible: Bool { panel?.isVisible ?? false }
    var frame: NSRect { panel?.frame ?? .zero }

    /// Closes the wheel when the shelf empties, so its arc never lingers. Subscribed on first show.
    private lazy var emptyObserver: Any = NotificationCenter.default.addObserver(
        forName: .shelfEmptied, object: nil, queue: .main) { [weak self] _ in self?.hide() }

    /// `wheels`: already resolved for `urls`; they are cycled in order.
    func show(wheels: [Wheel], urls: [URL], at point: NSPoint, mode: Mode) {
        guard !wheels.isEmpty else { return }
        MainActor.assumeIsolated { AutoClicker.shared.stop() }      // or it would click the wheel
        _ = emptyObserver
        state.press = { [weak self] in self?.run($0) }
        teardown?.cancel()
        ShelfStore.shared.prune()
        self.urls = urls
        self.candidates = wheels
        self.current = 0
        self.mode = mode
        self.anchor = point
        if !isVisible { state.open = false }
        state.names = wheels.map(\.name)
        state.fileCount = urls.count
        state.dragging = mode == .drag
        apply(wheels[0])
        DispatchQueue.main.async { [state] in state.open = true }      // after the first frame, so the tiles spring out
        registerKeys()
    }

    private func apply(_ wheel: Wheel) {
        state.wheel = wheel
        state.currentIndex = current
        state.hovered = nil
        state.shelfHot = false
        let layout = state.layout
        let size = NSSize(width: layout.radius * 2, height: layout.radius * 2)
        let p = panel ?? makePanel()
        panel = p
        var origin = NSPoint(x: anchor.x - layout.center.x, y: anchor.y - layout.center.y)
        let screen = NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main
        if let f = screen?.visibleFrame {
            origin.x = min(max(origin.x, f.minX), f.maxX - size.width)
            origin.y = min(max(origin.y, f.minY), f.maxY - size.height)
        }
        anchor = NSPoint(x: origin.x + layout.center.x, y: origin.y + layout.center.y)
        p.setFrame(NSRect(origin: origin, size: size), display: true)
        p.contentView?.frame = NSRect(origin: .zero, size: size)
        p.orderFrontRegardless()
    }

    private func makePanel() -> WheelPanel {
        let p = WheelPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.appearance = NSAppearance(named: .darkAqua)
        let drop = WheelDropView(frame: .zero)
        drop.controller = self
        let host = NSHostingView(rootView: WheelRoot(state: state))
        host.autoresizingMask = [.width, .height]
        drop.addSubview(host)
        host.frame = drop.bounds
        p.contentView = drop
        dropView = drop
        return p
    }

    func hide() {
        panel?.orderOut(nil)
        unregisterKeys()
        state.hovered = nil
        state.overHub = false
        state.shelfHot = false
        state.open = false
        // Free the window + SwiftUI hierarchy shortly after use, so idle memory stays low.
        teardown?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isVisible else { return }
            self.panel?.contentView = nil
            self.panel = nil
            self.dropView = nil
        }
        teardown = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    func run(_ index: Int, urls override: [URL]? = nil) {
        let all = state.wheel.allWedges
        guard all.indices.contains(index) else { return }
        let wedge = all[index]
        let files = (override?.isEmpty == false) ? override! : urls
        hide()
        ActionRunner.run(wedge, urls: files)
    }

    /// Switch to the next wheel (tap the trigger again, or Tab).
    func cycle() {
        guard candidates.count > 1 else { return }
        current = (current + 1) % candidates.count
        apply(candidates[current])
        registerKeys()
    }

    // MARK: Keyboard while open (Carbon hot keys: no Accessibility needed)

    /// Jump straight to wheel number `i` (⌘1, ⌘2, …).
    func switchTo(_ i: Int) {
        guard candidates.indices.contains(i), i != current else { return }
        current = i
        apply(candidates[i])
        registerKeys()
    }

    /// While open: ⌘1–9 pick a wheel, ⌥1–9 pick a wedge (the trigger you are holding is added to both),
    /// Tab cycles and Esc closes. Carbon hot keys, so no Accessibility permission.
    private func registerKeys() {
        unregisterKeys()
        let held = state.wheel.trigger
        func with(_ m: Mod) -> [Mod] { held.contains(m) ? held : held + [m] }
        let switchMask = with(.command).carbonMask
        let wedgeMask = with(.option).carbonMask
        let center = HotKeyCenter.shared
        func add(_ code: UInt32, _ mods: UInt32, _ fn: @escaping () -> Void) {
            if let id = center.register(keyCode: code, modifiers: mods, handler: fn) { hotKeyIDs.append(id) }
        }
        let canSwitch = switchMask != wedgeMask      // trigger already holds both ⌘ and ⌥: wedges win
        if canSwitch {
            for i in candidates.indices.prefix(9) { add(KeyCodes.digits[i], switchMask) { [weak self] in self?.switchTo(i) } }
        }
        for i in state.wheel.allWedges.indices.prefix(9) { add(KeyCodes.digits[i], wedgeMask) { [weak self] in self?.run(i) } }
        for mods in Set([held.carbonMask, 0]) {
            add(53, mods) { [weak self] in self?.hide() }       // Esc
            add(48, mods) { [weak self] in self?.cycle() }      // Tab
        }
    }

    private func unregisterKeys() {
        hotKeyIDs.forEach { HotKeyCenter.shared.unregister($0) }
        hotKeyIDs = []
    }
}
