import AppKit
import Observation

@Observable
final class ConfigStore {
    static let shared = ConfigStore()

    var config = Config(wheels: [])
    var lastError: String?
    var message: String?
    var enabled: Bool {
        didSet { UserDefaults.standard.set(enabled, forKey: "enabled"); MainActor.assumeIsolated { KeysAlone.shared.update() } }
    }
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var knownModDate: Date?
    /// The file on disk couldn't be read, so save() must keep a copy before replacing it.
    @ObservationIgnored private var unreadable = false
    /// Wheels whose new name clashes with another wheel's, with the name other wheels still include them by.
    @ObservationIgnored private var includedAs: [UUID: String] = [:]

    let url: URL
    @ObservationIgnored private let usedByMacOS: (Combo) -> Bool
    @ObservationIgnored private let usedByShortcut: (Combo) -> Bool

    init(folder: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Spoke", isDirectory: true), usedByMacOS: @escaping (Combo) -> Bool = \.usedByMacOS,
         usedByShortcut: @escaping (Combo) -> Bool = { keys in MainActor.assumeIsolated { Shortcut.holder(of: keys, besides: .finder) != nil } }) {
        self.usedByMacOS = usedByMacOS
        self.usedByShortcut = usedByShortcut
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appendingPathComponent("wheels.json")
        enabled = UserDefaults.standard.object(forKey: "enabled") as? Bool ?? true
    }

    var scale: Double { config.wheelScale ?? 1 }
    var shelfOn: Bool { config.shelfEnabled ?? true }
    var hapticsOn: Bool { config.haptics ?? true }

