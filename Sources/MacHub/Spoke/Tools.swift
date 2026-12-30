import AppKit
import AVFoundation
import IOKit.pwr_mgt

/// Built-in mini tools (wedge type "builtin"). Each one works with no files selected.
/// Nothing here runs in the background unless the user started it (timer, keep awake, mirror).
enum Tools {
    private static var awakeID: UInt32 = 0
    private(set) static var awakeOn = false
    /// Running timers by length in minutes, so a Pomodoro and a 5-minute timer can run side by side.
    private static var timers: [Double: Timer] = [:]
    static var hasTimer: Bool { !timers.isEmpty }
    private static var sampler: NSColorSampler?
    private static var calculator: CalculatorPanel?
    private static var mirror: MirrorPanel?

    static func run(_ name: String, params: [String: String]) {
        switch name {
        case "timer": startTimer(minutes: Double(params["minutes"] ?? "") ?? 5)
        case "colorPicker": pickColor()
        case "calculator": showCalculator()
        case "caffeine": toggleKeepAwake()
        case "mirror": toggleMirror()
        case "screenshot":
            process("/usr/sbin/screencapture", ["-i", "-c"], success: "Screenshot copied", failure: nil)
        case "plainClipboard":
            let pb = NSPasteboard.general
            guard let text = pb.string(forType: .string) else { Toast.show("No text on the clipboard", ok: false); return }
            pb.clearContents()
            pb.setString(text, forType: .string)
            Toast.show("Clipboard is plain text now")
        case "emoji":
            NSApp.activate(ignoringOtherApps: true)
            NSApp.orderFrontCharacterPalette(nil)
        case "copyIP": copyIP()
        case "darkMode":
            osascript("tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode",
                      success: "Appearance switched")
        case "sleepDisplay": process("/usr/bin/pmset", ["displaysleepnow"], success: nil, failure: "Couldn't sleep the display")
        case "screenSaver": process("/usr/bin/open", ["-a", "ScreenSaverEngine"], success: nil, failure: "No screen saver")
        case "missionControl": process("/usr/bin/open", ["-a", "Mission Control"], success: nil, failure: "Couldn't open Mission Control")
        case "emptyTrash": osascript("tell application \"Finder\" to empty trash", success: "Trash emptied")
        case "ejectDisks":
            osascript("tell application \"Finder\" to eject (every disk whose ejectable is true)", success: "Disks ejected")
        case "toggleShelf": ShelfController.shared.toggle()
        case "reopenShelf": ShelfStore.shared.reopenLast()
        case "shelfFromClipboard": shelfFromClipboard()
        case "cleanLinks": MainActor.assumeIsolated { ClipboardActions.cleanLinks() }
        case "pasteClean": MainActor.assumeIsolated { ClipboardActions.paste() }
        case "pasteOneLine": MainActor.assumeIsolated { ClipboardActions.paste(oneLine: true) }
        case "screenText": MainActor.assumeIsolated { ScrollShot.shared.begin(.text) }
        case "autoClicker": MainActor.assumeIsolated { AutoClicker.shared.toggle(params: params) }
        case "backgroundEditor": MainActor.assumeIsolated { BackgroundEditor.shared.show() }
        case "fileDesk": MainActor.assumeIsolated { FileDesk.shared.show() }
        default: Toast.show("Unknown tool “\(name)”", ok: false)
        }
    }

    // MARK: Timer

    private static func startTimer(minutes: Double) {
        let label = minutes == minutes.rounded() ? "\(Int(minutes)) min" : String(format: "%.1f min", minutes)
        let on = toggleTimer(minutes: minutes) {
            NSSound(named: "Glass")?.play()
            Toast.show("Timer done · \(label)")
        }
        Toast.show(on ? "Timer set · \(label). Run it again to cancel" : "Timer cancelled · \(label)")
    }

    /// Starts a timer, or cancels the running one of the same length. Returns whether it runs now.
    static func toggleTimer(minutes: Double, done: @escaping () -> Void) -> Bool {
        if let running = timers.removeValue(forKey: minutes) { running.invalidate(); return false }
        timers[minutes] = Timer.scheduledTimer(withTimeInterval: minutes * 60, repeats: false) { _ in
            timers[minutes] = nil
            done()
        }
        return true
    }

    // MARK: Colour picker

