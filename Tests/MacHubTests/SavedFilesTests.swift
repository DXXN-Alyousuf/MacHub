import Foundation
import MacHubCore
import Testing
@testable import MacHub

private func scratchFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "machub-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func names(in folder: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
}

@MainActor @Test func dictationHistorySurvivesARestart() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let first = DataStore(folder: folder)
    first.vocabulary = [VocabularyEntry(phrase: "post gress", replacement: "Postgres")]
    first.add(HistoryItem(date: Date(), raw: "one", text: "One", app: "", model: "", duration: 1))

    let second = DataStore(folder: folder)
    #expect(second.history.map(\.text) == ["One"])
    #expect(second.vocabulary.map(\.replacement) == ["Postgres"])
    second.add(HistoryItem(date: Date(), raw: "two", text: "Two", app: "", model: "", duration: 1))
    #expect(DataStore(folder: folder).history.map(\.text) == ["Two", "One"])
    #expect(try names(in: folder) == ["data.json"])
}

@MainActor @Test func unreadableHistoryIsKeptEveryTime() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    for broken in ["broken one", "broken two"] {
        try broken.write(to: folder.appending(path: "data.json"), atomically: true, encoding: .utf8)
        let store = DataStore(folder: folder)
        #expect(store.history.isEmpty)
        store.add(HistoryItem(date: Date(), raw: "new", text: "New", app: "", model: "", duration: 1))
    }
    #expect(try String(contentsOf: folder.appending(path: "data (unreadable).json"), encoding: .utf8) == "broken one")
    #expect(try String(contentsOf: folder.appending(path: "data (unreadable) 2.json"), encoding: .utf8) == "broken two")
}

@Test func brokenWheelsFileIsNeverLost() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let broken = "{ \"schema\": 6, \"wheels\": [ oops ] }"
    let file = folder.appending(path: "wheels.json")
    try broken.write(to: file, atomically: true, encoding: .utf8)

    let store = ConfigStore(folder: folder)
    store.load()
    #expect(!store.config.wheels.isEmpty)
    #expect(store.config.finderHotkey != nil)
    #expect(store.lastError != nil)
    #expect(try String(contentsOf: file, encoding: .utf8) == broken)   // still there to be fixed

    store.save()
    #expect(try String(contentsOf: folder.appending(path: "wheels (unreadable).json"), encoding: .utf8) == broken)
    store.save()
    #expect(try names(in: folder) == ["wheels (unreadable).json", "wheels.json"])   // one copy, not one per save
    let again = ConfigStore(folder: folder)
    again.load()
    #expect(again.lastError == nil)
}

@Test func failedReloadKeepsTheWheelsInUse() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = ConfigStore(folder: folder)
    store.load()
    store.config.wheels[0].name = "Mine"
    store.save()
    try "oops".write(to: store.url, atomically: true, encoding: .utf8)
    store.load()
    #expect(store.config.wheels[0].name == "Mine")
}

@Test func gzipKeepsEveryByte() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    for (name, data) in [("photo.bin", Data((0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 31) })), ("notes.txt", Data("  one\ntwo\n\n".utf8))] {
        let file = folder.appending(path: name)
        try data.write(to: file)
        try DataDocs.run("/usr/bin/gzip", ["-k", file.path])
        let out = try Archives.extract(file.appendingPathExtension("gz"))
        #expect(try names(in: out) == [name])
        #expect(try Data(contentsOf: out.appending(path: name)) == data)
    }
    let bad = folder.appending(path: "bad.gz")
    try Data("not gzip".utf8).write(to: bad)
    #expect(throws: (any Error).self) { try Archives.extract(bad) }
    #expect(try !names(in: folder).contains { $0.hasPrefix("bad (converted)") })
}

/// A version 6 file, as 1.4 wrote it: upgrading adds the new tools and the Images wheel, and nothing the user removed.
@Test func upgradeAddsTheNewToolsOnly() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var old = Config.sample
    old.schema = 6
    old.wheels.removeAll { ["Clipboard", "Images", "Apps"].contains($0.name) }
    let tools = try #require(old.wheels.firstIndex { $0.name == "Tools" })
    old.wheels[tools].wedges.removeAll { ["screenText", "autoClicker", "backgroundEditor", "fileDesk", "emoji"].contains($0.params?["name"]) }
    try JSONEncoder().encode(old).write(to: folder.appending(path: "wheels.json"))

    let store = ConfigStore(folder: folder)
    store.load()
    #expect(store.config.schema == Config.currentSchema)
    #expect(store.config.wheels.map(\.name) == old.wheels.map(\.name) + ["Images"])
    let names = store.config.wheels[tools].wedges.compactMap { $0.params?["name"] }
    #expect(names == old.wheels[tools].wedges.compactMap { $0.params?["name"] } + ["screenText", "autoClicker", "backgroundEditor", "fileDesk"])
    let again = ConfigStore(folder: folder)
    again.load()
    #expect(again.config.wheels.map(\.signature) == store.config.wheels.map(\.signature))
}

@Test func imageActionsShowOnlyForPictures() {
    let store = ConfigStore(folder: FileManager.default.temporaryDirectory.appending(path: "machub-tests-\(UUID().uuidString)"))
    store.config = .sample
    func wheels(_ files: [String]) -> [String] { store.candidates(flags: nil, urls: files.map { URL(fileURLWithPath: $0) }).map(\.name) }
    #expect(wheels(["/tmp/a.png", "/tmp/b.heic"]).contains("Images"))
    #expect(!wheels(["/tmp/a.png", "/tmp/b.pdf"]).contains("Images"))
}
