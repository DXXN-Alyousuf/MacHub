import CryptoKit
import Foundation
import Testing
@testable import MacHub

/// The published beta, signed here with a key made up for this test, goes through everything that 2.1.3 checks before it swaps itself.
@Test func thePublishedBetaCanBeTakenIn() throws {
    let image = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["BETA_DMG"])), key = Curve25519.Signing.PrivateKey()
    let folder = FileManager.default.temporaryDirectory.appending(path: "beta-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = try Updater.unpack(image, signature: try key.signature(for: Data(contentsOf: image)).base64EncodedString(), key: key.publicKey.rawRepresentation.base64EncodedString(),
                                 version: "2.2.0-beta.1", bundleID: "local.machub", into: folder)
    #expect(FileManager.default.isExecutableFile(atPath: app.appending(path: "Contents/MacOS/MacHub").path))
}
