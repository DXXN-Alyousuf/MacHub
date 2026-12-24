import AppKit
import MacHubCore

/// Makes sure Ollama is up before Quill asks it to clean text, and keeps the model loaded.
enum OllamaControl {
    private static let base = URL(string: "http://127.0.0.1:11434/api/")!

    static func isUp() async -> Bool {
        var request = URLRequest(url: base.appending(path: "version"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 1.5)
        request.httpMethod = "GET"
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    /// Opens the Ollama app in the background when it isn't running, and waits up to 20 seconds for it.
    /// Without the app there is nothing to wait for.
    static func ensureRunning() async -> Bool {
        if await isUp() { return true }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-g", "-a", "Ollama"]
        open.standardError = FileHandle.nullDevice
        do { try open.run() } catch { return false }
        open.waitUntilExit()
        guard open.terminationStatus == 0 else { return false }
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(500))
            if await isUp() { return true }
        }
        return false
    }

    /// Loads the model and lets it read the instructions while you speak. Ollama remembers them, so tidying
    /// starts with your words: about a second sooner than with the model loaded alone.
    static func warm(_ model: String, system: String) async {
        guard !model.isEmpty, await ensureRunning() else { return }
        _ = try? await Ollama.chat(model: model, system: system, user: "", timeout: 120, limit: 1)
    }
}
