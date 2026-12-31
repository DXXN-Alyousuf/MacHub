import AppKit
import AVFoundation
import MacHubCore
import Carbon

// Mac Hub: hold ⌥Space, speak, release. A speech model on this Mac (or OpenRouter, if switched on) hears it, a
// language model tidies the text, and it is pasted into the app you were using (or copied to the clipboard).
// AppKit only, so it builds with the Command Line Tools (no SwiftUI macros needed).
//
// Settings live in the Settings window (menu bar icon → Settings…).

struct DictationError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@MainActor
final class QuillController: NSObject {
    private let recorder = AudioRecorder()
    private var provider: (any SpeechProvider)?
    private var target: NSRunningApplication?
    private var loadError: String?
    private var startTask: Task<Bool, Never>?   // true once the recorder runs
    private var stopTask: Task<Void, Never>?
    private var processTask: Task<Void, Never>?
    private var generation = 0
    private var recording = false
    private var busy = false
    private var hotKey: UInt32?
    private var loadTask: Task<Void, Never>?
    private var idleTask: Task<Void, Never>?

    private let prefs = Prefs.shared

    func start() {
        Self.dropOldRecording()
        registerHotKey()
        recorder.onLevel = { Overlay.shared.levels = $0 }
        recorder.onError = { [weak self] _ in self?.end() }      // no microphone left: use what it heard
        Overlay.shared.onCancel = { [weak self] in self?.cancel() }
        Overlay.shared.onComplete = { [weak self] in self?.end() }
        SettingsWindow.shared.onShortcut = { [weak self] in
            self?.registerHotKey()
        }
        SettingsWindow.shared.onCleanupModel = { [weak self] in self?.warmOllama() }
        SettingsWindow.shared.onSpeechModel = { [weak self] in Task { await self?.prepare() } }
        if CommandLine.arguments.contains("--demo") {
            Overlay.shared.show(text: "Can we move the design review to Thursday at 3?", live: true, controls: .both, hideAfter: 20)
        }
    }

    static func hint() -> String {
        let prefs = Prefs.shared
        if prefs.shortcutLabel.isEmpty { return "Dictate from the menu" }
        return prefs.mode == "toggle" ? "Press \(prefs.shortcutLabel) to start and stop" : "Hold \(prefs.shortcutLabel) to dictate"
    }

    private func warmOllama() {
        guard prefs.cleanup == "medium", !prefs.routerTidy, !prefs.ollamaModel.isEmpty else { return }
        let model = prefs.ollamaModel, system = polishPrompt()
        Task { await OllamaControl.warm(model, system: system) }
    }

    func openSettings() { StatusMenu.shared.showSettings(.dictation) }
    var isRecording: Bool { recording }
    var isWorking: Bool { recording || busy }
    func toggleDictation() { recording ? end() : begin() }

    private func show(_ title: String) { StatusMenu.shared.dictationTitle = title }

    /// Models load on first use and are released after an idle minute, so an idle Mac Hub stays small.
    private func ensureLoaded() async {
        if provider != nil { return }
        if loadTask == nil { loadTask = Task { await prepare(); loadTask = nil } }
        await loadTask?.value
    }

    private func scheduleIdleUnload() {
        idleTask?.cancel()
        idleTask = Task {
            try? await Task.sleep(for: .seconds(60))      // loading again takes a third of a second, while you speak
            guard !Task.isCancelled, !recording, !busy else { return }
            provider = nil
        }
    }

    private func prepare() async {
        let id = prefs.speechModel
        guard let model = SpeechModel.catalog.first(where: { $0.id == id }) else { return fail("Unknown speech model \(id)") }
        provider = nil
        loadError = nil
        do {
            // Apple's engine already lives outside this app.
            let outside = model.engine == .parakeet ? Bundle.main.executableURL.map(SpeechHelper.init(program:)) : nil
            var provider: any SpeechProvider = outside ?? model.makeProvider()
            do { try await provider.prepare(model: model, download: false) }
            catch where outside != nil && !(error is SpeechError) {      // no helper? Then load it here.
                provider = model.makeProvider()
                try await provider.prepare(model: model, download: false)
            }
            guard id == prefs.speechModel else { return await prepare() }      // another model was chosen meanwhile
            self.provider = provider
        } catch { return fail(error.localizedDescription) }
        loadError = nil
        if !recording, !busy { show("") }      // or it would clear the red dot
        scheduleIdleUnload()      // it may have been loaded from Settings, with no dictation to follow
    }

