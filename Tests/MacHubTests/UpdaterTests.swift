import CryptoKit
import Foundation
import Testing
@testable import MacHub

@Test func onlyAnUntouchedImageSignedWithTheKeyIsGenuine() throws {
    let mine = Curve25519.Signing.PrivateKey(), key = mine.publicKey.rawRepresentation.base64EncodedString()
    let image = Data("a disk image".utf8), signature = try mine.signature(for: image).base64EncodedString()
    #expect(Updater.isGenuine(image, signature: signature + "\n", key: key))
    #expect(!Updater.isGenuine(image + Data([0]), signature: signature, key: key))
    #expect(!Updater.isGenuine(image, signature: try Curve25519.Signing.PrivateKey().signature(for: image).base64EncodedString(), key: key))
    for text in ["", "Not Found", key] { #expect(!Updater.isGenuine(image, signature: text, key: key)) }
    #expect(!Updater.isGenuine(image, signature: signature, key: ""))
    #expect(Data(base64Encoded: Updater.key)?.count == 32)
}

@Test func updatesComeOnlyFromTheReleasePage() {
    #expect(Updater.address(of: "2.1.0-beta.1")?.absoluteString
            == "https://github.com/DXXN-Alyousuf/MacHub/releases/download/v2.1.0-beta.1/MacHub-2.1.0-beta.1.dmg")
    for text in ["", "latest", "2.1/../../../other", "2.1?x", "2.1#x", "2.1 0", "2.1%2F"] { #expect(Updater.address(of: text) == nil) }
}

@Test func anAppThatCannotBeReplacedSaysWhy() throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString), app = folder.appendingPathComponent("Mac Hub.app")
    try files.createDirectory(at: app, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: folder) }
    #expect(Updater.obstacle(at: app) == nil)
    try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
    #expect(Updater.obstacle(at: app) != nil)
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    for path in ["/Volumes/Mac Hub/Mac Hub.app", "/private/var/folders/x/T/AppTranslocation/1/d/Mac Hub.app", "/usr/local/bin"] {
        #expect(Updater.obstacle(at: URL(fileURLWithPath: path)) != nil)
    }
}

struct Offer: Sendable, CustomTestStringConvertible {
    var testDescription: String
    var id = "test.hub", version = "2.1.0", system = "14.0", ownKey = true, damaged = false, good = false
}

/// With real disk images, because the order of the checks is what keeps a bad one out.
@Test(arguments: [
    Offer(testDescription: "the offered version", good: true),
    Offer(testDescription: "an old version passed off as new", version: "2.0.0"),
    Offer(testDescription: "another app", id: "another.app"),
    Offer(testDescription: "needs a newer macOS", system: "99.0"),
    Offer(testDescription: "changed after signing", damaged: true),
    Offer(testDescription: "someone else's key", ownKey: false),
])
func onlyTheOfferedVersionOfMacHubIsUnpacked(offer: Offer) throws {
    let files = FileManager.default, key = Curve25519.Signing.PrivateKey()
    let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString), source = folder.appendingPathComponent("source")
    defer { try? files.removeItem(at: folder) }
    func run(_ tool: String, _ arguments: String...) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        try #require(p.terminationStatus == 0)
    }
    let contents = source.appendingPathComponent("Mac Hub.app/Contents")
    try files.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
    try files.copyItem(atPath: "/usr/bin/true", toPath: contents.path + "/MacOS/MacHub")
    let info = ["CFBundleIdentifier": offer.id, "CFBundleShortVersionString": offer.version, "CFBundleExecutable": "MacHub",
                "CFBundlePackageType": "APPL", "LSMinimumSystemVersion": offer.system]
    try (info as NSDictionary).write(to: contents.appendingPathComponent("Info.plist"))
    try run("/usr/bin/codesign", "--force", "--sign", "-", source.path + "/Mac Hub.app")
    if offer.damaged { try Data("x".utf8).write(to: contents.appendingPathComponent("extra")) }
    let image = folder.appendingPathComponent("update.dmg")
    try run("/usr/bin/hdiutil", "makehybrid", "-hfs", "-o", image.path, source.path)      // unlike "create", it mounts nothing
    let signature = try (offer.ownKey ? key : Curve25519.Signing.PrivateKey()).signature(for: Data(contentsOf: image)).base64EncodedString()
    func unpack() throws -> URL {
        try Updater.unpack(image, signature: signature, key: key.publicKey.rawRepresentation.base64EncodedString(),
                           version: "2.1.0", bundleID: "test.hub", into: folder)
    }
    if offer.good { #expect(files.fileExists(atPath: try unpack().path + "/Contents/MacOS/MacHub")) }
    else { #expect(throws: Updater.Problem.self) { try unpack() } }
    #expect((try? files.contentsOfDirectory(atPath: folder.path + "/disk"))?.isEmpty != false)      // ejected again
}
