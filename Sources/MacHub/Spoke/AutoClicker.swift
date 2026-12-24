import AppKit
import ApplicationServices

/// Left-clicks at one spot a set number of times, after a countdown. Esc, a moved pointer or opening the wheel stops it.
@MainActor
final class AutoClicker {
    static let shared = AutoClicker()

    /// Speed and count from the wedge's text fields. Anything that isn't a finite number gets the default.
    static func settings(_ params: [String: String]) -> (speed: Double, count: Int) {
        let speed = Double(params["speed"] ?? "") ?? .nan
        let count = Double(params["count"] ?? "") ?? .nan
        return (speed.isFinite ? min(max(speed, 0.1), 50) : 10,
                count.isFinite ? Int(min(max(count, 1), 100_000)) : 100)
    }

    nonisolated static func postClick(_ p: CGPoint) {
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?
                .post(tap: .cghidEventTap)
        }
    }

    private(set) var isRunning = false
    private var timer: Timer?
    private var escID: UInt32?
    private var anchor = CGPoint.zero
    private var clicks = 0
    private var total = 0
    private var wait = 0
    private var interval: TimeInterval = 0.1
    private var due = Date.distantPast

    private let click: (CGPoint) -> Void
    private let pointer: () -> CGPoint
    private let trusted: () -> Bool
    private let prompt: () -> Void
    private let countdown: Int
    private let tick: TimeInterval
    private let say: (String, Bool) -> Void
    private let registerEsc: (@escaping () -> Void) -> UInt32?
    private let unregisterEsc: (UInt32) -> Void

    // The defaults are the real thing. The parameters exist so the tests can use fakes.
    init(click: @escaping (CGPoint) -> Void = AutoClicker.postClick,
         pointer: @escaping () -> CGPoint = { CGEvent(source: nil)?.location ?? .zero },
         trusted: @escaping () -> Bool = { AXIsProcessTrusted() },
         prompt: @escaping () -> Void = { MainActor.assumeIsolated { QuillController.requestAccessibility() } },
         countdown: Int = 3, tick: TimeInterval = 1,
         say: @escaping (String, Bool) -> Void = { Toast.show($0, ok: $1) },
         registerEsc: @escaping (@escaping () -> Void) -> UInt32? = { HotKeyCenter.shared.register(keyCode: 53, modifiers: 0, handler: $0) },
         unregisterEsc: @escaping (UInt32) -> Void = { HotKeyCenter.shared.unregister($0) }) {
        self.click = click; self.pointer = pointer; self.trusted = trusted; self.prompt = prompt
        self.countdown = countdown; self.tick = tick; self.say = say
        self.registerEsc = registerEsc; self.unregisterEsc = unregisterEsc
    }

    func toggle(params: [String: String]) {
        if isRunning { stop(); return }
        let s = Self.settings(params)
        start(speed: s.speed, count: s.count)
    }

    private func start(speed: Double, count: Int) {
        guard trusted() else {
            prompt()
            say("Mac Hub needs Accessibility to click", false)
            return
        }
        isRunning = true
        total = count
        clicks = 0
        interval = 1 / speed
        wait = countdown
        escID = registerEsc { [weak self] in self?.stop() }
        say("Auto clicker starts in \(wait) · Esc stops it", true)
        schedule(tick) { [weak self] in self?.countdownStep() }
    }

    private func countdownStep() {
        wait -= 1
        if wait > 0 { say("Auto clicker starts in \(wait) · Esc stops it", true); return }
        anchor = pointer()
        // Looks at the pointer at least ten times a second, so slow clicking also stops at once.
        let every = min(interval, 0.1)
        due = Date().addingTimeInterval(interval - every / 2)
        schedule(every) { [weak self] in self?.clickStep() }
    }

    private func clickStep() {
        let p = pointer()
        if hypot(p.x - anchor.x, p.y - anchor.y) > 8 { stop(); return }
        guard Date() >= due else { return }
        due = max(due + interval, Date())      // no burst to catch up after a stall
        click(anchor)
        clicks += 1
        if clicks >= total { stop(done: true) }
    }

    func stop(done: Bool = false) {
        guard isRunning else { return }
        isRunning = false
        timer?.invalidate()
        timer = nil
        if let id = escID { unregisterEsc(id) }
        escID = nil
        say("Auto clicker \(done ? "done" : "stopped") · \(clicks) click\(clicks == 1 ? "" : "s")", true)
    }

    /// One repeating timer on the main run loop, in common mode so it keeps going while menus are open.
    private func schedule(_ every: TimeInterval, _ step: @escaping () -> Void) {
        timer?.invalidate()
        let t = Timer(timeInterval: every, repeats: true) { _ in MainActor.assumeIsolated { step() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
}
