// Modified from BetterWispr (github.com/opennookorg/betterwispr), Apache-2.0. See Resources/Licenses/NOTICE.txt.
import Foundation

public enum Ollama {
    static let api = URL(string: "http://127.0.0.1:11434/api/")!
    /// Ollama reloads a model whose context length differs from the last request, so every request sends the same one.
    static let contextLength = 8192

    /// Lists models stored in Ollama on this Mac that can write text, leaving out cloud and embedding models.
    public static func installedModels() async throws -> [String] {
        var names: [String] = []
        for name in try JSONDecoder().decode(Tags.self, from: try await send("tags", timeout: 5)).localNames {
            let show = try JSONDecoder().decode(Show.self, from: try await send("show", ["model": name], timeout: 5))
            if show.capabilities.contains("completion") { names.append(name) }
        }
        return names
    }

    /// One non-streaming chat turn: system instructions plus a user message, returning the reply text.
    /// `limit` caps the reply's length in tokens. It is for warming up, so the model then stays loaded longer: you may still be speaking.
    public static func chat(model: String, system: String, user: String, timeout: TimeInterval, limit: Int? = nil) async throws -> String {
        var options: [String: Any] = ["temperature": 0.3, "num_ctx": contextLength]
        options["num_predict"] = limit
        let body: [String: Any] = [
            "model": model, "stream": false, "think": false, "keep_alive": limit == nil ? "2m" : "5m",
            "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
            "options": options,
        ]
        return try JSONDecoder().decode(Chat.self, from: try await send("chat", body, timeout: timeout)).message.content
    }

    static func send(_ path: String, _ body: [String: Any]? = nil, timeout: TimeInterval) async throws -> Data {
        var request = URLRequest(url: api.appending(path: path), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: request) }
        catch let error as URLError where error.code == .cannotConnectToHost {
            throw OllamaError.unavailable("Ollama isn’t running. Open Ollama and try again.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let reason = (try? JSONDecoder().decode(Failure.self, from: data))?.error ?? HTTPURLResponse.localizedString(forStatusCode: status)
            throw OllamaError.unavailable("Ollama couldn’t clean the text. \(reason)")
        }
        return data
    }

    struct Tags: Decodable {
        struct Model: Decodable {
            let name: String
            let remoteHost: String?

            enum CodingKeys: String, CodingKey { case name, remoteHost = "remote_host" }
        }

        let models: [Model]

        var localNames: [String] { models.filter { $0.remoteHost == nil }.map(\.name) }
    }

    struct Show: Decodable { let capabilities: [String] }
    struct Chat: Decodable { struct Message: Decodable { let content: String }; let message: Message }
    struct Failure: Decodable { let error: String }
}

public enum OllamaError: LocalizedError {
    case unavailable(String)

    public var errorDescription: String? {
        switch self { case .unavailable(let message): message }
    }
}
