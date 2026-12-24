import Foundation
import Testing
@testable import MacHub
import MacHubCore

@MainActor private var installed: SpeechModel? { SpeechModel.catalog.first { ParakeetProvider.isInstalled($0) } }

/// Uses a speech model that is already on this Mac; without one there is nothing to run.
@MainActor @Test(.enabled { await MainActor.run { installed != nil } }) func theHelperHearsDiesAndComesBack() async throws {
    let program = Bundle(for: ClickRig.self).bundleURL.deletingLastPathComponent().appending(path: "MacHub")
    let audio = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).aiff")
    defer { try? FileManager.default.removeItem(at: audio) }
    let say = try Process.run(URL(fileURLWithPath: "/usr/bin/say"), arguments: ["-o", audio.path, "The meeting starts at noon."])
    say.waitUntilExit()

    var helper: SpeechHelper? = SpeechHelper(program: program)
    try await helper!.prepare(model: try #require(installed), download: false)
    func hear() async throws -> String { try await helper!.transcribe(audioURL: audio, language: "en", vocabulary: ["Mac Hub"]) }
    #expect(try await hear().lowercased().contains("meeting starts at noon"))
    let first = try #require(helper!.processID)

    helper!.cancel()      // nothing is running, so the model stays loaded
    #expect(helper!.processID == first)

    kill(first, SIGKILL)
    try await Task.sleep(for: .milliseconds(200))
    #expect(try await hear().lowercased().contains("meeting starts at noon"))
    let second = try #require(helper!.processID)
    #expect(second != first)

    await #expect(throws: (any Error).self) { try await helper!.transcribe(audioURL: URL(fileURLWithPath: "/nowhere.aiff"), language: "en", vocabulary: []) }
    #expect(helper!.processID == second)      // a bad file isn't the helper's end

    let job = Task { try await hear() }
    await Task.yield()
    helper!.cancel()
    await #expect(throws: CancellationError.self) { try await job.value }
    #expect(try await hear().isEmpty == false)

    let last = try #require(helper!.processID)
    helper = nil
    for _ in 0..<50 where kill(last, 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
    #expect(kill(last, 0) != 0)
}
