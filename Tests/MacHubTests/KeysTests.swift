import AppKit
import Foundation
import Testing
@testable import MacHub

/// Plays a row of key changes and gives what came out.
private func play(_ steps: [(NSEvent.ModifierFlags, Double, UInt32)]) -> [NSEvent.ModifierFlags] {
    var tap = KeyTap()
    return steps.compactMap { tap.changed(to: $0.0, at: $0.1, others: $0.2) }
}

@Test func keysAloneOpenOnlyWhenTapped() {
    let both: NSEvent.ModifierFlags = [.command, .shift]
    #expect(play([(.command, 1, 5), (both, 1.1, 5), (.shift, 1.2, 5), ([], 1.3, 5)]) == [both])
    #expect(play([(both, 1, 5), ([], 1.2, 5), (both, 2, 5), ([], 2.1, 5)]) == [both, both], "twice")
    #expect(play([(.command, 1, 5), ([], 1.1, 5)]) == [.command])
    #expect(play([(both, 1, 5), ([], 1.2, 6)]).isEmpty, "⌘⇧4 is a screenshot")
    #expect(play([(both, 1, 5), ([], 2, 5)]).isEmpty, "held for too long")
    #expect(play([(.command, 1, 5), (both, 1.1, 5), (.command, 1.2, 5), (both, 1.3, 5), ([], 1.4, 5)]).isEmpty, "⇧ tapped twice while ⌘ is down")
    #expect(play([([.command, .shift, .capsLock], 1, 5), (.capsLock, 1.2, 5)]) == [both], "caps lock is on")
    #expect(play([([], 1, 5), ([], 2, 5)]).isEmpty)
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