    private static func pickColor() {
        let s = NSColorSampler()
        sampler = s
        s.show { color in
            sampler = nil
            guard let c = color?.usingColorSpace(.sRGB) else { return }
            let hex = String(format: "#%02X%02X%02X", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)),
                             Int(round(c.blueComponent * 255)))
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(hex, forType: .string)
            Toast.show("Copied \(hex)")
        }
    }

    // MARK: Keep awake

    private static func toggleKeepAwake() {
        if awakeOn {
            IOPMAssertionRelease(awakeID)
            awakeOn = false
            Toast.show("Keep awake off")
            return
        }
        let r = IOPMAssertionCreateWithName("PreventUserIdleDisplaySleep" as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                            "Mac Hub keep awake" as CFString, &awakeID)
        awakeOn = r == kIOReturnSuccess
        Toast.show(awakeOn ? "Keep awake on. Run it again to turn off" : "Couldn't keep the Mac awake", ok: awakeOn)
    }

    // MARK: Calculator and mirror

    private static func showCalculator() {
        if let c = calculator { c.close(); calculator = nil; return }
        let c = CalculatorPanel()
        c.onClose = { calculator = nil }
        calculator = c
        c.present()
    }

    private static func toggleMirror() {
        if let m = mirror { m.close(); mirror = nil; return }
        AVCaptureDevice.requestAccess(for: .video) { granted in
            DispatchQueue.main.async {
                guard granted else { Toast.show("Camera access is off for Mac Hub", ok: false); return }
                guard let m = MirrorPanel.make() else { Toast.show("No camera found", ok: false); return }
                m.onClose = { mirror = nil }
                mirror = m
                m.present()
            }
        }
    }

    // MARK: Clipboard and shelf

    private static func shelfFromClipboard() {
        let urls = (NSPasteboard.general.readObjects(forClasses: [NSURL.self],
                                                     options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !urls.isEmpty else { Toast.show("No files on the clipboard", ok: false); return }
        ShelfStore.shared.add(urls)
    }

    // MARK: Process helpers

    private static func copyIP() {
        Task.detached {
            let address = await OwnThread.run { () -> String in
                for iface in ["en0", "en1", "en2"] {
                    let out = Tools.capture("/usr/sbin/ipconfig", ["getifaddr", iface])
                    if !out.isEmpty { return out }
                }
                return ""
            }
            await MainActor.run {
                guard !address.isEmpty else { Toast.show("No network address", ok: false); return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(address, forType: .string)
                Toast.show("Copied \(address)")
            }
        }
    }

    static func capture(_ path: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func process(_ path: String, _ args: [String], success: String?, failure: String?) {
        Task.detached {
            let succeeded = await OwnThread.run { () -> Bool in
                let p = Process()
                p.executableURL = URL(fileURLWithPath: path)
                p.arguments = args
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { return false }
                p.waitUntilExit()
                return p.terminationStatus == 0
            }
            await MainActor.run {
                if succeeded, let success { Toast.show(success) }
                if !succeeded, let failure { Toast.show(failure, ok: false) }
            }
        }
    }

    static func osascript(_ script: String, success: String) {
        process("/usr/bin/osascript", ["-e", script], success: success, failure: "Couldn't run it (allow Automation for Mac Hub)")
    }
}

// MARK: - Calculator

/// A small floating field: type a sum, see the answer, Return copies it. Esc closes.
final class CalculatorPanel: NSPanel, NSTextFieldDelegate {
    var onClose: (() -> Void)?
    private let field = NSTextField()
    private let result = NSTextField(labelWithString: "")

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 300, height: 86),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let effect = GlassView(frame: NSRect(x: 0, y: 0, width: 300, height: 86), radius: 16)
        field.frame = NSRect(x: 16, y: 40, width: 268, height: 30)
        field.font = .monospacedSystemFont(ofSize: 18, weight: .regular)
        field.placeholderString = "2 + 2 * 3"
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        result.frame = NSRect(x: 16, y: 12, width: 268, height: 22)
        result.font = .monospacedSystemFont(ofSize: 15, weight: .semibold)
        result.textColor = .secondaryLabelColor
        result.stringValue = "Return copies the answer"
        effect.addSubview(field)
        effect.addSubview(result)
        contentView = effect
    }

    override var canBecomeKey: Bool { true }

    func present() {
        if let s = NSScreen.main {
            setFrameOrigin(NSPoint(x: s.frame.midX - 150, y: s.frame.midY + 120))
        }
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        makeFirstResponder(field)
    }

    override func close() {
        super.close()
        onClose?()
    }

    func controlTextDidChange(_ obj: Notification) {
        if let v = Calc.evaluate(field.stringValue) {
            result.stringValue = "= " + Calc.format(v)
        } else {
            result.stringValue = field.stringValue.isEmpty ? "Return copies the answer" : "…"
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            if let v = Calc.evaluate(field.stringValue) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(Calc.format(v), forType: .string)
                Toast.show("Copied \(Calc.format(v))")
                close()
            }
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) { close(); return true }
        return false
    }
}

