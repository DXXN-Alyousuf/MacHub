// Modified from BetterWispr (github.com/opennookorg/betterwispr), Apache-2.0. See Resources/Licenses/NOTICE.txt.
import Foundation

public enum SpeechEngine: String, Codable, Sendable {
    case apple, parakeet
}

public struct SpeechModel: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let detail: String
    public let sizeLabel: String
    public let engine: SpeechEngine
    public let modelName: String
    /// Language codes the model recognizes; nil when its coverage is not a known fixed list.
    public let languages: [String]?

    /// Supported languages as sorted display names in the user's locale.
    public var languageNames: [String]? {
        languages?.map { Locale.current.localizedString(forLanguageCode: $0) ?? $0 }.sorted()
    }

    /// The bare code an engine receives for a saved language; Locale would rename "jw", "no" and "tl".
    public static func engineLanguage(_ identifier: String?) -> String? {
        identifier.flatMap { $0 == "auto" ? nil : $0.split(whereSeparator: { "-_".contains($0) }).first?.lowercased() }
    }

    public init(id: String, name: String, detail: String, sizeLabel: String, engine: SpeechEngine,
                modelName: String, languages: [String]? = nil) {
        self.id = id
        self.name = name
        self.detail = detail
        self.sizeLabel = sizeLabel
        self.engine = engine
        self.modelName = modelName
        self.languages = languages
    }

    private static let parakeetV3Languages = [
        "bg", "hr", "cs", "da", "nl", "en", "et", "fi", "fr", "de", "el", "hu", "it",
        "lv", "lt", "mt", "pl", "pt", "ro", "sk", "sl", "es", "sv", "ru", "uk",
    ]

    public static let catalog: [SpeechModel] = [
        .init(id: "apple", name: "Apple on-device", detail: "Apple's dictation, with more languages than Parakeet. Runs on this Mac.",
              sizeLabel: "System managed", engine: .apple, modelName: "apple"),
        .init(id: "parakeet-ultra", name: "Parakeet Ultra", detail: "Parakeet TDT v3 further trained by Moondream for fewer mistakes, with punctuation, the same 25 European languages and the same speed.",
              sizeLabel: "~730 MB", engine: .parakeet, modelName: "parakeet-ultra", languages: parakeetV3Languages),
        .init(id: "parakeet-v3", name: "Parakeet TDT v3", detail: "NVIDIA's multilingual model for 25 European languages, with punctuation. Fast on the Neural Engine.",
              sizeLabel: "~580 MB", engine: .parakeet, modelName: "parakeet-tdt-0.6b-v3", languages: parakeetV3Languages),
        .init(id: "parakeet-v2", name: "Parakeet TDT v2", detail: "NVIDIA's English-only model, tuned for English accuracy, with punctuation.",
              sizeLabel: "~560 MB", engine: .parakeet, modelName: "parakeet-tdt-0.6b-v2", languages: ["en"]),
        .init(id: "parakeet-110m", name: "Parakeet TDT-CTC 110M", detail: "A small English-only model for Macs with less memory to spare.",
              sizeLabel: "~330 MB", engine: .parakeet, modelName: "parakeet-tdt-ctc-110m", languages: ["en"]),
        .init(id: "parakeet-ja", name: "Parakeet Japanese", detail: "NVIDIA's Parakeet model for Japanese speech.",
              sizeLabel: "~720 MB", engine: .parakeet, modelName: "parakeet-ja", languages: ["ja"])
    ]
}

@MainActor
public protocol SpeechProvider: AnyObject {
    var onProgress: (@MainActor @Sendable (Double) -> Void)? { get set }
    var onPartialTranscript: (@MainActor @Sendable (String) -> Void)? { get set }
    /// Local providers may download only with `download: true`. API providers only validate here;
    /// their explicitly selected connection authorizes network use during transcription.
    func prepare(model: SpeechModel, download: Bool) async throws
    func transcribe(audioURL: URL, language: String?, vocabulary: [String]) async throws -> String
    /// Also takes names read from the screen, which a provider may use only to respell words that look misspelled, and ignores by default.
    func transcribe(audioURL: URL, language: String?, vocabulary: [String], screenTerms: [String]) async throws -> String
    /// Vocabulary terms the provider itself corrected during the last transcription.
    var vocabularyFixes: Int { get }
    func cancel()
}

extension SpeechProvider {
    public var vocabularyFixes: Int { 0 }

    public func transcribe(audioURL: URL, language: String?, vocabulary: [String], screenTerms: [String]) async throws -> String {
        try await transcribe(audioURL: audioURL, language: language, vocabulary: vocabulary)
    }
}

extension SpeechModel {
    @MainActor public func makeProvider() -> any SpeechProvider {
        switch engine {
        case .parakeet: ParakeetProvider()
        case .apple: AppleSpeechProvider()
        }
    }

    /// Downloads whatever is missing and loads it once, so the first dictation doesn't have to.
    @MainActor public func install(language: String?, progress: @escaping @MainActor @Sendable (Double) -> Void) async throws {
        if engine == .apple { try await AppleSpeechProvider.install(language == "auto" ? nil : language, progress: progress) }
        let provider = makeProvider()
        provider.onProgress = progress
        try await provider.prepare(model: self, download: true)
    }
}

public enum SpeechError: LocalizedError, Sendable {
    case modelNotInstalled(String)
    case languageNotInstalled(String)
    case invalidModel
    case notPrepared
    case busy
    case permissionDenied
    case onDeviceUnavailable(String)
    case timedOut
    case emptyAudio
    case audioUnavailable
    case downloadFailed

    public var errorDescription: String? {
        switch self {
        case .modelNotInstalled(let name): "\(name) isn’t downloaded. Open Settings and click Download / load."
        case .languageNotInstalled(let name): "\(name) isn’t downloaded. Open Settings and click Download / load."
        case .invalidModel: "This speech provider cannot load the selected model."
        case .notPrepared: "Prepare a speech model before starting dictation."
        case .busy: "A speech operation is already running."
        case .permissionDenied: "Allow Speech Recognition for Mac Hub in System Settings → Privacy & Security."
        case .onDeviceUnavailable(let locale): "Apple on-device recognition is unavailable for \(locale). Choose another speech model."
        case .timedOut: "On-device speech recognition timed out. Try a shorter recording."
        case .emptyAudio: "The recording contains no audio."
        case .audioUnavailable: "Select an existing local audio file."
        case .downloadFailed: "Hugging Face didn’t send the model files. Check your internet connection and try again."
        }
    }
}
