import AppKit

/// Notices when modifier keys, such as ⌘⇧, are pressed and let go with nothing else in between. Only sees what it is told, so a test can play the keyboard.
struct KeyTap {
    static let modifiers: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
    /// Held longer than this, the keys were for something else.
    static let longest = 0.7

    private var last: NSEvent.ModifierFlags = []
    private var most: NSEvent.ModifierFlags = []
    private var clean = false
    private var began = 0.0
    private var others: UInt32 = 0

    /// `flags` is what is held now. `others` counts the ordinary keys, clicks and scrolls so far: it may not change while the keys are down.
    /// Gives the keys once all of them have been let go.
    mutating func changed(to flags: NSEvent.ModifierFlags, at time: Double, others now: UInt32) -> NSEvent.ModifierFlags? {
        let held = flags.intersection(Self.modifiers)
        defer { last = held }
        if last.isEmpty {
            (most, clean, began, others) = (held, true, time, now)
        } else if !held.subtracting(last).isEmpty {
            if last != most { clean = false }      // one was let go and another pressed: that is typing, not a tap
            most.formUnion(held)
        }
        guard held.isEmpty, !last.isEmpty, clean, now == others, time - began <= Self.longest else { return nil }
        return most
    }
}

/// Opens the wheels with modifier keys alone. macOS only shows an app the keyboard once it is allowed under Accessibility, so without that nothing happens.
@MainActor final class KeysAlone {
    static let shared = KeysAlone()
    private var monitors: [Any] = []
    private var tap = KeyTap()
    private var trust: NSObjectProtocol?

    /// Listens only while there is a combination to listen for.
    func update() {
        let wanted = ConfigStore.shared.enabled && !(ConfigStore.shared.config.keysAlone ?? []).filter { $0.count > 1 }.isEmpty
        guard wanted == monitors.isEmpty else { return }
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        guard wanted else { return }
        listen()
        // Allowed or not is settled when a monitor is made, so a new one is needed after the user changes it.
        trust = trust ?? DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.accessibility.api"), object: nil, queue: .main) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { if !KeysAlone.shared.monitors.isEmpty { KeysAlone.shared.listen() } } }
        }
    }

    private func listen() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        tap = KeyTap()
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { event in MainActor.assumeIsolated { KeysAlone.shared.changed(event) } },
            NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in MainActor.assumeIsolated { KeysAlone.shared.changed(event) }; return event },
        ].compactMap { $0 }
    }

    private func changed(_ event: NSEvent) {
        guard let keys = tap.changed(to: event.modifierFlags, at: event.timestamp, others: Self.otherInput()) else { return }
        // Nothing while a shortcut is being recorded.
        guard !HotKeyCenter.shared.paused, NSEvent.pressedMouseButtons == 0 else { return }
        guard (ConfigStore.shared.config.keysAlone ?? []).contains(where: { $0.count > 1 && $0.flags == keys }) else { return }
        AppDelegate.shared?.showFromHotKey()
    }

    /// Every key, click and scroll since the Mac was started, also ones that macOS keeps for itself, such as the 4 of ⌘⇧4.
    private static func otherInput() -> UInt32 {
        [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel].reduce(0) {
            $0 &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: $1)
        }
    }
}