    private var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return e
    }

    private func modDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    func load() {
        unreadable = false
        if !FileManager.default.fileExists(atPath: url.path) {
            config = .sample
            save()
            return
        }
        do {
            let data = try Data(contentsOf: url)
            var cfg = try JSONDecoder().decode(Config.self, from: data)
            let old = cfg.schema ?? 1
            // The old default never arrives when macOS switches the keyboard language with it. Keys that the user gave to something else stay there;
            // then Settings says what is wrong with the old ones.
            let new = Config.sample.finderHotkey
            let deaf = cfg.finderHotkey == Config.oldHotkey && Config.oldHotkey.combo.map(usedByMacOS) == true && new?.combo.map(usedByShortcut) == false
            if deaf { cfg.finderHotkey = new }
            if old >= 3, old < Config.currentSchema {
                // Same layout, newer defaults: keep the user's wheels and add the tool wheels.
                try? FileManager.default.copyItem(at: url, to: url.appendingPathExtension("schema\(old).bak"))
                // Only the wheels newer than the file, so deleted ones don't come back.
                let missing = (old < 5 ? Config.addedWheels : []) + (old < 6 ? [Config.clipboardWheel] : []) + (old < 7 ? [Config.imagesWheel] : [])
                for (name, new) in [("Tools", Config.newTools(since: old)), ("Images", [Config.editBackground]), ("Actions", [Config.viewAndEdit])] {
                    guard let i = cfg.wheels.firstIndex(where: { $0.name == name }) else { continue }
                    cfg.wheels[i].wedges += new.filter { new in !cfg.wheels[i].wedges.contains { $0.params?["name"] == new.params?["name"] } }
                }
                for w in missing where !cfg.wheels.contains(where: { $0.name == w.name }) { cfg.wheels.append(w) }
                if old < 8 {
                    cfg.keysAlone = Config.sample.keysAlone
                    // There are more formats now. A number that the user chose stays.
                    for i in cfg.wheels.indices where cfg.wheels[i].wedges.map(\.signature) == Config.oldMoreFormats.map(\.signature) { cfg.wheels[i].wedges = Config.moreFormatsWheel.wedges }
                }
                cfg.schema = Config.currentSchema
                config = cfg
                save()
                return
            }
            if old < Config.currentSchema {
                // Older layout: keep a backup, install the new default wheels.
                let backup = url.deletingLastPathComponent().appendingPathComponent("wheels.v\(old).json")
                try? FileManager.default.removeItem(at: backup)
                try? FileManager.default.copyItem(at: url, to: backup)
                cfg = .sample
                config = cfg
                save()
                message = "Wheels were reset for the new single-ring layout. Your old file is saved next to wheels.json as wheels.v\(old).json."
                return
            }
            config = cfg
            lastError = nil
            if deaf { return save() }
        } catch {
            unreadable = true
            lastError = "wheels.json wasn't loaded: \(error.localizedDescription)"
            // At launch there are no wheels yet. A failed reload keeps the ones in use.
            if config.wheels.isEmpty { config = .sample }
        }
        knownModDate = modDate()
        onChange?()
    }

    func save() {
        do {
            if unreadable, FileManager.default.fileExists(atPath: url.path) {
                let copy = Converter.uniqueURL(dir: url.deletingLastPathComponent(), base: "wheels (unreadable)", ext: "json")
                try FileManager.default.copyItem(at: url, to: copy)
                message = "Your old wheels.json is saved next to it as \(copy.lastPathComponent)."
            }
            unreadable = false
            try encoder.encode(config).write(to: url, options: .atomic)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        knownModDate = modDate()
        onChange?()
    }

    /// No background timer: the file is re-read lazily when a wheel is about to open.
    func reloadIfChanged() {
        if let d = modDate(), d != knownModDate { load() }
    }

    /// The name other wheels include this one by.
    func includeName(_ wheel: Wheel) -> String { includedAs[wheel.id] ?? wheel.name }

    /// Renames a wheel and keeps it in the wheels that include it by name.
    func rename(_ id: UUID, to name: String) {
        guard let i = config.wheels.firstIndex(where: { $0.id == id }) else { return }
        var wheels = config.wheels
        includedAs = includedAs.filter { entry in wheels.contains { $0.id == entry.key } }
        // Of two wheels with the same name, only the first is included.
        if wheels.first(where: { includeName($0) == includeName(wheels[i]) })?.id == id { includedAs[id] = includeName(wheels[i]) }
        wheels[i].name = name

        // Names can clash, for example halfway through typing. Those wheels keep their old include name until the clash is over,
        // and until then nothing else can take that name.
        var ready = wheels.filter { w in includedAs[w.id] != nil && !wheels.contains { $0.id != w.id && $0.name == w.name } }
        while let blocked = ready.firstIndex(where: { w in
            includedAs.contains { entry in entry.key != w.id && entry.value == w.name && !ready.contains { $0.id == entry.key } }
        }) { ready.remove(at: blocked) }
        let renamed = Dictionary(ready.map { (includeName($0), $0.name) }, uniquingKeysWith: { first, _ in first })
        for w in ready { includedAs[w.id] = nil }
        for j in wheels.indices { wheels[j].include = wheels[j].include?.map { renamed[$0] ?? $0 } }
        config.wheels = wheels
    }

    // MARK: Import / export

    func export(_ wheel: Wheel, to dest: URL) throws {
        try encoder.encode(wheel).write(to: dest, options: .atomic)
    }

    /// Accepts a single wheel, an array of wheels, or a full config file.
    func importWheels(from src: URL) throws -> Int {
        let data = try Data(contentsOf: src)
        let dec = JSONDecoder()
        var incoming: [Wheel]
        if let w = try? dec.decode(Wheel.self, from: data) { incoming = [w] }
        else if let ws = try? dec.decode([Wheel].self, from: data) { incoming = ws }
        else { incoming = try dec.decode(Config.self, from: data).wheels }
        for i in incoming.indices { incoming[i].id = UUID() }
        config.wheels.append(contentsOf: incoming)
        save()
        return incoming.count
    }

    // MARK: Resolving wheels for a set of files

    private func expand(_ wedges: [Wedge], avail: [String], allImages: Bool) -> [Wedge] {
        var out: [Wedge] = []
        for w in wedges {
            switch w.type {
            case "autoConvert":
                let limit = Int(w.params?["limit"] ?? "") ?? 12
                let offset = Int(w.params?["offset"] ?? "") ?? 0
                out += avail.dropFirst(offset).prefix(limit).map { Wedge(type: "format", params: ["to": $0]) }
            case "format":
                if avail.contains(Converter.normalize(w.params?["to"] ?? "")) { out.append(w) }
            case "action" where Wedge.imageActions.contains(w.params?["name"] ?? ""):
                if allImages { out.append(w) }
            default:
                out.append(w)
            }
        }
        return out
    }

    /// Adapts conversions to the files, then wraps `include`d wheels as outer rings.
    func resolved(_ wheel: Wheel, urls: [URL]) -> Wheel {
        let avail = Converter.commonTargets(for: urls)
        var out = wheel
        let allImages = !urls.isEmpty && urls.allSatisfy { Converter.kind(of: $0) == .image }
        out.wedges = expand(wheel.wedges, avail: avail, allImages: allImages)
        out.extraRings = []
        for n in wheel.include ?? [] {
            if let other = config.wheels.first(where: { includeName($0) == n && $0.id != wheel.id }) {
                out.extraRings.append(expand(other.wedges, avail: avail, allImages: allImages))
            }
        }
        return out
    }

    /// Resolved wheels with nothing to show dropped, and duplicates removed.
    /// (So a Convert wheel with no possible conversions collapses into the Actions wheel.)
    func candidates(flags: NSEvent.ModifierFlags?, urls: [URL]) -> [Wheel] {
        var seen = Set<String>()
        var out: [Wheel] = []
        for w in config.wheels where flags == nil || w.matches(flags!) {
            // From the hotkey: file wheels when there are files, tool wheels when there are none.
            if flags == nil, w.isToolWheel == !urls.isEmpty { continue }
            let r = resolved(w, urls: urls)
            guard !r.rings.isEmpty, seen.insert(r.signature).inserted else { continue }
            out.append(r)
        }
        return out
    }
}

enum AppVersion {
    static var short: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0" }
    static var label: String { "Version \(short)" }
}
