import Foundation
import Testing
@testable import MacHub

/// One after the other: they share the timer that deletes the recording.
@Suite(.serialized) @MainActor struct KeptRecordingTests {
    @MainActor @Test func aFailedRecordingIsKeptForAWeek() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let kept = folder.appending(path: "Quill/kept.caf"), files = FileManager.default
        for text in ["first", "second"] {
            let new = folder.appending(path: "new.caf")
            try Data(text.utf8).write(to: new)
            QuillController.keep(new, as: kept)
            #expect(!files.fileExists(atPath: new.path))
            #expect(try String(contentsOf: kept, encoding: .utf8) == text)
        }
        QuillController.keep(kept, as: kept)   // a retry that failed again
        #expect(files.fileExists(atPath: kept.path))

        try files.setAttributes([.modificationDate: Date().addingTimeInterval(-6 * 86_400)], ofItemAtPath: kept.path)
        QuillController.dropOldRecording(kept)
        #expect(files.fileExists(atPath: kept.path))
        try files.setAttributes([.modificationDate: Date().addingTimeInterval(-8 * 86_400)], ofItemAtPath: kept.path)
        QuillController.dropOldRecording(kept)
        #expect(!files.fileExists(atPath: kept.path))
    }

    @MainActor @Test func aKeptRecordingGoesWhileMacHubKeepsRunning() async throws {
        let kept = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/kept.caf"), files = FileManager.default
        defer { try? files.removeItem(at: kept.deletingLastPathComponent()) }
        let new = files.temporaryDirectory.appending(path: "\(UUID().uuidString).caf")
        try Data("words".utf8).write(to: new)
        QuillController.keep(new, as: kept)
        #expect(try kept.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        QuillController.dropOldRecording(kept, after: 0.5)
        #expect(files.fileExists(atPath: kept.path))
        for _ in 0..<100 where files.fileExists(atPath: kept.path) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!files.fileExists(atPath: kept.path))
    }
}

@MainActor @Test func theLanguageSurvivesAChangeOfModel() {
    let apple = ["ar_SA", "en_AU", "en_GB", "en_US", "pt_BR", "pt_PT"], parakeet = ["auto", "de", "en", "pt"]
    func pick(_ wanted: String, _ ids: [String]) -> String? { SettingsWindow.closest(to: wanted, in: ids).map { ids[$0] } }
    #expect(pick("en", apple) == "en_US")
    #expect(pick("en_GB", apple) == "en_GB")
    #expect(pick("en_GB", parakeet) == "en")
    #expect(pick("ar", apple) == "ar_SA")
    #expect(pick("auto", parakeet) == "auto")
    #expect(pick("auto", apple) == "en_US")
    #expect(pick("ar_SA", parakeet) == "en")
    #expect(pick("en", []) == nil)
}

@MainActor @Test func lookingAtAnotherModelKeepsTheLanguage() {
    let apple = ["auto", "ar_SA", "en_GB", "en_US"], parakeet = ["auto", "de", "en"]
    let arabic = SettingsWindow.choice("ar_SA", in: parakeet)
    #expect(!arabic.known && arabic.ids[arabic.index] == "ar_SA" && arabic.ids.dropLast() == parakeet[...])
    for (saved, ids, shown) in [("ar_SA", apple, "ar_SA"), ("en_GB", parakeet, "en"), ("en", apple, "en_US"), ("auto", apple, "auto"), ("auto", ["en"], "en")] {
        let choice = SettingsWindow.choice(saved, in: ids)
        #expect(choice.known && choice.ids == ids && choice.ids[choice.index] == shown)
    }
}

@MainActor @Test func theWayToRetryIsNeverCutOff() {
    let message = QuillController.keptMessage(DictationError(String(repeating: "long ", count: 40)))
    #expect(message.prefix(147).contains("Your recording is kept: choose Retry Last Dictation in the menu."))
}

@MainActor @Test func controlCharactersAreNotPasted() {
    #expect(QuillController.printable("a\u{1B}[201~b\r\nc\td\u{0}\u{7F}") == "a[201~b\nc\td")
    #expect(QuillController.printable("👩‍💻 می‌خواهم é 日本語") == "👩‍💻 می‌خواهم é 日本語")
}

@MainActor @Test func theNewShortcutGivesWayToYourOwn() {
    let saved = UserDefaults.standard.object(forKey: "shortcuts")
    defer { UserDefaults.standard.set(saved, forKey: "shortcuts") }
    UserDefaults.standard.removeObject(forKey: "shortcuts")
    #expect(Shortcut.screenText.combo == Shortcut.screenText.standard)
    let t = Shortcut.screenText.standard
    UserDefaults.standard.set(["cleanLinks": ["code": Int(t.code), "mods": Int(t.mods), "label": t.label]], forKey: "shortcuts")
    #expect(Shortcut.cleanLinks.combo == t && Shortcut.screenText.combo == nil)
    #expect(Shortcut.tools.combo == Shortcut.tools.standard)
    let e = Shortcut.tools.standard
    UserDefaults.standard.set(["screenText": ["code": Int(e.code), "mods": Int(e.mods), "label": e.label]], forKey: "shortcuts")
    #expect(Shortcut.screenText.combo == e && Shortcut.tools.combo == nil)
}

@Test func theKeyGoesInAndOutOfTheKeychain() {
    let service = "Mac Hub test \(UUID().uuidString)"
    defer { _ = APIKey.write(nil, service: service) }
    #expect(APIKey.read(service: service) == nil)
    #expect(APIKey.write("not-a-real-key", service: service))
    #expect(APIKey.write("another-fake-key", service: service))
    #expect(APIKey.read(service: service) == "another-fake-key")
    #expect(APIKey.write(nil, service: service))
    #expect(APIKey.read(service: service) == nil)
    #expect(APIKey.write(nil, service: service))   // removing nothing is fine
}
