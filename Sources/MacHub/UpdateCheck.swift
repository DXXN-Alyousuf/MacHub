import AppKit
import Observation

/// Asks GitHub once a day for the release list and says so when a newer version is out. Never downloads or installs.
@MainActor @Observable final class UpdateCheck {
    static let shared = UpdateCheck()

    struct Release: Equatable { var version: String; var page: URL }

    /// Remembered, so the menu still says it after a restart.
    private(set) var available = remembered(UserDefaults.standard.stringArray(forKey: "updateFound"), current: AppVersion.short) {
        didSet {
            UserDefaults.standard.set(available.map { [$0.version, $0.page.absoluteString] }, forKey: "updateFound")
            StatusMenu.shared.updateIcon()
        }
    }
    private(set) var status = ""

    var automatic: Bool = UserDefaults.standard.object(forKey: "updateCheck") as? Bool ?? true {
        didSet { UserDefaults.standard.set(automatic, forKey: "updateCheck") }
    }

    /// Semver-style order. A version that can't be read has no order, so it is never newer.
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        guard let x = parts(a), let y = parts(b) else { return false }
        let order = x.core.compare(y.core, options: .numeric)
        if order != .orderedSame { return order == .orderedDescending }
        // A pre-release comes before the same version without one.
        if x.pre.isEmpty || y.pre.isEmpty { return x.pre.isEmpty && !y.pre.isEmpty }
        return x.pre.compare(y.pre, options: .numeric) == .orderedDescending
    }

    /// "v2.0.0-beta.1" → "2" and "beta.1", because 2.0.0 is the same as 2.0. nil when it isn't a version.
    nonisolated private static func parts(_ text: String) -> (core: String, pre: String)? {
        text.wholeMatch(of: #/v?(\d+(?:\.\d+)*?)(?:\.0+)*(?:-(.+))?/#).map { (String($0.1), String($0.2 ?? "")) }
    }

    nonisolated static func remembered(_ saved: [String]?, current: String) -> Release? {
        guard let saved, saved.count == 2, isNewer(saved[0], than: current), let page = URL(string: saved[1]),
              page.scheme == "https", page.host == "github.com" else { return nil }
        return Release(version: saved[0], page: page)
    }

    /// The highest non-draft release newer than `current`. Prereleases count only when `current` is one itself.
    nonisolated static func newest(in data: Data, current: String) -> Release? {
        struct Item: Decodable { var tag_name: String; var html_url: String; var draft: Bool; var prerelease: Bool }
        let items = (try? JSONDecoder().decode([Item].self, from: data)) ?? []
        return items.compactMap { item in
            guard !item.draft, current.contains("-") || !item.prerelease, isNewer(item.tag_name, than: current),
                  let page = URL(string: item.html_url), page.scheme == "https", page.host == "github.com" else { return nil }
            return Release(version: String(item.tag_name.drop { $0 == "v" }), page: page)
        }.max { isNewer($1.version, than: $0.version) }
    }

    /// Looks now, and keeps looking while Mac Hub stays open. The timer only asks whether a day has passed.
    func start() {
        checkIfDue()
        Timer.scheduledTimer(withTimeInterval: 1_800, repeats: true) { _ in
            MainActor.assumeIsolated { UpdateCheck.shared.checkIfDue() }
        }.tolerance = 300
    }

    nonisolated static func isDue(last: Date?, now: Date = Date()) -> Bool { last.map { now.timeIntervalSince($0) >= 86_400 } ?? true }

    func checkIfDue() {
        guard automatic, !Welcome.shared.isOpen else { return }      // not before the guide has said that it looks
        guard Self.isDue(last: UserDefaults.standard.object(forKey: "updateCheckedAt") as? Date) else { return }
        Task { await check() }
    }

    func check(manual: Bool = false) async {
        UserDefaults.standard.set(Date(), forKey: "updateCheckedAt")
        if manual { status = "Checking…" }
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
            UserDefaults.standard.set(Self.retryMark(), forKey: "updateCheckedAt")
        }
    }

    /// After a failed check: due again in an hour.
    nonisolated static func retryMark(_ now: Date = Date()) -> Date { now.addingTimeInterval(-82_800) }

    func openPage() {
        if let page = available?.page { NSWorkspace.shared.open(page) }
    }
}
