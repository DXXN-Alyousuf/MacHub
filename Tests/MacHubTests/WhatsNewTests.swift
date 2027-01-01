import Foundation
import Testing
@testable import MacHub

@Test func theRoadmapFileFillsTheWhatsNewPage() throws {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../ROADMAP.md")
    let text = try String(contentsOf: file, encoding: .utf8)
    let releases = Release.parse(text)
    #expect(releases.filter(\.isPlanned).map(\.title) == ["Planned"])
    #expect(releases.allSatisfy { !$0.items.isEmpty })
    // Every line of the file with a box arrives, with its state.
    let items = releases.flatMap(\.items)
    #expect(items.filter { $0.done && !$0.isDetail }.count == text.components(separatedBy: "\n- [x] ").count - 1)
    #expect(items.filter { !$0.done }.count == text.components(separatedBy: "\n- [ ] ").count - 1)
    // The version being built has its own entry, first among the versions.
    let plist = try Data(contentsOf: file.deletingLastPathComponent().appendingPathComponent("Resources/Info.plist"))
    let info = try #require(try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any])
    let version = try #require(info["CFBundleShortVersionString"] as? String)
    #expect(try #require(releases.first { !$0.isPlanned }).covers(version))
}

@Test func aReleaseCoversItsOwnVersions() {
    #expect(Release(title: "2.0 (beta)").covers("2.0.0-beta.4") && Release(title: "1.4.2").covers("1.4.2"))
    #expect(Release(title: "4 (beta)").covers("4.B1") && Release(title: "3.0").covers("3.0") && !Release(title: "3.0").covers("3.1"))
    #expect(!Release(title: "1.4").covers("1.40.0") && !Release(title: "1.4.2").covers("1.4.1"))
}
