import AppKit
import MacHubCore
import Carbon

/// Quill's preferences, stored in UserDefaults.
@MainActor
final class Prefs {
    static let shared = Prefs()
    private let defaults = UserDefaults.standard

    var ollamaModel: String {
        get { defaults.string(forKey: "ollamaModel") ?? "llama3.2:3b" }   // "" turns cleanup off
        set { defaults.set(newValue, forKey: "ollamaModel") }
    }
    var speechModel: String {
        get { defaults.string(forKey: "speechModel") ?? "parakeet-v3" }
        set { defaults.set(newValue, forKey: "speechModel") }
    }
    /// paste, pasteKeep or clipboard
    var output: String {
        get { defaults.string(forKey: "output") ?? "pasteKeep" }
        set { defaults.set(newValue, forKey: "output") }
    }
    var language: String {
        get { defaults.string(forKey: "language") ?? "en" }
        set { defaults.set(newValue, forKey: "language") }
    }
    var hasChosenLanguage: Bool { defaults.object(forKey: "language") != nil }
    /// nil lets the model find the language itself.
    var spokenLanguage: String? { language == "auto" ? nil : language }
    /// nil follows the Mac's own input setting.
    var microphone: AudioInputDevice? {
        get { defaults.data(forKey: "microphone").flatMap { try? JSONDecoder().decode(AudioInputDevice.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "microphone") }
    }
    // OpenRouter is off until its boxes are ticked. The key itself is in the keychain (APIKey).
    var routerSpeech: Bool {
        get { defaults.bool(forKey: "routerSpeech") }
        set { defaults.set(newValue, forKey: "routerSpeech") }
    }
    var routerTidy: Bool {
        get { defaults.bool(forKey: "routerTidy") }
        set { defaults.set(newValue, forKey: "routerTidy") }
    }
    var routerSpeechModel: String {
        get { defaults.string(forKey: "routerSpeechModel") ?? "openai/whisper-large-v3-turbo" }
        set { defaults.set(newValue, forKey: "routerSpeechModel") }
    }
    var routerTextModel: String {
        get { defaults.string(forKey: "routerTextModel") ?? "google/gemini-3.5-flash-lite" }
        set { defaults.set(newValue, forKey: "routerTextModel") }
    }
    var extraInstructions: String {
        get { defaults.string(forKey: "extraInstructions") ?? "" }
        set { defaults.set(newValue, forKey: "extraInstructions") }
    }
    var keyCode: UInt32 {
        get { defaults.object(forKey: "keyCode") as? UInt32 ?? UInt32(kVK_Space) }
        set { defaults.set(newValue, forKey: "keyCode") }
    }
    var modifiers: UInt32 {
        get { defaults.object(forKey: "modifiers") as? UInt32 ?? UInt32(optionKey) }
        set { defaults.set(newValue, forKey: "modifiers") }
    }
    var overlayEnabled: Bool {
        get { defaults.object(forKey: "overlayEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "overlayEnabled") }
    }
    var overlayBubble: Bool {
        get { defaults.object(forKey: "overlayBubble") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "overlayBubble") }
    }
    var overlayButtons: Bool {
        get { defaults.object(forKey: "overlayButtons") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "overlayButtons") }
    }
    /// bottomCenter, topCenter, bottomLeft, bottomRight, topLeft or topRight
    var overlayPosition: String {
        get { defaults.string(forKey: "overlayPosition") ?? "bottomCenter" }
        set { defaults.set(newValue, forKey: "overlayPosition") }
    }
    /// hold or toggle
    var mode: String {
        get { defaults.string(forKey: "mode") ?? "hold" }
        set { defaults.set(newValue, forKey: "mode") }
    }
    /// none, light or medium
    var cleanup: String {
        get { defaults.string(forKey: "cleanup") ?? "medium" }
        set { defaults.set(newValue, forKey: "cleanup") }
    }
    func tone(for context: StyleContext) -> StyleTone {
        (defaults.dictionary(forKey: "tones") as? [String: String])?[context.rawValue].flatMap(StyleTone.init(rawValue:)) ?? .formal
    }
    func setTone(_ tone: StyleTone, for context: StyleContext) {
        var tones = (defaults.dictionary(forKey: "tones") as? [String: String]) ?? [:]
        tones[context.rawValue] = tone.rawValue
        defaults.set(tones, forKey: "tones")
    }
    var shortcutLabel: String {
        get { defaults.string(forKey: "shortcutLabel") ?? "⌥ Space" }
        set { defaults.set(newValue, forKey: "shortcutLabel") }
    }
}
