import AppKit
import Observation

/// Asks GitHub once a day for the release list and says so when a newer version is out. Never downloads or installs.
@MainActor @Observable final class UpdateCheck {
    static let shared = UpdateCheck()

    struct Release: Equatable { var version: String; var page: URL }

    /// Remembered, so the menu still says it after a restart.
    private(set) var available = remembered(UserDefaults.standard.stringArray(forKey: "updateFound"), current: AppVersion.short) {
        didSet { UserDefaults.standard.set(available.map { [$0.version, $0.page.absoluteString] }, forKey: "updateFound") }
    }
    private(set) var status = ""

    var automatic: Bool = UserDefaults.standard.object(forKey: "updateCheck") as? Bool ?? true {
        didSet { UserDefaults.standard.set(automatic, forKey: "updateCheck") }
    }

    /// Semver-style order. A version that can't be read has no order, so it is never newer.
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        guard let x = Version(a), let y = Version(b) else { return false }
        return y < x
    }

    nonisolated static func remembered(_ saved: [String]?, current: String) -> Release? {
        guard let saved, saved.count == 2, isNewer(saved[0], than: current), let page = URL(string: saved[1]),
              page.scheme == "https", page.host == "github.com" else { return nil }
        return Release(version: saved[0], page: page)
    }

    /// The highest non-draft release newer than `current`. Prereleases count only when `current` is one itself.
    nonisolated static func newest(in data: Data, current: String) -> Release? {
        struct Item: Decodable { var tag_name: String; var html_url: String; var draft: Bool; var prerelease: Bool }
        guard let items = try? JSONDecoder().decode([Item].self, from: data), let now = Version(current) else { return nil }
        var best: (version: Version, release: Release)?
        for item in items where !item.draft && (current.contains("-") || !item.prerelease) {
            guard let v = Version(item.tag_name), now < v, let page = URL(string: item.html_url),
                  page.scheme == "https", page.host == "github.com" else { continue }
            if best == nil || best!.version < v {
                best = (v, Release(version: String(item.tag_name.drop { $0 == "v" }), page: page))
            }
        }
        return best?.release
    }

    func checkIfDue() {
        guard automatic, !Welcome.shared.isOpen else { return }      // not before the guide has said that it looks
        if let at = UserDefaults.standard.object(forKey: "updateCheckedAt") as? Date, Date().timeIntervalSince(at) < 86_400 { return }
        Task { await check() }
    }

    func check(manual: Bool = false) async {
        UserDefaults.standard.set(Date(), forKey: "updateCheckedAt")
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/DXXN-Alyousuf/MacHub/releases?per_page=20")!, timeoutInterval: 10)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("MacHub", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: req)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            available = Self.newest(in: data, current: AppVersion.short)
            status = available.map { "Version \($0.version) is available" } ?? "Mac Hub is up to date"
            if !manual, let version = available?.version, UserDefaults.standard.string(forKey: "updateAnnounced") != version {
                UserDefaults.standard.set(version, forKey: "updateAnnounced")
                Toast.show("Mac Hub \(version) is out. See the menu")
            }
        } catch {
            status = "Couldn't check for updates"
            UserDefaults.standard.set(Date().addingTimeInterval(-82_800), forKey: "updateCheckedAt")   // try again in an hour
        }
    }

    func openPage() {
        if let page = available?.page { NSWorkspace.shared.open(page) }
    }

    /// Dotted numbers, then an optional "-" pre-release tag. A leading "v" is allowed.
    private struct Version: Equatable, Comparable {
        var core: [Int]
        var pre: [String]

        init?(_ text: String) {
            let s = text.hasPrefix("v") ? text.dropFirst() : Substring(text)
            let parts = s.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            let numbers = parts[0].split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            guard !numbers.contains(where: { $0 == nil }) else { return nil }
            core = numbers.map { $0! }
            pre = parts.count > 1 ? parts[1].split(separator: ".", omittingEmptySubsequences: false).map(String.init) : []
        }

        static func < (a: Version, b: Version) -> Bool {
            let n = max(a.core.count, b.core.count)
            let x = a.core + Array(repeating: 0, count: n - a.core.count)
            let y = b.core + Array(repeating: 0, count: n - b.core.count)
            if x != y { return x.lexicographicallyPrecedes(y) }
            // A pre-release sorts before the same version without one.
            if a.pre.isEmpty || b.pre.isEmpty { return !a.pre.isEmpty && b.pre.isEmpty }
            for (p, q) in zip(a.pre, b.pre) where p != q {
                switch (Int(p), Int(q)) {
                case let (m?, k?): return m < k
                case (_?, nil): return true      // numbers before text
                case (nil, _?): return false
                default: return p < q
                }
            }
            return a.pre.count < b.pre.count
        }
    }
}
