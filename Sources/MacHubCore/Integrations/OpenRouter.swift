import Foundation

public struct OpenRouter: Sendable {
    static let api = URL(string: "https://openrouter.ai/api/v1/")!
    let key: String
    let session: URLSession

    public init(key: String, session: URLSession = OpenRouter.defaultSession) {
        self.key = key
        self.session = session
    }

    /// Ephemeral: nothing is kept between calls, no cookies and no disk cache.
    public static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    /// Speech to text. `wav` is a complete WAV file.
    public func transcribe(wav: Data, model: String, language: String?, vocabulary: [String]) async throws -> String {
        var body: [String: Any] = ["model": model, "input_audio": ["data": wav.base64EncodedString(), "format": "wav"]]
        // OpenRouter takes a two-letter code, so "en-GB" is sent as "en".
        if let code = SpeechModel.engineLanguage(language) { body["language"] = code }
        var terms: [String] = []
        for term in vocabulary.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !term.isEmpty && terms.count < 100 {
            guard ("Expected vocabulary: " + (terms + [term]).joined(separator: ", ")).count <= 600 else { continue }
            terms.append(term)
        }
        if !terms.isEmpty { body["prompt"] = "Expected vocabulary: " + terms.joined(separator: ", ") }
        let timeout = 60 + Double(wav.count) / 320_000 // one extra second per 10 s of 16 kHz audio
        return try Self.decode(Transcript.self, from: try await call("audio/transcriptions", body: body, timeout: timeout)).text
    }

    /// One chat turn: system instructions plus a user message.
    public func chat(model: String, system: String, user: String, timeout: TimeInterval) async throws -> String {
        let body: [String: Any] = [
            "model": model, "stream": false, "temperature": 0.3,
            "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
        ]
        let answer = try Self.decode(Chat.self, from: try await call("chat/completions", body: body, timeout: timeout))
        guard let content = answer.choices.first?.message.content else {
            throw OpenRouterError.failed("OpenRouter sent an empty answer")
        }
        return content
    }

    /// Throws when the key is refused.
    public func checkKey() async throws {
        _ = try await call("key", timeout: 15)
    }

    /// Model ids for the two settings lists. Need no key.
    public static func speechModels(session: URLSession = defaultSession) async throws -> [String] {
        try await models("audio/transcriptions/models", session).map(\.id).sorted()
    }

    public static func textModels(session: URLSession = defaultSession) async throws -> [String] {
        try await models("models", session)
            .filter { $0.architecture?.outputModalities == ["text"] && !$0.id.hasPrefix("~") && !$0.id.hasSuffix(":batch") }
            .map(\.id).sorted()
    }

    /// 16 kHz mono 16-bit PCM WAV from samples in -1...1. Out-of-range values are clipped, NaN becomes silence.
    public static func wav(from samples: [Float]) -> Data {
        func bytes<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let pcm = samples.map { $0.isNaN ? Int16(0) : Int16(min(max($0, -1), 1) * 32_767) }.withUnsafeBufferPointer { Data(buffer: $0) }
        var header = Data("RIFF".utf8)
        header += bytes(UInt32(truncatingIfNeeded: 36 + pcm.count))
        header += Data("WAVEfmt ".utf8)
        header += bytes(UInt32(16)) + bytes(UInt16(1)) + bytes(UInt16(1))
        header += bytes(UInt32(16_000)) + bytes(UInt32(32_000)) + bytes(UInt16(2)) + bytes(UInt16(16))
        header += Data("data".utf8) + bytes(UInt32(truncatingIfNeeded: pcm.count))
        return header + pcm
    }

    private func call(_ path: String, body: [String: Any]? = nil, timeout: TimeInterval = 30) async throws -> Data {
        var request = URLRequest(url: Self.api.appending(path: path), timeoutInterval: timeout)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return try await Self.perform(request, key: key, session: session)
    }

    private static func models(_ path: String, _ session: URLSession) async throws -> [Model] {
        let request = URLRequest(url: api.appending(path: path), timeoutInterval: 30)
        return try decode(ModelList.self, from: try await perform(request, key: "", session: session)).data
    }

    private static func perform(_ request: URLRequest, key: String, session: URLSession) async throws -> Data {
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .timedOut: throw OpenRouterError.timedOut
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
                 .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff:
                throw OpenRouterError.offline
            default: throw mapped(status: 0, message: error.localizedDescription, key: key)
            }
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // OpenRouter can send an error object with status 200, so the body is checked too. Read leniently:
        // a non-numeric code must not hide the error, and a body code must not override a real HTTP status.
        let failure = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? [String: Any]
        if failure != nil || !(200..<300).contains(status) {
            let code = (200..<300).contains(status) ? failure?["code"] as? Int ?? status : status
            throw mapped(status: code, message: failure?["message"] as? String, key: key)
        }
        return data
    }

    private static func mapped(status: Int, message: String?, key: String) -> OpenRouterError {
        let text = message.map { key.isEmpty ? $0 : $0.replacingOccurrences(of: key, with: "…") } ?? "OpenRouter error \(status)"
        switch status {
        case 401: return .badKey      // 403 is a block, a missing right or a used-up limit, and says which
        case 402: return .noCredit
        case 429: return .rateLimited
        case 413: return .tooLarge
        default: return .failed(String(text.prefix(120)))
        }
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let value = try? decoder.decode(type, from: data) else {
            throw OpenRouterError.failed("OpenRouter sent an unreadable answer")
        }
        return value
    }

    struct Transcript: Decodable { let text: String }
    struct Chat: Decodable {
        struct Choice: Decodable { struct Message: Decodable { let content: String? }; let message: Message }
        let choices: [Choice]
    }
    struct ModelList: Decodable { let data: [Model] }
    struct Model: Decodable {
        struct Architecture: Decodable { let outputModalities: [String]? }
        let id: String
        let architecture: Architecture?
    }
}

public enum OpenRouterError: LocalizedError, Equatable {
    case badKey, noCredit, rateLimited, tooLarge, offline, timedOut, failed(String)

    public var errorDescription: String? {
        switch self {
        case .badKey: "OpenRouter didn't accept the API key"
        case .noCredit: "OpenRouter has no credit left"
        case .rateLimited: "OpenRouter is busy. Try again in a moment"
        case .tooLarge: "The recording is too long for OpenRouter"
        case .offline: "Can't reach OpenRouter. Check your internet connection"
        case .timedOut: "OpenRouter took too long to answer"
        case .failed(let message): message
        }
    }
}
