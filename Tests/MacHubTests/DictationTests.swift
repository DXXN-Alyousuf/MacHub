import Foundation
import Testing
@testable import MacHub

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
