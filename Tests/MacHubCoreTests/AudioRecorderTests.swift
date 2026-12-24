import Foundation
import Testing
@testable import MacHubCore

@MainActor @Test func aRecordingCutShortIsStillReturned() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "machub-test-\(UUID().uuidString).caf")
    defer { try? FileManager.default.removeItem(at: url) }
    try Data("audio".utf8).write(to: url)
    let cut = try AudioRecorder.recorded(url, duration: 12, hasSpeech: true, problem: AudioRecordingError.inputStalled)
    #expect(cut.problem != nil && FileManager.default.fileExists(atPath: url.path))
    #expect(try AudioRecorder.recorded(url, duration: 12, hasSpeech: true, problem: nil).problem == nil)
    // Nothing was recorded, so there is nothing to keep.
    #expect(throws: AudioRecordingError.self) { try AudioRecorder.recorded(url, duration: 0, hasSpeech: false, problem: AudioRecordingError.inputStalled) }
    #expect(!FileManager.default.fileExists(atPath: url.path))
}
