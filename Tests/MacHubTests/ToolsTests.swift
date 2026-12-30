import Foundation
import Testing
@testable import MacHub

@Test func movingSkipsFilesAlreadyInTheFolder() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "machub-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let desk = root.appending(path: "Desk"), other = root.appending(path: "Other")
    for folder in [desk, other] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    let here = desk.appending(path: "a.txt"), there = other.appending(path: "a.txt")
    try "here".write(to: here, atomically: true, encoding: .utf8)
    try "there".write(to: there, atomically: true, encoding: .utf8)

    #expect(ActionRunner.move([here], to: desk) == (0, 1))
    #expect(try FileManager.default.contentsOfDirectory(atPath: desk.path) == ["a.txt"])
    // Another file with the same name still arrives, under a new name.
    #expect(ActionRunner.move([here, there], to: desk) == (1, 1))
    #expect(try FileManager.default.contentsOfDirectory(atPath: desk.path).sorted() == ["a 2.txt", "a.txt"])
    #expect(try String(contentsOf: here, encoding: .utf8) == "here")
}

@MainActor @Test func timersOfDifferentLengthsRunSideBySide() {
    #expect(Tools.toggleTimer(minutes: 5) {})
    #expect(Tools.toggleTimer(minutes: 25) {})
    #expect(!Tools.toggleTimer(minutes: 5) {})    // cancels only the 5-minute one
    #expect(UpdateCheck.unfinished != nil)        // an update waits for it
    #expect(!Tools.toggleTimer(minutes: 25) {})   // which was still running
    #expect(UpdateCheck.unfinished != "Wait for the timer or cancel it")      // other tests may be at work
}

@Test func renamedWheelsStayIncluded() {
    let store = ConfigStore(folder: FileManager.default.temporaryDirectory.appending(path: "machub-tests-\(UUID().uuidString)"))
    defer { try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent()) }
    func wheel(_ name: String, _ include: [String]? = nil) -> Wheel {
        Wheel(name: name, trigger: [], wedges: [Wedge(type: "action", params: ["name": name])], include: include)
    }
    store.config = Config(wheels: [wheel("Tool"), wheel("Tools"), wheel("Uses Tool", ["Tool"]), wheel("Uses Tools", ["Tools"])])
    func included(_ i: Int) -> [String] { store.resolved(store.config.wheels[i], urls: []).extraRings.map { $0[0].params!["name"]! } }

    // Typed letter by letter, "Tool" passes through the name of the other wheel, "Tools".
    for name in ["Tools", "Toolsh", "Toolshed"] { store.rename(store.config.wheels[0].id, to: name) }
    #expect(included(2) == ["Tool"] && included(3) == ["Tools"])
    // Cleared and typed again.
    for name in ["", "M", "Mine"] { store.rename(store.config.wheels[1].id, to: name) }
    #expect(included(2) == ["Tool"] && included(3) == ["Tools"])
    #expect(store.config.wheels.map(\.name) == ["Toolshed", "Mine", "Uses Tool", "Uses Tools"])

    // Of two wheels with the same name only the first is included, so renaming the second changes nothing.
    store.config.wheels.append(wheel("Mine"))
    store.rename(store.config.wheels[4].id, to: "New")
    #expect(included(3) == ["Tools"])
}

/// Any order of renames, names that clash on the way included, leaves every include on the wheel it was on.
@Test func renamingInAnyOrderKeepsIncludes() {
    let store = ConfigStore(folder: FileManager.default.temporaryDirectory.appending(path: "machub-tests-\(UUID().uuidString)"))
    defer { try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent()) }
    var wrong = 0
    for _ in 0..<2000 {
        // Wheel i includes wheel i+1. The wedge says which wheel it came from, whatever the name is now.
        store.config = Config(wheels: (0..<4).map { i in
            Wheel(name: "W\(i)", trigger: [], wedges: [Wedge(type: "action", params: ["name": "\(i)"])], include: ["W\((i + 1) % 4)"])
        })
        func check() { for i in 0..<4 where store.resolved(store.config.wheels[i], urls: []).extraRings.map({ $0[0].params!["name"]! }) != ["\((i + 1) % 4)"] { wrong += 1 } }
        for _ in 0..<Int.random(in: 1...12) {
            store.rename(store.config.wheels[Int.random(in: 0..<4)].id, to: ["", "A", "W0", "W1", "W2", "W3"].randomElement()!)
            check()
        }
        for i in 0..<4 { store.rename(store.config.wheels[i].id, to: "Final \(i)") }
        // Once every name is different, the saved names alone have to be right too.
        for i in 0..<4 where store.config.wheels[i].include != ["Final \((i + 1) % 4)"] { wrong += 1 }
    }
    #expect(wrong == 0)
}