    private func fail(_ message: String) {
        loadError = message
        show("⚠️")
        Overlay.shared.show(text: message.count > 150 ? String(message.prefix(147)) + "…" : message, hideAfter: message.count > 60 ? 7 : 4)
        FileHandle.standardError.write(Data("Mac Hub: \(message)\n".utf8))
        scheduleIdleUnload()
    }

    // MARK: Hotkey (hold to talk)

    private func registerHotKey() {
        if let hotKey { HotKeyCenter.shared.unregister(hotKey) }
        hotKey = nil
        if prefs.shortcutLabel.isEmpty { return show("") }   // removed in Settings; the menu still dictates
        hotKey = HotKeyCenter.shared.register(keyCode: prefs.keyCode, modifiers: prefs.modifiers,
            handler: { [weak self] in MainActor.assumeIsolated { self?.hotkeyPressed() } },
            onRelease: { [weak self] in MainActor.assumeIsolated { self?.hotkeyReleased() } })
        if hotKey == nil { fail("\(prefs.shortcutLabel) is used by another app") } else { show("") }
    }

    // MARK: Dictation

    private func hotkeyPressed() {
        if prefs.mode == "toggle" { recording ? end() : begin() } else { begin() }
    }

    private func hotkeyReleased() {
        if prefs.mode != "toggle" { end() }
    }

    private func begin() {
        guard !recording, !busy else { return }
        idleTask?.cancel()
        recording = true
        loadError = nil
        generation += 1
        let token = generation
        Task {   // loads while you speak
            guard !prefs.routerSpeech else { return }   // then the model here is only the fallback
            await ensureLoaded()
            // Without a model there is nothing to record for. The error stays on screen.
            guard provider == nil, recording, generation == token else { return }
            recording = false
            discardRecording()
        }
        warmOllama()
        target = NSWorkspace.shared.frontmostApplication
        show("🔴")
        Overlay.shared.show(live: true, controls: .both)
        let stopping = stopTask
        startTask = Task {
            await stopping?.value   // a dictation cancelled a moment ago has to let go of the microphone first
            do { try await startRecorder(); return true }
            catch {
                if generation == token { recording = false; busy = false; fail(error.localizedDescription) }
                return false
            }
        }
    }

    /// Turns the microphone off without transcribing, once a start that is still under way is through.
    private func discardRecording() {
        let earlier = stopTask, starting = startTask
        stopTask = Task {
            await earlier?.value
            _ = await starting?.value
            recorder.cancel()
        }
    }

    /// Starts the recorder, first clearing a recording left over from an earlier interrupted start.
    private func startRecorder() async throws {
        recorder.microphone = prefs.microphone
        do { try await recorder.start() }
        catch AudioRecordingError.alreadyRecording {
            recorder.cancel()
            try await recorder.start()
        }
    }

    /// Stops recording and transcribes.
    private func end() {
        guard recording else { return }
        recording = false
        busy = true
        let token = generation
        show("⏳")
        Overlay.shared.show(text: "Transcribing…", controls: .cancel)
        let starting = startTask
        processTask = Task {
            defer { if generation == token { busy = false } }
            guard await starting?.value == true else { return }
            do { try await process(token) }
            catch { if generation == token { fail(error.localizedDescription) }; return }
            if generation == token { show("") }
            scheduleIdleUnload()
        }
    }

    /// Throws away the recording, or the transcription in progress.
    private func cancel() {
        generation += 1
        recording = false
        discardRecording()
        processTask?.cancel()
        provider?.cancel()
        busy = false
        show("")
        Overlay.shared.hide()
        scheduleIdleUnload()
    }

    // MARK: Retry

