import AppKit
import CryptoKit

/// Puts a new version in the place of this one: download, check, swap, restart.
/// The swap is one step at the very end. When anything before it is wrong, the installed app stays as it was.
enum Updater {
    struct Problem: LocalizedError {
        var errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// The public half of the signing key. Only the secret half, which is not in this project, can make an update that fits it.
    /// The app's own code signature can't do this job: it is ad hoc, so anyone can make one with the same name.
    static let key = "ERvM15vA7A6DXiGIP03kVa9hkKZKd0Kh80Q8HG4uJoE="

    /// Made from the version alone, so an answer from the internet can't point the download somewhere else.
    static func address(of version: String) -> URL? {
        guard version.wholeMatch(of: #/[0-9][0-9A-Za-z.\-]{0,40}/#) != nil else { return nil }
        return URL(string: "https://github.com/DXXN-Alyousuf/MacHub/releases/download/v\(version)/MacHub-\(version).dmg")
    }

    /// Why the app at `app` can't be replaced, or nil when it can.
    static func obstacle(at app: URL) -> String? {
        if app.pathExtension != "app" || app.path.contains("/AppTranslocation/") || app.path.hasPrefix("/Volumes/") {
            return "Move Mac Hub to the Applications folder first"
        }
        let files = FileManager.default
        guard files.isWritableFile(atPath: app.path), files.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            return "This user account may not replace Mac Hub"
        }
        return nil
    }

    static func isGenuine(_ image: Data, signature: String, key: String) -> Bool {
        guard let raw = Data(base64Encoded: key), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              let signature = Data(base64Encoded: signature.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return key.isValidSignature(signature, for: image)
    }

    /// Tells GitHub nothing about this Mac: the standard headers hold its system version and languages.
    static var connection: URLSessionConfiguration {
        let settings = URLSessionConfiguration.ephemeral
        settings.httpAdditionalHeaders = ["User-Agent": "MacHub", "Accept-Language": "en"]
        settings.timeoutIntervalForResource = 900
        return settings
    }

    /// Downloads `version` into `folder` and returns the checked new app, ready to be swapped in.
    static func fetch(_ version: String, into folder: URL) async throws -> URL {
        guard let address = address(of: version) else { throw Problem("Version “\(version)” has no download") }
        let session = URLSession(configuration: connection)
        defer { session.finishTasksAndInvalidate() }
        // ponytail: in memory, because the image is 10 MB. Download to a file if it grows past 100.
        func get(_ url: URL) async throws -> Data {
            let (data, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Problem("GitHub doesn't have \(url.lastPathComponent)") }
            return data
        }
        let signature = String(decoding: try await get(address.appendingPathExtension("sig")), as: UTF8.self)
        let image = folder.appendingPathComponent("update.dmg")
        try await get(address).write(to: image)
        return try await OwnThread.run {
            try unpack(image, signature: signature, key: key, version: version, bundleID: Bundle.main.bundleIdentifier ?? "", into: folder)
        }
    }

    /// Nothing in the disk image is opened before its signature is right. The version inside has to be the one that was offered,
    /// or an old version with a good signature could be passed off as a new one.
    static func unpack(_ image: URL, signature: String, key: String, version: String, bundleID: String, into folder: URL) throws -> URL {
        guard isGenuine(try Data(contentsOf: image), signature: signature, key: key) else { throw Problem("The download was not signed by Mac Hub") }
        let disk = folder.appendingPathComponent("disk"), app = folder.appendingPathComponent("Mac Hub.app")
        defer { try? run("/usr/bin/hdiutil", "detach", "-force", disk.path) }
        try run("/usr/bin/hdiutil", "attach", "-nobrowse", "-noautoopen", "-readonly", "-mountpoint", disk.path, image.path)
        try FileManager.default.copyItem(at: disk.appendingPathComponent("Mac Hub.app"), to: app)
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == bundleID, info?["CFBundleShortVersionString"] as? String == version else {
            throw Problem("The download is not Mac Hub \(version)")
        }
        let system = ProcessInfo.processInfo.operatingSystemVersion
        if let needed = info?["LSMinimumSystemVersion"] as? String,
           needed.compare("\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)", options: .numeric) == .orderedDescending {
            throw Problem("Mac Hub \(version) needs macOS \(needed)")
        }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), nil) == errSecSuccess else { throw Problem("The new version is damaged") }
        return app
    }

    /// Starts the app at `app` as soon as this one has quit.
    @MainActor static func restart(_ app: URL) throws {
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        waiter.arguments = ["-c", "while kill -0 \(getpid()) 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$0\"", app.path]
        try waiter.run()
        NSApp.terminate(nil)
    }

    private static func run(_ tool: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Problem("The disk image could not be opened") }
    }
}
