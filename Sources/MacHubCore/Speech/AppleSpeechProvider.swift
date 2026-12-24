@preconcurrency import AVFoundation
import Foundation
@preconcurrency import Speech

@MainActor
public final class AppleSpeechProvider: SpeechProvider {
    public var onProgress: (@MainActor @Sendable (Double) -> Void)?
    public var onPartialTranscript: (@MainActor @Sendable (String) -> Void)?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var continuation: CheckedContinuation<String, any Error>?
    private var timeout: Task<Void, Never>?
    private var requestID: UUID?
    private var prepared = false
    private var transcription: Task<String, any Error>?

    public init() {}

    /// The languages Apple can recognize on this Mac, as locale identifiers. Some have to be downloaded first.
    public static func languages() async -> [String] {
        if #available(macOS 26, *) { return await DictationTranscriber.supportedLocales.map(\.identifier).sorted() }
        return SFSpeechRecognizer.supportedLocales().filter { SFSpeechRecognizer(locale: $0)?.supportsOnDeviceRecognition == true }
            .map(\.identifier).sorted()
    }

    /// Before macOS 26, languages are downloaded in System Settings → Keyboard → Dictation instead.
    public static func isInstalled(_ language: String?) async -> Bool {
        guard #available(macOS 26, *) else { return (try? onDeviceRecognizer(language: language)) != nil }
        guard let locale = await locale(for: language) else { return false }
        return await DictationTranscriber.installedLocales.contains { $0.identifier == locale.identifier }
    }

    public static func install(_ language: String?, progress: @escaping @MainActor @Sendable (Double) -> Void) async throws {
        guard #available(macOS 26, *) else { _ = try onDeviceRecognizer(language: language); return }
        guard let locale = await locale(for: language) else { throw SpeechError.onDeviceUnavailable(language ?? "") }
        guard await !isInstalled(language) else { return }
        // macOS lets an app hold only a few languages.
        for old in await AssetInventory.reservedLocales.dropFirst(max(0, AssetInventory.maximumReservedLocales - 1)) {
            await AssetInventory.release(reservedLocale: old)
        }
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [DictationTranscriber(locale: locale, preset: .longDictation)]) else { return }
        let watch = Task { @MainActor in
            while !Task.isCancelled {
                progress(request.progress.fractionCompleted)
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        defer { watch.cancel() }
        try await request.downloadAndInstall()
    }

    @available(macOS 26, *)
    private static func locale(for language: String?) async -> Locale? {
        await DictationTranscriber.supportedLocale(equivalentTo: language.map { Locale(identifier: $0) } ?? .current)
    }

    @available(macOS 26, *) @concurrent
    private nonisolated static func transcript(of url: URL, locale: Locale, vocabulary: [String]) async throws -> String {
        let transcriber = DictationTranscriber(locale: locale, preset: .longDictation)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let context = AnalysisContext()
        context.contextualStrings[.general] = vocabulary
        try await analyzer.setContext(context)
        let file = try AVAudioFile(forReading: url)
        return try await withTaskCancellationHandler {
            async let text = transcriber.results.reduce(into: "") { $0 += String($1.text.characters) }
            do {
                if let end = try await analyzer.analyzeSequence(from: file) { try await analyzer.finalizeAndFinish(through: end) }
                else { await analyzer.cancelAndFinishNow() }
            } catch {
                await analyzer.cancelAndFinishNow()      // or `text` would wait for more words
                throw error
            }
            try Task.checkCancellation()
            return try await text
        } onCancel: { Task { await analyzer.cancelAndFinishNow() } }
    }

    private static func onDeviceRecognizer(language: String?) throws -> SFSpeechRecognizer {
        let locale = language.map { Locale(identifier: $0) } ?? .current
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            throw SpeechError.onDeviceUnavailable(locale.identifier)
        }
        return recognizer
    }

    public func prepare(model: SpeechModel, download: Bool) async throws {
        guard model.engine == .apple else { throw SpeechError.invalidModel }
        // The newer engine needs no Speech Recognition permission.
        if #available(macOS 26, *) { prepared = true; onProgress?(1); return }
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in continuation.resume(returning: status) }
        }
        try Task.checkCancellation()
        guard status == .authorized else { throw SpeechError.permissionDenied }
        prepared = true
        onProgress?(1)
    }

    public func transcribe(audioURL: URL, language: String?, vocabulary: [String]) async throws -> String {
        guard prepared else { throw SpeechError.notPrepared }
        guard requestID == nil else { throw SpeechError.busy }
        guard audioURL.isFileURL, FileManager.default.fileExists(atPath: audioURL.path) else { throw SpeechError.audioUnavailable }
        try Task.checkCancellation()
        let terms = vocabulary.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.prefix(100).map { String($0.prefix(100)) }
        if #available(macOS 26, *) {
            guard let locale = await Self.locale(for: language) else { throw SpeechError.onDeviceUnavailable(language ?? "") }
            guard await Self.isInstalled(language) else {
                throw SpeechError.languageNotInstalled(Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier)
            }
            let task = Task { try await Self.transcript(of: audioURL, locale: locale, vocabulary: terms) }
            transcription = task
            defer { transcription = nil }
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        }
        let recognizer = try Self.onDeviceRecognizer(language: language)
        let request = SFSpeechURLRecognitionRequest(url: audioURL)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
        request.contextualStrings = terms
        let audioSeconds = (try? AVAudioFile(forReading: audioURL)).map { Double($0.length) / $0.processingFormat.sampleRate } ?? 0
        let id = UUID()
        requestID = id
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                recognitionTask = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
                    let transcript = result?.bestTranscription.formattedString
                    let final = result?.isFinal == true
                    Task { @MainActor [weak self] in
                        guard let self, self.requestID == id else { return }
                        if let transcript { self.onPartialTranscript?(transcript) }
                        if final, let transcript {
                            self.finish(.success(transcript), id: id)
                        } else if let error {
                            self.finish(.failure(error), id: id)
                        }
                    }
                }
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(120 + audioSeconds)) } catch { return }
                    self?.finish(.failure(SpeechError.timedOut), id: id)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(.failure(CancellationError()), id: id) }
        }
    }

    public func cancel() {
        transcription?.cancel()
        if let requestID { finish(.failure(CancellationError()), id: requestID) }
    }

    private func finish(_ result: Result<String, any Error>, id: UUID) {
        guard requestID == id else { return }
        requestID = nil
        let pending = continuation
        continuation = nil
        timeout?.cancel()
        timeout = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        pending?.resume(with: result)
    }
}
