import AppKit
import Vision
import Carbon.HIToolbox

// MARK: - Settings

enum Destination: String { case desktop, clipboard }

var destination: Destination = Destination(rawValue: UserDefaults.standard.string(forKey: "destination") ?? "") ?? .desktop {
    didSet { UserDefaults.standard.set(destination.rawValue, forKey: "destination") }
}

// MARK: - Region selection overlay

final class SelectionView: NSView {
    var start: NSPoint?, current: NSPoint?
    var onDone: ((NSRect?) -> Void)?
    override var acceptsFirstResponder: Bool { true }
    var rect: NSRect? {
        guard let s = start, let c = current else { return nil }
        return NSRect(x: min(s.x, c.x), y: min(s.y, c.y), width: abs(s.x - c.x), height: abs(s.y - c.y))
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill(); bounds.fill()
        if let r = rect {
            NSColor.clear.setFill(); r.fill(using: .copy)
            NSColor.systemBlue.setStroke(); let p = NSBezierPath(rect: r); p.lineWidth = 2; p.stroke()
        }
    }
    override func mouseDown(with e: NSEvent) { start = e.locationInWindow; current = start; needsDisplay = true }
    override func mouseDragged(with e: NSEvent) { current = e.locationInWindow; needsDisplay = true }
    override func mouseUp(with e: NSEvent) {
        guard let r = rect, r.width > 20, r.height > 20, let w = window else { onDone?(nil); return }
        onDone?(w.convertToScreen(r))
    }
    override func keyDown(with e: NSEvent) { if e.keyCode == 53 { onDone?(nil) } }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
}

final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

// MARK: - Capture + stitch

func grab(_ r: NSRect) -> CGImage? {
    let top = NSScreen.screens[0].frame.height - r.maxY
    let path = NSTemporaryDirectory() + "scrollshot-\(UUID().uuidString).png"
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    p.arguments = ["-x", "-t", "png", "-R", "\(Int(r.minX)),\(Int(top)),\(Int(r.width)),\(Int(r.height))", path]
    try? p.run(); p.waitUntilExit()
    defer { try? FileManager.default.removeItem(atPath: path) }
    guard let img = NSImage(contentsOfFile: path),
          let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    return cg
}

/// Vertical shift in pixels between two consecutive frames, via Vision image registration.
func verticalShift(from a: CGImage, to b: CGImage) -> Int? {
    let req = VNTranslationalImageRegistrationRequest(targetedCGImage: b)
    let h = VNImageRequestHandler(cgImage: a)
    guard (try? h.perform([req])) != nil,
          let obs = req.results?.first as? VNImageTranslationAlignmentObservation else { return nil }
    return Int(abs(obs.alignmentTransform.ty).rounded())
}

func scroll(at point: NSPoint, pixels: Int32) {
    let primaryH = NSScreen.screens[0].frame.height
    let pt = CGPoint(x: point.x, y: primaryH - point.y)
    CGWarpMouseCursorPosition(pt)
    CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -pixels, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
}

/// Decodes the first QR code found in the image, or nil if there is none.
func readQR(_ img: CGImage) -> String? {
    let req = VNDetectBarcodesRequest()
    req.symbologies = [.qr]
    let h = VNImageRequestHandler(cgImage: img)
    guard (try? h.perform([req])) != nil else { return nil }
    return req.results?.compactMap { $0.payloadStringValue }.first
}

/// Writes the image as a single-page PDF sized to its on-screen point size.
func savePDF(_ img: CGImage, to url: URL) -> Bool {
    let scale = NSScreen.screens.first?.backingScaleFactor ?? 1
    var box = CGRect(x: 0, y: 0, width: CGFloat(img.width) / scale, height: CGFloat(img.height) / scale)
    guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return false }
    ctx.beginPDFPage(nil)
    ctx.draw(img, in: box)
    ctx.endPDFPage()
    ctx.closePDF()
    return true
}

