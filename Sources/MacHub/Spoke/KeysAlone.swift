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

    /// `flags` is what is held since `time`. `other` is when an ordinary key, a button or the wheel of the mouse was last used: that must have been before.
    /// Gives the keys once all of them have been let go.
    mutating func changed(to flags: NSEvent.ModifierFlags, at time: Double, other: Double) -> NSEvent.ModifierFlags? {
        let held = flags.intersection(Self.modifiers)
        defer { last = held }
        if last.isEmpty {
            (most, clean, began) = (held, true, time)
        } else if !held.subtracting(last).isEmpty {
            if last != most { clean = false }      // one was let go and another pressed: that is typing, not a tap
            most.formUnion(held)
        }
        guard held.isEmpty, !last.isEmpty, clean, other < began, time - began <= Self.longest else { return nil }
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
        guard let keys = tap.changed(to: event.modifierFlags, at: event.timestamp, other: Self.otherInput()) else { return }
        // Nothing while a shortcut is being recorded.
        guard !HotKeyCenter.shared.paused, NSEvent.pressedMouseButtons == 0 else { return }
        guard (ConfigStore.shared.config.keysAlone ?? []).contains(where: { $0.count > 1 && $0.flags == keys }) else { return }
        AppDelegate.shared?.showFromHotKey()
    }

    /// When the last key, click or scroll was, also one that macOS keeps for itself, such as the 4 of ⌘⇧4. In seconds since the Mac was started, as events count.
    /// A time, and not how many there were: when Mac Hub is busy, it hears of the first key only after the last.
    private static func otherInput() -> Double {
        let ago = [CGEventType.keyDown, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .scrollWheel].map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
        return ProcessInfo.processInfo.systemUptime - (ago.min() ?? 0)
    }
}
