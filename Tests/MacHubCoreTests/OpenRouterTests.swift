import AVFoundation
import Foundation
import Testing
@testable import MacHubCore

/// Answers every request in place of openrouter.ai. Its state is static, which is why the suite is serialized.
final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var reply: (URLRequest, Data) throws -> (Int, Data) = { _, _ in (200, Data("{}".utf8)) }
    nonisolated(unsafe) static var sent: [(request: URLRequest, body: Data)] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body = Self.bodyData(of: request)
        Self.sent.append((request, body))
        do {
            let (status, data) = try Self.reply(request, body)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    /// URLSession moves the body into httpBodyStream before it reaches a URLProtocol.
    static func bodyData(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

private func stubSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    return URLSession(configuration: configuration)
}

/// Sets the next answer and clears the record of sent requests.
private func stub(_ status: Int = 200, _ json: String = "{}", fail: URLError.Code? = nil) {
    StubProtocol.sent = []
    StubProtocol.reply = { _, _ in
        if let fail { throw URLError(fail) }
        return (status, Data(json.utf8))
    }
}

private func jsonBody(_ data: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
}

@Suite(.serialized) struct OpenRouterTests {
    let key = "sk-or-test-1234"
    var client: OpenRouter { OpenRouter(key: key, session: stubSession()) }

    @Test func transcriptionRequestCarriesAudioAndVocabulary() async throws {
        stub(200, #"{"text":"hello there","usage":{}}"#)
        let wav = Data((0..<100).map { UInt8($0) })
        let text = try await client.transcribe(wav: wav, model: "openai/whisper-1", language: "en-GB",
                                               vocabulary: ["Kubernetes", " Spoke ", ""])
        #expect(text == "hello there")

        let sent = try #require(StubProtocol.sent.last)
        #expect(sent.request.url?.absoluteString == "https://openrouter.ai/api/v1/audio/transcriptions")
        #expect(sent.request.httpMethod == "POST")
        #expect(sent.request.value(forHTTPHeaderField: "Authorization") == "Bearer \(key)")
        #expect(sent.request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(sent.request.value(forHTTPHeaderField: "HTTP-Referer") == nil)
        #expect(sent.request.value(forHTTPHeaderField: "X-Title") == nil)

        let body = jsonBody(sent.body)
        #expect(body["model"] as? String == "openai/whisper-1")
        let audio = try #require(body["input_audio"] as? [String: String])
        #expect(audio["format"] == "wav")
        #expect(Data(base64Encoded: audio["data"] ?? "") == wav)
        #expect(body["language"] as? String == "en")
        #expect(body["prompt"] as? String == "Expected vocabulary: Kubernetes, Spoke")
        #expect(body["keyterms"] == nil)
    }

    @Test func languageIsSentAsTwoLetterCodeOrLeftOut() async throws {
        let cases: [(String?, String?)] = [("en-GB", "en"), ("de", "de"), ("auto", nil), (nil, nil)]
        for (language, sentAs) in cases {
            stub(200, #"{"text":""}"#)
            _ = try await client.transcribe(wav: Data(), model: "m", language: language, vocabulary: [])
            let sent = try #require(StubProtocol.sent.last)
            let body = jsonBody(sent.body)
            #expect(body["language"] as? String == sentAs)
            #expect(body["prompt"] == nil)
        }
    }

    @Test func vocabularyIsCappedAt100TermsAnd600Characters() async throws {
        stub(200, #"{"text":""}"#)
        _ = try await client.transcribe(wav: Data(), model: "m", language: nil, vocabulary: Array(repeating: "a", count: 150))
        let first = jsonBody(try #require(StubProtocol.sent.last).body)
        let prompt = try #require(first["prompt"] as? String)
        #expect(prompt.split(separator: ",").count == 100)

        stub(200, #"{"text":""}"#)
        _ = try await client.transcribe(wav: Data(), model: "m", language: nil, vocabulary: (1...150).map { "term\($0)" })
        let second = jsonBody(try #require(StubProtocol.sent.last).body)
        let long = try #require(second["prompt"] as? String)
        #expect(long.count <= 600)
    }

    @Test func chatSendsSystemAndUserAndReturnsAnswer() async throws {
        stub(200, #"{"choices":[{"message":{"role":"assistant","content":"Fixed text."}}]}"#)
        let reply = try await client.chat(model: "google/gemma", system: "Fix spelling", user: "hi wrld", timeout: 20)
        #expect(reply == "Fixed text.")

        let sent = try #require(StubProtocol.sent.last)
        #expect(sent.request.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
        #expect(sent.request.httpMethod == "POST")
        #expect(sent.request.timeoutInterval == 20)
        #expect(sent.request.value(forHTTPHeaderField: "Authorization") == "Bearer \(key)")
        #expect(sent.request.value(forHTTPHeaderField: "HTTP-Referer") == nil)
        #expect(sent.request.value(forHTTPHeaderField: "X-Title") == nil)

        let body = jsonBody(sent.body)
        #expect(body["model"] as? String == "google/gemma")
        #expect(body["stream"] as? Bool == false)
        #expect(body["temperature"] as? Double == 0.3)
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages == [["role": "system", "content": "Fix spelling"], ["role": "user", "content": "hi wrld"]])
    }

    @Test func checkKeyUsesGetWithTheKey() async throws {
        stub(200, "{}")
        try await client.checkKey()
        let sent = try #require(StubProtocol.sent.last)
        #expect(sent.request.url?.absoluteString == "https://openrouter.ai/api/v1/key")
        #expect(sent.request.httpMethod == "GET")
        #expect(sent.request.value(forHTTPHeaderField: "Authorization") == "Bearer \(key)")
    }

    @Test(arguments: [
        (401, OpenRouterError.badKey), (403, .failed("OpenRouter error 403")), (402, .noCredit), (429, .rateLimited),
        (413, .tooLarge), (500, .failed("OpenRouter error 500")),
    ])
    func statusCodesMapToErrors(status: Int, expected: OpenRouterError) async {
        stub(status, "{}")
        await #expect(throws: expected) { try await client.checkKey() }
    }

    @Test func aRefusalSaysWhy() async {
        stub(403, #"{"error":{"code":403,"message":"Key limit exceeded"}}"#)
        await #expect(throws: OpenRouterError.failed("Key limit exceeded")) { try await client.checkKey() }
    }

    @Test(arguments: [
        (URLError.Code.timedOut, OpenRouterError.timedOut),
        (.notConnectedToInternet, .offline),
        (.cannotConnectToHost, .offline),
        (.cannotFindHost, .offline),
    ])
    func urlErrorsMapToErrors(code: URLError.Code, expected: OpenRouterError) async {
        stub(fail: code)
        await #expect(throws: expected) { try await client.checkKey() }
    }

    @Test func cancelledRequestsRethrowCancellation() async {
        stub(fail: .cancelled)
        await #expect(throws: CancellationError.self) { try await client.checkKey() }
    }

    @Test func errorObjectWithStatus200Throws() async {
        stub(200, #"{"error":{"code":402,"message":"Insufficient credits"}}"#)
        await #expect(throws: OpenRouterError.noCredit) { try await client.chat(model: "m", system: "", user: "", timeout: 5) }

        stub(200, #"{"error":{"code":"some_string","message":"Nope"}}"#)
        await #expect(throws: OpenRouterError.failed("Nope")) { try await client.checkKey() }

        stub(200, #"{"error":{"message":"Model is down"}}"#)
        await #expect(throws: OpenRouterError.failed("Model is down")) { try await client.chat(model: "m", system: "", user: "", timeout: 5) }
    }

    @Test func nullContentThrows() async {
        stub(200, #"{"choices":[{"message":{"content":null}}]}"#)
        await #expect(throws: OpenRouterError.failed("OpenRouter sent an empty answer")) {
            try await client.chat(model: "m", system: "", user: "", timeout: 5)
        }
    }

    @Test func keyIsNeverInAnErrorMessage() async {
        stub(500, #"{"error":{"code":500,"message":"Upstream rejected sk-or-test-1234 and more"}}"#)
        await #expect(throws: OpenRouterError.failed("Upstream rejected … and more")) { try await client.checkKey() }
    }

    @Test func longServerMessagesAreCutTo120Characters() async {
        let long = String(repeating: "a", count: 200)
        stub(500, "{\"error\":{\"message\":\"\(long)\"}}")
        await #expect(throws: OpenRouterError.failed(String(repeating: "a", count: 120))) { try await client.checkKey() }
    }

    @Test func textModelsKeepTextOutputsOnlySortedByID() async throws {
        stub(200, #"""
        {"data":[
          {"id":"z/text","architecture":{"input_modalities":["text"],"output_modalities":["text"]}},
          {"id":"a/image","architecture":{"input_modalities":["text"],"output_modalities":["image"]}},
          {"id":"m/both","architecture":{"input_modalities":["text"],"output_modalities":["text","image"]}},
          {"id":"~anthropic/latest","architecture":{"input_modalities":["text"],"output_modalities":["text"]}},
          {"id":"b/batch:batch","architecture":{"input_modalities":["text"],"output_modalities":["text"]}},
          {"id":"c/none"},
          {"id":"b/text","architecture":{"input_modalities":["text"],"output_modalities":["text"]}}
        ]}
        """#)
        let models = try await OpenRouter.textModels(session: stubSession())
        #expect(models == ["b/text", "z/text"])
        #expect(StubProtocol.sent.last?.request.url?.absoluteString == "https://openrouter.ai/api/v1/models")
        #expect(StubProtocol.sent.last?.request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func speechModelsNeedNoKeyAndAreSorted() async throws {
        stub(200, #"{"data":[{"id":"openai/whisper-1"},{"id":"deepgram/nova"}]}"#)
        let models = try await OpenRouter.speechModels(session: stubSession())
        #expect(models == ["deepgram/nova", "openai/whisper-1"])
        #expect(StubProtocol.sent.last?.request.url?.absoluteString == "https://openrouter.ai/api/v1/audio/transcriptions/models")
        #expect(StubProtocol.sent.last?.request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func wavIsReadableClippedAndSilentForNaN() throws {
        let samples: [Float] = [0, 0.5, -0.5, 2, -2, .nan] + Array(repeating: 0.25, count: 9_994)
        let url = FileManager.default.temporaryDirectory.appending(path: "openrouter-\(UUID().uuidString).wav")
        try OpenRouter.wav(from: samples).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let file = try AVAudioFile(forReading: url)
        #expect(file.processingFormat.sampleRate == 16_000)
        #expect(file.processingFormat.channelCount == 1)
        #expect(file.length == 10_000)

        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 10_000))
        try file.read(into: buffer)
        let values = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        #expect(abs(values[1] - 0.5) < 0.001)
        #expect(abs(values[2] + 0.5) < 0.001)
        #expect(abs(values[3] - 1) < 0.001)
        #expect(abs(values[4] + 1) < 0.001)
        #expect(values[5] == 0)
    }
}

@Test func tidyingWorksForLanguagesWithoutSpacesOrWithOtherQuestionMarks() async throws {
    let arabic = "هل يمكنك إرسال التقرير غدا صباحا؟"
    let arabicEdited = "هل يمكنك إرسال التقرير غداً صباحاً؟"
    #expect(try await TranscriptPolisher.polish(arabic.replacingOccurrences(of: "؟", with: "?"), system: "") { _, _, _ in arabicEdited } == arabicEdited)
    let japanese = "えーと明日の会議は午後三時から始まりますので資料を準備してください"
    let japaneseEdited = "明日の会議は午後3時から始まりますので、資料を準備してください。"
    #expect(TranscriptPolisher.words(japanese).count >= TranscriptPolisher.minimumWords)
    #expect(try await TranscriptPolisher.polish(japanese, system: "") { _, _, _ in japaneseEdited } == japaneseEdited)
    #expect(try await TranscriptPolisher.polish(japanese, system: "") { _, _, _ in "はい" } == nil)      // an answer, not an edit
    #expect(TranscriptPolisher.words("Please send it to internationalization@example.com") == ["Please", "send", "it", "to", "internationalization@example.com"])
}
