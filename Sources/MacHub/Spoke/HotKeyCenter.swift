import Carbon.HIToolbox
import Foundation

/// Carbon RegisterEventHotKey wrapper. Works without Accessibility / Input Monitoring.
final class HotKeyCenter {
    static let shared = HotKeyCenter()
    private var handlers: [UInt32: () -> Void] = [:]
    private var releases: [UInt32: () -> Void] = [:]
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var keys: [UInt32: (code: UInt32, mods: UInt32)] = [:]
    private(set) var paused = false
    private var nextID: UInt32 = 1
    private var installed = false

    private func install() {
        guard !installed else { return }
        installed = true
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        // The only keyboard handler in the app: a second one would swallow every hotkey.
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let released = GetEventKind(event) == UInt32(kEventHotKeyReleased)
            DispatchQueue.main.async {
                (released ? HotKeyCenter.shared.releases : HotKeyCenter.shared.handlers)[hk.id]?()
            }
            return noErr
        }, specs.count, &specs, nil, nil)
    }

    @discardableResult
    func register(keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void,
                  onRelease: (() -> Void)? = nil) -> UInt32? {
        install()
        let id = nextID
        nextID += 1
        keys[id] = (keyCode, modifiers)
        if !paused, !activate(id) { keys[id] = nil; return nil }
        handlers[id] = handler
        releases[id] = onRelease
        return id
    }

    private func activate(_ id: UInt32) -> Bool {
        guard let key = keys[id] else { return false }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(key.code, key.mods, EventHotKeyID(signature: OSType(0x53504F4B), id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        refs[id] = ref
        return true
    }

    /// Lets go of every combo, so a shortcut recorder can see them being pressed.
    func pause() {
        paused = true
        refs.values.forEach { UnregisterEventHotKey($0) }
        refs = [:]
    }

    func resume() {
        paused = false
        keys.keys.filter { refs[$0] == nil }.forEach { _ = activate($0) }
    }

    func unregister(_ id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        handlers.removeValue(forKey: id)
        releases.removeValue(forKey: id)
        keys.removeValue(forKey: id)
    }
}