    /// The last recording that couldn't be recognized. It stays until it works, another one fails, or a week has passed.
    nonisolated static let keptRecording = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: "Quill/Last failed recording.caf")
    nonisolated static let keptFor: TimeInterval = 7 * 86_400

    var canRetry: Bool { !recording && !busy && FileManager.default.fileExists(atPath: Self.keptRecording.path) }

    func retry() {
        guard canRetry else { return }
        idleTask?.cancel()
        generation += 1
        let token = generation
        busy = true
        target = NSWorkspace.shared.frontmostApplication
        show("⏳")
        Overlay.shared.show(text: "Transcribing…", controls: .cancel)
        processTask = Task {
            defer { if generation == token { busy = false } }
            let seconds = (try? AVAudioFile(forReading: Self.keptRecording)).map { Double($0.length) / $0.processingFormat.sampleRate }
            do { try await deliver(Self.keptRecording, duration: seconds ?? 0, token) }
            catch { if generation == token { fail(error.localizedDescription) }; return }
            if generation == token { show("") }
            scheduleIdleUnload()
        }
    }

    /// Nothing you said is thrown away because a model or the internet let you down.
    static func keep(_ url: URL, as kept: URL = keptRecording) {
        guard url != kept else { return }
        try? FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: kept)
        try? FileManager.default.moveItem(at: url, to: kept)
        // Counts from now, not from when the recording was made.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: kept.path)
        var file = kept, values = URLResourceValues()
        values.isExcludedFromBackup = true      // a copy in a backup would outlive the week
        try? file.setResourceValues(values)
        dropOldRecording(kept)
    }

    private static var expiry: Task<Void, Never>?

    /// Deletes the kept recording once its week is over, now or while Mac Hub keeps running.
    static func dropOldRecording(_ kept: URL = keptRecording, after limit: TimeInterval = keptFor) {
        expiry?.cancel()
        guard let made = try? FileManager.default.attributesOfItem(atPath: kept.path)[.modificationDate] as? Date else { return }
        let left = limit - Date().timeIntervalSince(made)
        guard left > 0 else { try? FileManager.default.removeItem(at: kept); return }
        expiry = Task {
            do { try await Task.sleep(for: .seconds(left)) } catch { return }
            dropOldRecording(kept, after: limit)
        }
    }

    /// What to do comes first, because a long reason gets cut off at the end.
    static func keptMessage(_ error: any Error) -> String {
        "Your recording is kept: choose Retry Last Dictation in the menu. \(sentence(error))"
    }

    // MARK: Recording → text → your app

    private func process(_ token: Int) async throws {
        guard token == generation else { return }   // cancel() turns the microphone off itself
        // Before anything else, so the microphone goes off whatever happens next.
        let audio = try await recorder.finish()
        guard token == generation, audio.hasSpeech else {
            try? FileManager.default.removeItem(at: audio.url)
            guard token == generation else { return }
            if let problem = audio.problem { throw problem }
            Overlay.shared.show(text: "Didn’t hear anything", hideAfter: 1.5)
            return
        }
        try await deliver(audio.url, duration: audio.duration, token,
                          note: audio.problem == nil ? nil : "The microphone stopped, so this is only what it heard before that")
    }

    private func router() async throws -> OpenRouter {
        guard let key = await APIKey.value() else {
            throw DictationError(APIKey.exists ? "macOS didn’t let Mac Hub read your OpenRouter key. Choose Always Allow next time, or save the key again in Settings"
                                 : "There’s no OpenRouter key. Add it in Settings → Dictation")
        }
        return OpenRouter(key: key)
    }

    /// OpenRouter hears it when that is switched on. If that fails, the model on this Mac does.
    private func recognize(_ url: URL, _ token: Int) async throws -> (text: String, model: String, note: String?) {
        let language = prefs.spokenLanguage, hints = VocabularyProcessor.hints(DataStore.shared.vocabulary)
        var online: (any Error)?
        if prefs.routerSpeech {
            do {
                let router = try await router()
                let wav = try await Task.detached { OpenRouter.wav(from: try ParakeetProvider.samples(of: url)) }.value
                let text = try await router.transcribe(wav: wav, model: prefs.routerSpeechModel, language: language, vocabulary: hints)
                if text.contains(where: { !$0.isWhitespace }) { return (text, prefs.routerSpeechModel, nil) }
                throw DictationError("OpenRouter heard no words")
            } catch {
                guard token == generation else { throw CancellationError() }
                // A model that doesn't know the language would only write nonsense.
                let known = SpeechModel.catalog.first { $0.id == prefs.speechModel }?.languages
                if let known, let code = SpeechModel.engineLanguage(language), !known.contains(code) { throw error }
                online = error
            }
        }
        await ensureLoaded()
        guard token == generation else { throw CancellationError() }
        guard let provider else { throw online ?? DictationError(loadError ?? "The speech model couldn’t be loaded") }
        let text = try await provider.transcribe(audioURL: url, language: language, vocabulary: hints)
        return (text, prefs.speechModel, online.map { "\(Self.sentence($0)). This Mac heard it instead" })
    }

    private func deliver(_ url: URL, duration: Double, _ token: Int, note problem: String? = nil) async throws {
        let heard: (text: String, model: String, note: String?)
        do { heard = try await recognize(url, token) }
        catch {
            guard token == generation else {   // cancelled: a new recording goes, one kept from before stays
                if url != Self.keptRecording { try? FileManager.default.removeItem(at: url) }
                return
            }
            Self.keep(url)
            throw DictationError(Self.keptMessage(error))
        }
        guard token == generation || url != Self.keptRecording else { return }
        try? FileManager.default.removeItem(at: url)
        guard token == generation else { return }
        let entries = DataStore.shared.vocabulary, language = prefs.spokenLanguage
        let recognized = heard.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !recognized.isEmpty else { Overlay.shared.show(text: "No words in that recording", hideAfter: 1.5); return }

        // Same order as BetterWispr: light cleanup, spoken commands, optional LLM edit, tone, vocabulary.
        let level = CleanupLevel(rawValue: prefs.cleanup) ?? .medium
        let english = TranscriptCleaner.isEnglish(recognized, language: language)
        var spoken = level == .none ? recognized : TranscriptCleaner.clean(recognized, language: language)
        spoken = VocabularyProcessor.correctedCommands(entries, in: spoken).text
        if english { spoken = VoiceCommands.apply(spoken) }
        let context = AppCategory(bundleID: target?.bundleIdentifier).style
        let tone = prefs.tone(for: context)
        var note = problem ?? heard.note
        // The small models on this Mac are only trusted with English.
        if level == .medium, prefs.routerTidy || (english && !prefs.ollamaModel.isEmpty) {
            Overlay.shared.show(text: recognized, controls: .cancel)
            do {
                let polished = try await TranscriptPolisher.polish(spoken, system: polishPrompt(), chat: try await chat())
                guard token == generation else { return }
                if let polished { spoken = polished.trimmingCharacters(in: .whitespacesAndNewlines) }
                else if TranscriptPolisher.words(spoken).count >= TranscriptPolisher.minimumWords { note = note ?? "The cleanup model changed too much, so it’s the light cleanup only" }
            } catch {
                guard token == generation else { return }
                note = note ?? "\(Self.sentence(error)). Light cleanup only"
            }
        }
        if english { spoken = StyleFormatter.apply(tone, to: spoken) }
        let text = Self.printable(VocabularyProcessor.corrected(entries, in: spoken).text)
        guard !text.isEmpty else { Overlay.shared.hide(); return }

        DataStore.shared.add(HistoryItem(date: Date(), raw: recognized, text: text, app: target?.localizedName ?? "",
                                         model: heard.model, duration: duration))
        Overlay.shared.show(text: text)
        if prefs.output == "clipboard" {
            _ = try await ClipboardIntegration().deliver(text, to: nil)
            Overlay.shared.show(text: note ?? text, hideAfter: note == nil ? 1.6 : 5)
        } else {
            let trusted = AXIsProcessTrusted()
            let result = try await FocusedAppIntegration(keepsCopy: prefs.output == "pasteKeep").deliver(text, to: target)
            if result == .copiedForManualPaste {
                Overlay.shared.show(text: trusted ? "Copied (you switched apps). Press ⌘V to paste"
                                                  : "Copied. Press ⌘V, or allow pasting in Settings → Permissions", hideAfter: 4, force: !trusted)   // also without the bar: since 27.3 macOS itself says nothing
                if !trusted { Self.requestAccessibility() }
            } else {
                Overlay.shared.show(text: note ?? text, hideAfter: note == nil ? 1.6 : 5)
            }
        }
    }

    private static func sentence(_ error: any Error) -> String {
        let text = error.localizedDescription
        return text.hasSuffix(".") ? String(text.dropLast()) : text
    }

    /// A model's text is pasted into any app, a terminal included, so invisible control characters stay out.
    static func printable(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.properties.generalCategory != .control || $0 == "\n" || $0 == "\t" }))
    }

    private func polishPrompt() -> String {
        TranscriptPolisher.system(vocabulary: VocabularyProcessor.hints(DataStore.shared.vocabulary), instructions: prefs.extraInstructions)
    }

    /// Who tidies the text: OpenRouter when that is switched on, else Ollama on this Mac.
    private func chat() async throws -> TranscriptPolisher.Chat {
        if prefs.routerTidy {
            let router = try await router(), model = prefs.routerTextModel
            return { try await router.chat(model: model, system: $0, user: $1, timeout: max($2, 20)) }
        }
        guard await OllamaControl.ensureRunning() else { throw DictationError("Ollama isn’t running") }
        let model = prefs.ollamaModel
        return { try await Ollama.chat(model: model, system: $0, user: $1, timeout: $2) }
    }

    /// Asks macOS for the Accessibility permission. Until 27.2 that shows a question and lists Mac Hub with a switch.
    /// Since 27.3 it shows nothing, so whoever calls this also has to say it.
    static func requestAccessibility() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }
}
