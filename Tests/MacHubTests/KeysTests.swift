import AppKit
import Foundation
import Testing
@testable import MacHub

/// Plays a row of key changes and gives what came out. The last number is when another key or button was last used.
private func play(_ steps: [(NSEvent.ModifierFlags, Double, Double)]) -> [NSEvent.ModifierFlags] {
    var tap = KeyTap()
    return steps.compactMap { tap.changed(to: $0.0, at: $0.1, other: $0.2) }
}

@Test func keysAloneOpenOnlyWhenTapped() {
    let both: NSEvent.ModifierFlags = [.command, .shift]
    #expect(play([(.command, 1, 0), (both, 1.1, 0), (.shift, 1.2, 0), ([], 1.3, 0)]) == [both])
    #expect(play([(both, 1, 0.9), ([], 1.2, 0.9), (both, 2, 0.9), ([], 2.1, 0.9)]) == [both, both], "twice, right after typing")
    #expect(play([(.command, 1, 0), ([], 1.1, 0)]) == [.command])
    #expect(play([(both, 1, 0), ([], 1.2, 1.1)]).isEmpty, "⌘⇧4 is a screenshot")
    #expect(play([(both, 1, 1.1), ([], 1.2, 1.1)]).isEmpty, "⌘⇧4, and Mac Hub was too busy to hear of it in time")
    #expect(play([(both, 1, 0), ([], 2, 0)]).isEmpty, "held for too long")
    #expect(play([(.command, 1, 0), (both, 1.1, 0), (.command, 1.2, 0), (both, 1.3, 0), ([], 1.4, 0)]).isEmpty, "⇧ tapped twice while ⌘ is down")
    #expect(play([([.command, .shift, .capsLock], 1, 0), (.capsLock, 1.2, 0)]) == [both], "caps lock is on")
    #expect(play([([], 1, 0), ([], 2, 0)]).isEmpty)
}

@Test func aWheelTakesAnyNumberOfKeys() throws {
    var wheel = Wheel(name: "A", trigger: [.command], wedges: [], altTriggers: [[.shift]])
    #expect(wheel.triggers == [[.command], [.shift]])
    wheel.triggers.append([.control, .option, .shift])
    #expect(wheel.matches([.control, .option, .shift]) && wheel.matches(.shift) && wheel.matches(.command) && !wheel.matches([.command, .shift]))
    let back = try JSONDecoder().decode(Wheel.self, from: JSONEncoder().encode(wheel))
    #expect(back.triggers == wheel.triggers)
    wheel.triggers.remove(at: 0)
    #expect(wheel.trigger == [.shift] && wheel.altTriggers == [[.control, .option, .shift]])
    wheel.triggers = []
    #expect(!wheel.matches([]) && wheel.altTriggers == nil)
}

/// ⇧ and a drag opens Convert, also after an update from an older version.
@Test func newKeysReachOldSettings() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "machub-keys-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    var old = Config.sample
    old.schema = 7
    old.keysAlone = nil
    let i = try #require(old.wheels.firstIndex { $0.name == "More formats" })
    old.wheels[i].wedges = Config.oldMoreFormats
    try JSONEncoder().encode(old).write(to: folder.appending(path: "wheels.json"))
    let store = ConfigStore(folder: folder)
    store.load()
    #expect(store.config.keysAlone == [[.shift, .command]])
    #expect(store.config.wheels[i].wedges.first?.params?["limit"] == "24")
    #expect(store.config.wheels.first { $0.matches(.shift) }?.name == "Convert")
    // Taken away by the user, they stay away.
    store.config.keysAlone = []
    store.save()
    let again = ConfigStore(folder: folder)
    again.load()
    #expect(again.config.keysAlone == [])
}

/// ⌃⌥Space switches the keyboard language on Macs that have two, and then Mac Hub never hears of it.
@Test func aHotkeyThatMacOSTakesIsReplacedOnce() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "machub-hotkey-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "wheels.json"), new = Config.sample.finderHotkey
    func hotkey(_ saved: HotKeySpec?, taken: Bool, inUse: Bool = false, schema: Int = Config.currentSchema) throws -> HotKeySpec? {
        var config = Config.sample
        config.finderHotkey = saved
        config.schema = schema
        try JSONEncoder().encode(config).write(to: file)
        let store = ConfigStore(folder: folder, usedByMacOS: { _ in taken }, usedByShortcut: { _ in inUse })
        store.load()
        #expect(try JSONDecoder().decode(Config.self, from: Data(contentsOf: file)).finderHotkey == store.config.finderHotkey, "the file says the same")
        return store.config.finderHotkey
    }
    #expect(new != Config.oldHotkey)
    #expect(try hotkey(Config.oldHotkey, taken: true) == new)
    #expect(try hotkey(Config.oldHotkey, taken: true, schema: 7) == new, "from 2.1")
    #expect(try hotkey(Config.oldHotkey, taken: true, inUse: true) == Config.oldHotkey, "the new keys already do something else")
    #expect(try hotkey(Config.oldHotkey, taken: false) == Config.oldHotkey, "it works there, so it stays")
    #expect(try hotkey(HotKeySpec(modifiers: [.command], key: "k"), taken: true)?.key == "k", "the user's own choice stays")
    #expect(try hotkey(nil, taken: true) == nil, "removed stays removed")
}

@MainActor @Test func noTwoShortcutsStartWithTheSameKeys() {
    let all = Shortcut.allCases.map { "\($0.standard.code) \($0.standard.mods)" }
    #expect(Set(all).count == all.count)
    #expect(Shortcut.finder.standard.code == Config.sample.finderHotkey?.keyCode && Shortcut.finder.standard.mods == Config.sample.finderHotkey?.modifiers.carbonMask)
    #expect(MenuEntries.all.contains { $0.id == Shortcut.tools.rawValue }, "the menu shows the shortcut next to the line with its name")
}