/// Small arithmetic parser: + - * / ^ % ( ), unary minus, sqrt(), pi, e. No NSExpression (it throws on bad input).
enum Calc {
    static func format(_ v: Double) -> String {
        if v == v.rounded(), abs(v) < 1e15 { return String(Int64(v)) }
        return String(format: "%.10g", v)
    }

    static func evaluate(_ text: String) -> Double? {
        var p = Parser(chars: Array(text.lowercased().filter { !$0.isWhitespace }))
        guard !p.chars.isEmpty, let v = p.expression(), p.i == p.chars.count, v.isFinite else { return nil }
        return v
    }

    private struct Parser {
        let chars: [Character]
        var i = 0

        mutating func expression() -> Double? {
            guard var v = term() else { return nil }
            while i < chars.count, chars[i] == "+" || chars[i] == "-" {
                let op = chars[i]; i += 1
                guard let r = term() else { return nil }
                v = op == "+" ? v + r : v - r
            }
            return v
        }

        mutating func term() -> Double? {
            guard var v = power() else { return nil }
            while i < chars.count, chars[i] == "*" || chars[i] == "/" || chars[i] == "%" || chars[i] == "x" {
                let op = chars[i]; i += 1
                guard let r = power() else { return nil }
                switch op {
                case "/": guard r != 0 else { return nil }; v /= r
                case "%": guard r != 0 else { return nil }; v = v.truncatingRemainder(dividingBy: r)
                default: v *= r
                }
            }
            return v
        }

        mutating func power() -> Double? {
            guard let base = unary() else { return nil }
            if i < chars.count, chars[i] == "^" {
                i += 1
                guard let exp = power() else { return nil }
                return pow(base, exp)
            }
            return base
        }

        mutating func unary() -> Double? {
            if i < chars.count, chars[i] == "-" { i += 1; return unary().map { -$0 } }
            if i < chars.count, chars[i] == "+" { i += 1; return unary() }
            return atom()
        }

        mutating func atom() -> Double? {
            guard i < chars.count else { return nil }
            if chars[i] == "(" {
                i += 1
                guard let v = expression(), i < chars.count, chars[i] == ")" else { return nil }
                i += 1
                return v
            }
            if chars[i].isLetter {
                var name = ""
                while i < chars.count, chars[i].isLetter { name.append(chars[i]); i += 1 }
                if name == "pi" { return .pi }
                if name == "e" { return M_E }
                if name == "sqrt", i < chars.count, chars[i] == "(" {
                    i += 1
                    guard let v = expression(), i < chars.count, chars[i] == ")", v >= 0 else { return nil }
                    i += 1
                    return v.squareRoot()
                }
                return nil
            }
            var s = ""
            while i < chars.count, chars[i].isNumber || chars[i] == "." { s.append(chars[i]); i += 1 }
            return Double(s)
        }
    }
}

// MARK: - Mirror

/// A floating camera preview, mirrored like a real mirror. Click it to close.
final class MirrorPanel: NSPanel {
    var onClose: (() -> Void)?
    private let session = AVCaptureSession()

    static func make() -> MirrorPanel? {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else { return nil }
        let panel = MirrorPanel()
        guard panel.session.canAddInput(input) else { return nil }
        panel.session.addInput(input)
        return panel
    }

    private init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 360, height: 270),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = MirrorView(frame: NSRect(x: 0, y: 0, width: 360, height: 270))
        view.wantsLayer = true
        view.layer?.cornerRadius = 18
        view.layer?.masksToBounds = true
        view.layer?.borderWidth = 0.75
        view.layer?.borderColor = NSColor(white: 1, alpha: 0.16).cgColor
        view.onClick = { [weak self] in self?.close() }
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        preview.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        if preview.connection?.isVideoMirroringSupported == true {
            preview.connection?.automaticallyAdjustsVideoMirroring = false
            preview.connection?.isVideoMirrored = true
        }
        view.layer?.addSublayer(preview)
        contentView = view
    }

    func present() {
        if let s = NSScreen.main {
            setFrameOrigin(NSPoint(x: s.visibleFrame.maxX - 380, y: s.visibleFrame.maxY - 290))
        }
        orderFrontRegardless()
        DispatchQueue.global(qos: .userInitiated).async { [session] in session.startRunning() }
    }

    override func close() {
        session.stopRunning()
        super.close()
        onClose?()
    }
}

private final class MirrorView: NSView {
    var onClick: (() -> Void)?
    override func mouseDown(with event: NSEvent) { onClick?() }
}
