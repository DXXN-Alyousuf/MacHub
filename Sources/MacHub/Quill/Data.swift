import Foundation
import MacHubCore

struct HistoryItem: Codable, Identifiable {
    var id = UUID()
    var date: Date
    var raw: String
    var text: String
    var app: String
    var model: String
    var duration: Double

    var words: Int { text.split(whereSeparator: \.isWhitespace).count }
    var cleanedWords: Int { max(0, raw.split(whereSeparator: \.isWhitespace).count - words) }
}

/// Vocabulary and history, kept in ~/Library/Application Support/Quill/data.json.
@MainActor
final class DataStore {
    static let shared = DataStore()
    private struct File: Codable { var vocabulary: [VocabularyEntry] = []; var history: [HistoryItem] = [] }
    private let url: URL
    var vocabulary: [VocabularyEntry] { didSet { save() } }
    var history: [HistoryItem] { didSet { save() } }

    private init() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Quill")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appending(path: "data.json")
        let file = (try? JSONDecoder().decode(File.self, from: Data(contentsOf: url))) ?? File()
        vocabulary = file.vocabulary
        history = file.history
    }

    func add(_ item: HistoryItem) {
        history.insert(item, at: 0)
        if history.count > 1000 { history.removeLast(history.count - 1000) }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(File(vocabulary: vocabulary, history: history)).write(to: url, options: .atomic)
    }
}
