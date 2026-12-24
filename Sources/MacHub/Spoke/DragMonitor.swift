import AppKit

/// Detects a file drag WITHOUT Accessibility permission: global *mouse* monitors need none,
/// the drag pasteboard's changeCount reveals a drag session, and modifier keys are polled
/// via `NSEvent.modifierFlags`. The 30 Hz poll only runs while a file drag is in flight,
/// so the app is fully idle otherwise.
final class DragMonitor {
    private let wheel: WheelController
    private let dragPB = NSPasteboard(name: .drag)
    private var downCount = 0
    private var mouseIsDown = false
    private var dragging = false
    private var urls: [URL] = []
    private var timer: Timer?
    private var monitor: Any?
    private var openFlags: NSEvent.ModifierFlags?
    private var wasHeld = false
    private var edgeTicks = 0

    init(wheel: WheelController) { self.wheel = wheel }

    func start() {
        guard monitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        monitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] in self?.handle($0) }
    }

    func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        endDrag()
    }

    private func endDrag() {
        timer?.invalidate()
        timer = nil
        dragging = false
        openFlags = nil
        edgeTicks = 0
    }

    private func handle(_ e: NSEvent) {
        switch e.type {
        case .leftMouseDown:
            mouseIsDown = true
            dragging = false
            downCount = dragPB.changeCount
            if wheel.isVisible, wheel.mode == .click, !wheel.frame.contains(NSEvent.mouseLocation) { wheel.hide() }
        case .leftMouseDragged:
            guard mouseIsDown, !dragging, ConfigStore.shared.enabled, dragPB.changeCount != downCount else { return }
            let found = (dragPB.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
            guard !found.isEmpty else { return }
            urls = found
            dragging = true
            openFlags = nil
            ConfigStore.shared.reloadIfChanged()
            timer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in self?.tick() }
            tick()
        case .leftMouseUp:
            mouseIsDown = false
            let was = dragging
            endDrag()
            if was {
                // A drop on the wheel hides it itself; otherwise dismiss on release-outside.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    if let w = self?.wheel, w.isVisible, w.mode == .drag { w.hide() }
                    ShelfController.shared.dragFinished()
                }
            }
        default: break
        }
    }

    /// Dropshelf-style: hold a dragged file at the active screen edge for a moment and the shelf slides in there.
    private func checkEdge() {
        let shelf = ShelfStore.shared
        guard shelf.edgeEnabled, !ShelfController.shared.isVisible, !wheel.isVisible else { edgeTicks = 0; return }
        let p = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.insetBy(dx: -2, dy: -2).contains(p) }) else { edgeTicks = 0; return }
        let f = screen.frame
        let t: CGFloat = 3
        let probe: NSPoint
        let atEdge: Bool
        switch shelf.edge {
        case .right: atEdge = p.x >= f.maxX - t; probe = NSPoint(x: f.maxX + 2, y: p.y)
        case .left: atEdge = p.x <= f.minX + t; probe = NSPoint(x: f.minX - 2, y: p.y)
        case .top: atEdge = p.y >= f.maxY - t; probe = NSPoint(x: p.x, y: f.maxY + 2)
        case .bottom: atEdge = p.y <= f.minY + t; probe = NSPoint(x: p.x, y: f.minY - 2)
        }
        // An edge shared with another display is not an edge.
        guard atEdge, !NSScreen.screens.contains(where: { $0 !== screen && $0.frame.contains(probe) }) else { edgeTicks = 0; return }
        edgeTicks += 1
        if edgeTicks >= 4 {
            edgeTicks = 0
            ShelfController.shared.showAtEdge(shelf.edge, screen: screen, pointer: p)
        }
    }

    private func tick() {
        // A drop onto our own window swallows the global mouse-up, so also watch the button directly.
        if NSEvent.pressedMouseButtons & 1 == 0 {
            mouseIsDown = false
            endDrag()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                if let w = self?.wheel, w.isVisible, w.mode == .drag { w.hide() }
                ShelfController.shared.dragFinished()
            }
            return
        }
        checkEdge()
        let flags = NSEvent.modifierFlags.intersection([.control, .option, .shift, .command])
        if wheel.isVisible, let open = openFlags {
            if flags == open {
                if !wasHeld { wheel.cycle() }       // trigger tapped again → next wheel
                wasHeld = true
                return
            }
            if flags.isEmpty { wasHeld = false; return }
        }
        guard !flags.isEmpty else { return }
        let matches = ConfigStore.shared.candidates(flags: flags, urls: urls)
        guard !matches.isEmpty else { return }
        wheel.show(wheels: matches, urls: urls, at: NSEvent.mouseLocation, mode: .drag)
        openFlags = flags
        wasHeld = true
    }
}