/// Cropping a CGImage keeps the whole source frame in memory, so each strip is redrawn into its own buffer.
func copyCrop(_ img: CGImage, _ r: CGRect) -> CGImage? {
    guard let c = img.cropping(to: r),
          let ctx = CGContext(data: nil, width: c.width, height: c.height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.draw(c, in: CGRect(x: 0, y: 0, width: c.width, height: c.height))
    return ctx.makeImage()
}

let captureDateFormatter: DateFormatter = {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"; return f
}()

func stitch(_ first: CGImage, strips: [CGImage]) -> CGImage? {
    let w = first.width
    let total = first.height + strips.reduce(0) { $0 + $1.height }
    guard let ctx = CGContext(data: nil, width: w, height: total, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    var y = total - first.height
    ctx.draw(first, in: CGRect(x: 0, y: y, width: w, height: first.height))
    for s in strips { y -= s.height; ctx.draw(s, in: CGRect(x: 0, y: y, width: w, height: s.height)) }
    return ctx.makeImage()
}

// MARK: - App

final class ScrollShot: NSObject {
    static let shared = ScrollShot()
    var overlays: [OverlayWindow] = []
    var capturing = false
    var stopRequested = false
    let stopItem = NSMenuItem(title: "Stop Capture", action: #selector(stop), keyEquivalent: "")
    var qrMode = false
    var stopKey: UInt32?

    func start() {
        stopItem.target = self
        stopItem.isHidden = true
    }

    @objc func stop() { stopRequested = true }

    @objc func beginQR() { qrMode = true; begin() }

    @objc func begin() {
        guard !capturing, overlays.isEmpty else { return }
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(opts) { return }
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess(); return }
        NSApp.activate(ignoringOtherApps: true)
        let isQR = qrMode
        qrMode = false
        for s in NSScreen.screens {
            let w = OverlayWindow(contentRect: s.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.level = .screenSaver; w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false
            let v = SelectionView(frame: NSRect(origin: .zero, size: s.frame.size))
            v.onDone = { [weak self] r in
                self?.closeOverlays()
                guard let r = r else { return }
                if isQR { self?.scanQR(r) } else { self?.run(r) }
            }
            w.contentView = v; w.makeKeyAndOrderFront(nil); w.makeFirstResponder(v)
            overlays.append(w)
        }
    }

    func closeOverlays() { overlays.forEach { $0.orderOut(nil) }; overlays = [] }

    func run(_ region: NSRect) {
        capturing = true; stopRequested = false; stopItem.isHidden = false
        MainActor.assumeIsolated { StatusMenu.shared.captureTitle = "Capturing…" }
        // The stop shortcut (Return by default) is only grabbed globally while a capture runs.
        if let c = MainActor.assumeIsolated({ Shortcut.stop.combo }) {
            stopKey = HotKeyCenter.shared.register(keyCode: c.code, modifiers: c.mods) { [weak self] in self?.stop() }
        }
        DispatchQueue.global().async {
            Thread.sleep(forTimeInterval: 0.3)
            guard let first = grab(region) else { return self.finish(nil) }
            var prev = first
            var strips: [CGImage] = []
            let step = Int32(max(100, region.height * 0.6))
            for _ in 0..<120 {
                if self.stopRequested { break }
                scroll(at: NSPoint(x: region.midX, y: region.midY), pixels: step)
                Thread.sleep(forTimeInterval: 0.45)
                guard let next = grab(region), next.width == prev.width, next.height == prev.height else { break }
                guard let d = verticalShift(from: prev, to: next), d >= 3, d < next.height else { break }
                if let strip = copyCrop(next, CGRect(x: 0, y: next.height - d, width: next.width, height: d)) {
                    strips.append(strip)
                }
                prev = next
            }
            self.finish(stitch(first, strips: strips))
        }
    }

    func scanQR(_ region: NSRect) {
        DispatchQueue.global().async {
            Thread.sleep(forTimeInterval: 0.3)
            let text = grab(region).flatMap(readQR)
            DispatchQueue.main.async {
                guard let text = text else {
                    NSSound(named: "Basso")?.play()
                    return
                }
                // Copy the decoded text so it is always available, even if it is not a link
                let pb = NSPasteboard.general; pb.clearContents(); pb.setString(text, forType: .string)
                if let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
                    NSWorkspace.shared.open(url)
                }
                NSSound(named: "Pop")?.play()
            }
        }
    }

    func finish(_ img: CGImage?) {
        DispatchQueue.main.async {
            self.capturing = false; self.stopItem.isHidden = true; MainActor.assumeIsolated { StatusMenu.shared.captureTitle = "" }
            if let id = self.stopKey { HotKeyCenter.shared.unregister(id); self.stopKey = nil }
            guard let img = img else { return }
            let rep = NSBitmapImageRep(cgImage: img)
            switch destination {
            case .clipboard:
                let pb = NSPasteboard.general; pb.clearContents()
                if let data = rep.representation(using: .png, properties: [:]) { pb.setData(data, forType: .png) }
            case .desktop:
                let url = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("Scrolling Capture \(captureDateFormatter.string(from: Date())).pdf")
                _ = savePDF(img, to: url)
            }
            NSSound(named: "Pop")?.play()
        }
    }
}
