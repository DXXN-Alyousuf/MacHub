import Foundation
import MacHubCore

/// Runs a speech model in a second copy of Mac Hub. A model leaves tens of megabytes behind in the program that used it;
/// when that program is the helper, all of it goes back to macOS the moment the helper quits.
@MainActor
final class SpeechHelper: SpeechProvider {
    struct Job: Codable { var audio: URL; var language: String?; var vocabulary: [String] }
    struct Reply: Codable { var text: String?; var error: String? }

    var onProgress: (@MainActor @Sendable (Double) -> Void)?
    var onPartialTranscript: (@MainActor @Sendable (String) -> Void)?
    private let program: URL
    private var model: SpeechModel?
    private var process: Process?
    private var input: FileHandle?
    private var replies: AsyncLineSequence<FileHandle.AsyncBytes>.AsyncIterator?
    private var working = false
    var processID: Int32? { process?.processIdentifier }

    init(program: URL) { self.program = program }
    deinit { process?.terminate() }

    func prepare(model: SpeechModel, download: Bool) async throws {
        guard ParakeetProvider.isInstalled(model) else { throw SpeechError.modelNotInstalled(model.name) }
        self.model = model
        stop()
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = program
        process.arguments = ["--speech-helper", model.id]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // Without this, writing to a helper that has died would end Mac Hub too.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        self.process = process
        self.input = input.fileHandleForWriting
        replies = output.fileHandleForReading.bytes.lines.makeAsyncIterator()
        _ = try await reply()      // it answers once the model is loaded
    }

    func transcribe(audioURL: URL, language: String?, vocabulary: [String]) async throws -> String {
        guard let model else { throw SpeechError.notPrepared }
        if process?.isRunning != true { try await prepare(model: model, download: false) }
        working = true
        defer { working = false }
        try input?.write(contentsOf: Self.line(Job(audio: audioURL, language: language, vocabulary: vocabulary)))
        return try await reply()
    }

    /// Only a running job is worth stopping the helper for; it takes a moment to load the model again.
    func cancel() { if working { stop() } }

    private func stop() {
        process?.terminate()
        process = nil
        input = nil
        replies = nil
    }

    private func reply() async throws -> String {
        let mine = process
        var lines = replies
        let line = try await lines?.next()
        guard mine === process else { throw CancellationError() }
        replies = lines
        guard let line, let reply = Self.read(Reply.self, line) else {
            stop()
            throw DictationError("The speech model stopped unexpectedly")
        }
        if let error = reply.error { throw DictationError(error) }
        return reply.text ?? ""
    }

    // One message per line. Base64, so nothing that was said can look like the end of a line.
    nonisolated private static func line<T: Encodable>(_ message: T) throws -> Data {
        try JSONEncoder().encode(message).base64EncodedData() + Data("\n".utf8)
    }
    nonisolated private static func read<T: Decodable>(_ type: T.Type, _ line: String) -> T? {
        Data(base64Encoded: line).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    /// The helper's side: load the model, then answer one job after another until Mac Hub closes the pipe or quits.
    nonisolated static func serve(_ modelID: String) -> Never {
        // Replies get their own way out, so a library that prints something can't mix into them.
        let out = FileHandle(fileDescriptor: dup(STDOUT_FILENO))
        dup2(STDERR_FILENO, STDOUT_FILENO)
        Task { @MainActor in
            func send(_ reply: Reply) { try? out.write(contentsOf: line(reply)) }
            guard let model = SpeechModel.catalog.first(where: { $0.id == modelID }) else { exit(1) }
            let provider = model.makeProvider()
            do { try await provider.prepare(model: model, download: false); send(Reply(text: "")) }
            catch { send(Reply(error: error.localizedDescription)); exit(1) }
            while let next = await Task.detached(operation: { readLine() }).value, let job = read(Job.self, next) {
                do { send(Reply(text: try await provider.transcribe(audioURL: job.audio, language: job.language, vocabulary: job.vocabulary))) }
                catch { send(Reply(error: error.localizedDescription)) }
            }
            exit(0)
        }
        dispatchMain()
    }
}
