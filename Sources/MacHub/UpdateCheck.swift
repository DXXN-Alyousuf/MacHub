import AppKit
import Observation

/// Asks GitHub once a day for the release list and says so when a newer version is out. It installs one only after a click.
@MainActor @Observable final class UpdateCheck {
    static let shared = UpdateCheck()

    struct Release: Equatable {
        var version: String, page: URL
        /// Without Mac Hub's signature, a new version can only be put in by hand.
        var signed = true
    }

    /// Remembered, so the menu still says it after a restart.
    private(set) var available = remembered(UserDefaults.standard.stringArray(forKey: "updateFound"), current: AppVersion.short) {
        didSet {
            UserDefaults.standard.set(available.map { [$0.version, $0.page.absoluteString] }, forKey: "updateFound")
            StatusMenu.shared.updateIcon()
        }
    }
    private(set) var status = ""
    private(set) var installing = false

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

    /// "v2.0.0-beta.1" → "2" and "beta.1", because 2.0.0 is the same as 2.0. "4.B1", the first beta of 4.0 → "4" and "B1". nil when it isn't a version.
    nonisolated private static func parts(_ text: String) -> (core: String, pre: String)? {
        text.wholeMatch(of: #/v?(\d+(?:\.\d+)*?)(?:\.0+)*(?:-(.+)|\.(B\d+))?/#).map { (String($0.1), String($0.2 ?? $0.3 ?? "")) }
    }

    nonisolated static func isBeta(_ version: String) -> Bool { parts(version)?.pre.isEmpty == false }

    nonisolated static func remembered(_ saved: [String]?, current: String) -> Release? {
        guard let saved, saved.count == 2, isNewer(saved[0], than: current), let page = URL(string: saved[1]),
              page.scheme == "https", page.host == "github.com" else { return nil }
        return Release(version: saved[0], page: page)
    }

    /// The highest non-draft release newer than `current` that has a download. Prereleases count only when `current` is one itself, or with `betas`.
    nonisolated static func newest(in data: Data, current: String, betas: Bool = false) -> Release? {
        struct File: Decodable { var name: String }
        struct Item: Decodable { var tag_name: String; var html_url: String; var draft: Bool; var prerelease: Bool; var assets: [File]? }
        let items = (try? JSONDecoder().decode([Item].self, from: data)) ?? []
        return items.compactMap { item in
            let version = String(item.tag_name.drop { $0 == "v" }), files = item.assets.map { Set($0.map(\.name)) }, image = "MacHub-\(version).dmg"
            guard !item.draft, betas || isBeta(current) || !item.prerelease, isNewer(version, than: current), files?.contains(image) ?? true,
                  let page = URL(string: item.html_url), page.scheme == "https", page.host == "github.com" else { return nil }
            return Release(version: version, page: page, signed: files?.contains(image + ".sig") ?? true)
        }.max { isNewer($1.version, than: $0.version) }
    }

    /// Looks now, and keeps looking while Mac Hub stays open. The timer only asks whether a day has passed.
    func start() {
        if UserDefaults.standard.string(forKey: "updateInstalled") == AppVersion.short { Toast.show("Mac Hub \(AppVersion.short) is installed") }
        UserDefaults.standard.removeObject(forKey: "updateInstalled")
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
        do {
            available = Self.newest(in: try await list(), current: AppVersion.short)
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

    private func list() async throws -> Data {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/DXXN-Alyousuf/MacHub/releases?per_page=20")!, timeoutInterval: 10)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let session = URLSession(configuration: Updater.connection)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    /// The button in Settings, for people with a finished version: finds the newest beta, asks once, and puts it in.
    func updateToBeta() async {
        guard !installing else { return }
        status = "Looking for a beta…"
        guard let data = try? await list() else { return status = "Couldn't check for updates" }
        guard let beta = Self.newest(in: data, current: AppVersion.short, betas: true), Self.isBeta(beta.version) else {
            available = Self.newest(in: data, current: AppVersion.short)
            return status = available.map { "There is no newer beta, but version \($0.version) is available" } ?? "There is no newer beta right now"
        }
        status = "Beta \(beta.version) is available"
        let ask = NSAlert()
        ask.messageText = "Update to Mac Hub \(beta.version)?"
        ask.informativeText = "This is a test version: it has the newest features, and some of them may not work well yet. Your settings stay. "
            + (beta.signed ? "After it you get every new beta, and the finished version when it is out." : "This one has to be installed by hand: download it from its page, quit Mac Hub and drag the new one to Applications.")
        ask.addButton(withTitle: beta.signed ? "Update to Beta" : "Open Release Page")
        ask.addButton(withTitle: "Cancel")
        guard ask.runModal() == .alertFirstButtonReturn else { return }
        guard beta.signed else { NSWorkspace.shared.open(beta.page); return }
        available = beta
        await install()
    }

    /// After a failed check: due again in an hour.
    nonisolated static func retryMark(_ now: Date = Date()) -> Date { now.addingTimeInterval(-82_800) }

    /// The one click: downloads the new version, swaps it in and restarts.
    func install() async {
        guard !installing, let version = available?.version else { return }
        guard available?.signed != false else { openPage(); return say("Version \(version) has to be installed by hand. Its page is open", ok: false) }
        let app = Bundle.main.bundleURL
        if let obstacle = Updater.obstacle(at: app) { openPage(); return say(obstacle, ok: false) }
        if let work = Self.unfinished { return say("\(work). Then update", ok: false) }
        installing = true
        defer { installing = false }
        status = "Downloading version \(version)…"
        Toast.show("Downloading Mac Hub \(version)…", working: true)
        do {
            // On the same disk as the app, so the swap is a rename and not a copy.
            let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let new = try await Updater.fetch(version, into: folder)
            if let work = Self.unfinished { return say("\(work). Then update", ok: false) }      // started during the download
            _ = try FileManager.default.replaceItemAt(app, withItemAt: new)
            UserDefaults.standard.set(version, forKey: "updateInstalled")
            status = "Version \(version) is installed. Quit Mac Hub and open it again"      // only seen if the restart fails
            try? FileManager.default.removeItem(at: folder)      // quitting skips the defer
            try? Updater.restart(app)
        } catch { say("Not updated: \(error.localizedDescription)", ok: false) }
    }

    /// What a restart would cut off, or nil.
    static var unfinished: String? {
        if StatusMenu.shared.isDictating { return "Finish the dictation" }
        if ScrollShot.shared.capturing { return "Finish the capture" }
        if AutoClicker.shared.isRunning { return "Stop the auto clicker" }
        if FileDesk.shared.unsaved { return "Save or close the file you are editing" }
        if ActionRunner.jobs > 0 { return "Wait until the running job is done" }
        if Tools.hasTimer { return "Wait for the timer or cancel it" }
        return Tools.awakeOn ? "Turn off Keep Awake" : nil
    }

    private func say(_ text: String, ok: Bool) {
        status = text
        Toast.show(text, ok: ok)
    }

    func openPage() {
        if let page = available?.page { NSWorkspace.shared.open(page) }
    }
}
