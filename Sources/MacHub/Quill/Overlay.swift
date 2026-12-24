import AppKit
import MacHubCore

/// The floating UI while dictating, styled like BetterWispr: a dark capsule with ✕ and ✓ around a waveform and, above it, a bubble with the text.
@MainActor
final class Overlay {
    enum Controls { case none, cancel, both }

    static let shared = Overlay()
    var onCancel: (() -> Void)?
    var onComplete: (() -> Void)?
    var levels = VoiceLevels() { didSet { wave.levels = levels } }

    private let capsulePanel = Overlay.makePanel(interactive: true)
    private let bubblePanel = Overlay.makePanel(interactive: false)
    private let wave = WaveView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private let cancelButton = NSButton()
    private let doneButton = NSButton()
    private let capsule = NSStackView()
    private let bubble = NSVisualEffectView()
    private let capsuleBackground = NSVisualEffectView()
    private var hideTask: Task<Void, Never>?

    private static let ink = NSColor(calibratedWhite: 0.07, alpha: 0.96)

    private static func makePanel(interactive: Bool) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 40),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = !interactive
        return panel
    }

    private init() {
        Self.vibrancy(capsuleBackground, radius: 20)
        capsule.orientation = .horizontal
        capsule.spacing = 10
        capsule.alignment = .centerY
        capsule.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        wave.translatesAutoresizingMaskIntoConstraints = false
        wave.widthAnchor.constraint(equalToConstant: 84).isActive = true
        wave.heightAnchor.constraint(equalToConstant: 24).isActive = true
        configure(cancelButton, symbol: "xmark", tint: NSColor(calibratedWhite: 0.85, alpha: 1), fill: NSColor(calibratedWhite: 0.22, alpha: 1), action: #selector(cancelTapped))
        configure(doneButton, symbol: "checkmark", tint: Self.ink, fill: .white, action: #selector(doneTapped))
        capsule.setViews([cancelButton, wave, doneButton], in: .leading)
        capsule.translatesAutoresizingMaskIntoConstraints = false
        capsuleBackground.addSubview(capsule)
        NSLayoutConstraint.activate([capsule.leadingAnchor.constraint(equalTo: capsuleBackground.leadingAnchor), capsule.trailingAnchor.constraint(equalTo: capsuleBackground.trailingAnchor),
                                     capsule.topAnchor.constraint(equalTo: capsuleBackground.topAnchor), capsule.bottomAnchor.constraint(equalTo: capsuleBackground.bottomAnchor)])
        capsulePanel.contentView = capsuleBackground

        Self.vibrancy(bubble, radius: 16)
        label.textColor = .white
        label.font = .systemFont(ofSize: 16)
        label.alignment = .center
        label.maximumNumberOfLines = 3
        label.preferredMaxLayoutWidth = 480
        label.translatesAutoresizingMaskIntoConstraints = false
        bubble.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 22), label.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -22),
            label.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 12), label.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -12),
        ])
        capsuleBackground.translatesAutoresizingMaskIntoConstraints = true
        bubble.translatesAutoresizingMaskIntoConstraints = true
        bubblePanel.contentView = bubble
    }

    private func configure(_ button: NSButton, symbol: String, tint: NSColor, fill: NSColor, action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: symbol)?.withSymbolConfiguration(.init(pointSize: 12, weight: .bold))
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.contentTintColor = tint
        button.wantsLayer = true
        button.layer?.backgroundColor = fill.cgColor
        button.layer?.cornerRadius = 14
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 28).isActive = true
        button.heightAnchor.constraint(equalToConstant: 28).isActive = true
    }

    @objc private func cancelTapped() { onCancel?() }
    @objc private func doneTapped() { onComplete?() }

    private static func vibrancy(_ view: NSVisualEffectView, radius: CGFloat) {
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        view.wantsLayer = true
        view.layer?.cornerRadius = radius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        view.layer?.borderWidth = 0.5
        view.layer?.borderColor = NSColor(white: 1, alpha: 0.14).cgColor
    }

    private static func style(_ view: NSView, radius: CGFloat) {
        view.wantsLayer = true
        view.layer?.backgroundColor = ink.cgColor
        view.layer?.cornerRadius = radius
        view.layer?.borderWidth = 1
        view.layer?.borderColor = NSColor(calibratedWhite: 0.22, alpha: 1).cgColor
    }

    /// `text` appears in the bubble above the capsule; nil hides the bubble. `live` animates the waveform.
    func show(text: String? = nil, live: Bool = false, controls: Controls = .none, hideAfter seconds: Double? = nil, force: Bool = false) {
        hideTask?.cancel()
        let prefs = Prefs.shared
        guard prefs.overlayEnabled || force else { hide(); return }
        let text = prefs.overlayBubble || force ? text : nil
        let controls = prefs.overlayButtons || force ? controls : .none
        cancelButton.isHidden = controls == .none
        doneButton.isHidden = controls != .both
        wave.live = live
        capsule.layoutSubtreeIfNeeded()
        capsulePanel.setContentSize(capsule.fittingSize)
        capsuleBackground.layoutSubtreeIfNeeded()

        label.stringValue = text ?? ""
        bubble.layoutSubtreeIfNeeded()
        let bubbleSize = NSSize(width: label.fittingSize.width + 44, height: label.fittingSize.height + 24)
        bubblePanel.setContentSize(bubbleSize)

        let pointer = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }) ?? NSScreen.main {
            let frame = screen.visibleFrame
            let size = capsulePanel.frame.size
            let position = prefs.overlayPosition
            let margin: CGFloat = 12
            let x: CGFloat = position.hasSuffix("Left") ? frame.minX + margin
                : position.hasSuffix("Right") ? frame.maxX - size.width - margin : frame.midX - size.width / 2
            let top = position.hasPrefix("top")
            let y = top ? frame.maxY - size.height - margin : frame.minY + 10
            capsulePanel.setFrameOrigin(NSPoint(x: x, y: y))
            // The bubble sits on the side of the capsule that faces the middle of the screen.
            let bubbleX = min(max(x + size.width / 2 - bubbleSize.width / 2, frame.minX + margin), frame.maxX - bubbleSize.width - margin)
            bubblePanel.setFrameOrigin(NSPoint(x: bubbleX, y: top ? y - bubbleSize.height - 10 : y + size.height + 10))
        }
        let wasVisible = capsulePanel.isVisible
        // Re-assert Space/level every time: after Space or display changes the panels can end up on another desktop.
        for panel in [capsulePanel, bubblePanel] {
            panel.alphaValue = 1
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        }
        capsulePanel.orderOut(nil)
        capsulePanel.orderFrontRegardless()
        if text == nil { bubblePanel.orderOut(nil) } else { bubblePanel.orderOut(nil); bubblePanel.orderFrontRegardless() }
        if !wasVisible {   // soft fade-in instead of popping
            for panel in [capsulePanel, bubblePanel] { panel.alphaValue = 0 }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                capsulePanel.animator().alphaValue = 1
                bubblePanel.animator().alphaValue = 1
            }
        }
        if let seconds {
            hideTask = Task {
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled else { return }
                hide()
            }
        }
    }

    func hide() {
        hideTask?.cancel()
        wave.live = false
        capsulePanel.orderOut(nil)
        bubblePanel.orderOut(nil)
    }
}

private final class WaveView: NSView {
    var levels = VoiceLevels()
    var live = false { didSet { live ? start() : stop() } }
    private var timer: Timer?
    private var history = [CGFloat](repeating: 0, count: 13)
    private let envelope: [CGFloat] = [0.25, 0.4, 0.6, 0.8, 0.95, 1, 1, 1, 0.95, 0.8, 0.6, 0.4, 0.25]

    private func start() {
        stop()
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.history.removeFirst()
                self.history.append(CGFloat(self.levels.value(at: Date())))
                self.needsDisplay = true
            }
        }
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        history = [CGFloat](repeating: 0, count: history.count)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let width: CGFloat = 4
        let gap = (bounds.width - width * CGFloat(history.count)) / CGFloat(history.count - 1)
        for (index, level) in history.enumerated() {
            let height = max(4, bounds.height * min(1, level * 1.4) * envelope[index])
            let rect = NSRect(x: CGFloat(index) * (width + gap), y: (bounds.height - height) / 2, width: width, height: height)
            NSColor(calibratedWhite: height > 6 ? 0.62 : 0.5, alpha: 1).setFill()
            NSBezierPath(roundedRect: rect, xRadius: width / 2, yRadius: width / 2).fill()
        }
    }
}
