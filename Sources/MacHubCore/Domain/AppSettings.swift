// Modified from BetterWispr (github.com/opennookorg/betterwispr), Apache-2.0. See Resources/Licenses/NOTICE.txt.
import Foundation

/// The settings MacHub's dictation core reads. Only the Ollama model that polishes English dictation is kept.
public struct AppSettings: Codable, Equatable, Sendable {
    /// Ollama model name for English polishing; nil or empty keeps the light cleanup only.
    public var notesModel: String?

    public init() {}
}
