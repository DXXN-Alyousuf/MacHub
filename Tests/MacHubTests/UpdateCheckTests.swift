import AppKit
import Testing
@testable import MacHub

@Test func isNewerFollowsSemverOrder() {
    let ordered = [("1.4.2", "2.0.0-beta.1"), ("2.0.0-beta.1", "2.0.0-beta.2"), ("2.0.0-beta.2", "2.0.0-beta.10"),
                   ("2.0.0-beta.10", "2.0.0"), ("2.0.0", "2.0.1"), ("1.9", "1.10"),
                   ("2.0.0-alpha", "2.0.0-beta"), ("2.0.0-beta", "2.0.0-beta.1"), ("2.0.0-1", "2.0.0-alpha"),
                   ("2.1.3", "3.0"), ("2.2.0-beta.5", "3.0"), ("3.0", "3.1"), ("3.9", "4.B1"), ("4.B1", "4.B2"), ("4.B2", "4.B10"), ("4.B10", "4.0"), ("4.B1", "4.1")]
    for (a, b) in ordered {
        #expect(UpdateCheck.isNewer(b, than: a))
        #expect(!UpdateCheck.isNewer(a, than: b))
    }
    #expect(!UpdateCheck.isNewer("v1.4.2", than: "1.4.2") && !UpdateCheck.isNewer("1.4.2", than: "v1.4.2"))
    #expect(!UpdateCheck.isNewer("2.0", than: "2.0.0") && !UpdateCheck.isNewer("2.0.0", than: "2.0"))
    for text in ["latest", "", "4.B", "4.Bx", "B1"] {
        #expect(!UpdateCheck.isNewer(text, than: "1.0.0"))
        #expect(!UpdateCheck.isNewer("1.0.0", than: text))
    }
}

private func page(_ tag: String) -> String { "https://github.com/DXXN-Alyousuf/MacHub/releases/tag/\(tag)" }

private func feed(_ items: [(tag: String, page: String, draft: Bool, pre: Bool)]) -> Data {
    let objects = items.map { ["tag_name": $0.tag, "html_url": $0.page, "draft": $0.draft, "prerelease": $0.pre] as [String: Any] }
    return try! JSONSerialization.data(withJSONObject: objects)
}

@Test func newestSkipsDraftsAndPrereleasesForStableUsers() {
    let data = feed([("v3.0.0", page("v3.0.0"), true, false),
                     ("v2.1.0-beta.1", page("v2.1.0-beta.1"), false, true),
                     ("v2.0.0", page("v2.0.0"), false, false)])
    #expect(UpdateCheck.newest(in: data, current: "1.4.2")
        == UpdateCheck.Release(version: "2.0.0", page: URL(string: page("v2.0.0"))!))
    let onlyBeta = feed([("v2.0.0-beta.1", page("v2.0.0-beta.1"), false, true)])
    #expect(UpdateCheck.newest(in: onlyBeta, current: "1.4.2") == nil)
}

@Test func newestOffersBetasAndFinalToBetaUsers() {
    let data = feed([("v2.0.0-beta.1", page("v2.0.0-beta.1"), false, true),
                     ("v2.0.0-beta.2", page("v2.0.0-beta.2"), false, true)])
    #expect(UpdateCheck.newest(in: data, current: "2.0.0-beta.1")?.version == "2.0.0-beta.2")
    let final = feed([("v2.0.0-beta.2", page("v2.0.0-beta.2"), false, true), ("v2.0.0", page("v2.0.0"), false, false)])
    #expect(UpdateCheck.newest(in: final, current: "2.0.0-beta.1")?.version == "2.0.0")
    #expect(UpdateCheck.newest(in: final, current: "2.0.0") == nil)
}

/// 4.B1 is a beta of 4.0, and the small updates before it have none.
@Test func theShortNumbersWorkForBetasToo() {
    let betas = feed([("v3.1", page("v3.1"), false, false), ("v4.B1", page("v4.B1"), false, true), ("v4.B2", page("v4.B2"), false, true)])
    #expect(UpdateCheck.newest(in: betas, current: "3.0")?.version == "3.1")
    #expect(UpdateCheck.newest(in: betas, current: "3.0", betas: true)?.version == "4.B2")
    #expect(UpdateCheck.newest(in: betas, current: "4.B1")?.version == "4.B2")
    let final = feed([("v4.B2", page("v4.B2"), false, true), ("v4.0", page("v4.0"), false, false)])
    #expect(UpdateCheck.newest(in: final, current: "4.B2")?.version == "4.0" && UpdateCheck.newest(in: final, current: "4.0", betas: true) == nil)
    #expect(["4.B1", "2.2.0-beta.5"].allSatisfy(UpdateCheck.isBeta) && !["3.0", "3.1", "2.1.3", "dev"].contains(where: UpdateCheck.isBeta))
}

/// "Update to Beta" on a finished version.
@Test func theBetaButtonFindsTheNewestBeta() {
    let data = feed([("v2.2.0-beta.1", page("v2.2.0-beta.1"), false, true), ("v2.2.0-beta.10", page("v2.2.0-beta.10"), false, true),
                     ("v2.3.0-beta.1", page("v2.3.0-beta.1"), true, true), ("v2.1.2", page("v2.1.2"), false, false)])
    #expect(UpdateCheck.newest(in: data, current: "2.1.2", betas: true)?.version == "2.2.0-beta.10")
    #expect(UpdateCheck.newest(in: data, current: "2.1.2") == nil)      // the daily look doesn't offer it
    #expect(UpdateCheck.newest(in: data, current: "2.2.0", betas: true) == nil)      // never back to an older one
    let final = feed([("v2.2.0-beta.1", page("v2.2.0-beta.1"), false, true), ("v2.2.0", page("v2.2.0"), false, false)])
    #expect(UpdateCheck.newest(in: final, current: "2.1.2", betas: true)?.version == "2.2.0")
}

/// A release is on GitHub before its files are, and a beta can be there without the signature.
@Test func aReleaseCountsOnceItsFilesAreThere() {
    func release(_ files: [String]) -> UpdateCheck.Release? {
        let item: [String: Any] = ["tag_name": "v2.2.0-beta.1", "html_url": page("v2.2.0-beta.1"), "draft": false, "prerelease": true, "assets": files.map { ["name": $0, "size": 1] as [String: Any] }]
        return UpdateCheck.newest(in: try! JSONSerialization.data(withJSONObject: [item]), current: "2.1.2", betas: true)
    }
    #expect(release([]) == nil && release(["MacHub-2.1.2.dmg"]) == nil && release(["MacHub-2.2.0-beta.1.dmg.sig"]) == nil)
    #expect(release(["MacHub-2.2.0-beta.1.dmg"])?.signed == false)
    #expect(release(["MacHub-2.2.0-beta.1.dmg", "MacHub-2.2.0-beta.1.dmg.sig"])?.signed == true)
}

@Test func newestPicksHighestNotFirst() {
    let data = feed([("v1.5.0", page("v1.5.0"), false, false), ("v2.0.1", page("v2.0.1"), false, false),
                     ("v1.9.0", page("v1.9.0"), false, false)])
    #expect(UpdateCheck.newest(in: data, current: "1.4.2")?.version == "2.0.1")
}

@Test func newestRejectsOtherHostsAndHTTP() {
    let data = feed([("v3.0.0", "https://example.com/MacHub/v3.0.0", false, false),
                     ("v2.5.0", "http://github.com/DXXN-Alyousuf/MacHub/releases/tag/v2.5.0", false, false),
                     ("v2.0.0", page("v2.0.0"), false, false)])
    #expect(UpdateCheck.newest(in: data, current: "1.4.2")?.version == "2.0.0")
    let onlyBad = feed([("v3.0.0", "https://example.com/MacHub/v3.0.0", false, false)])
    #expect(UpdateCheck.newest(in: onlyBad, current: "1.4.2") == nil)
}

@Test func newestGivesNilForBadJSON() {
    #expect(UpdateCheck.newest(in: Data("not json".utf8), current: "1.4.2") == nil)
    #expect(UpdateCheck.newest(in: Data("{}".utf8), current: "1.4.2") == nil)
}

@Test func aFoundUpdateIsRememberedUntilItIsInstalled() {
    let page = "https://github.com/DXXN-Alyousuf/MacHub/releases/tag/v2.0.0"
    #expect(UpdateCheck.remembered(["2.0.0", page], current: "2.0.0-beta.1")?.version == "2.0.0")
    #expect(UpdateCheck.remembered(["2.0.0", page], current: "2.0.0") == nil)
    #expect(UpdateCheck.remembered(["2.1.0", "https://example.com/x"], current: "2.0.0") == nil)
    #expect(UpdateCheck.remembered(nil, current: "2.0.0") == nil)
}

@Test func updatesAreCheckedOnceADayAndAgainAnHourAfterAFailure() {
    let now = Date()
    #expect(UpdateCheck.isDue(last: nil, now: now))
    #expect(!UpdateCheck.isDue(last: now.addingTimeInterval(-86_000), now: now))
    #expect(UpdateCheck.isDue(last: now.addingTimeInterval(-86_400), now: now))
    let failed = UpdateCheck.retryMark(now)
    #expect(!UpdateCheck.isDue(last: failed, now: now.addingTimeInterval(3_000)))
    #expect(UpdateCheck.isDue(last: failed, now: now.addingTimeInterval(3_600)))
}

@Test @MainActor func anUpdateMakesTheIconBlueWithADot() throws {
    let plain = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
        NSColor.black.setFill()
        NSRect(x: 0, y: 0, width: 6, height: 18).fill()
        return true
    }
    let icon = StatusMenu.dotted(plain)
    #expect(!icon.isTemplate && icon.size == plain.size)      // a template would lose its colour in the menu bar
    let rep = try #require(icon.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
    func color(_ x: CGFloat, _ y: CGFloat) -> NSColor? { rep.colorAt(x: Int(x * CGFloat(rep.pixelsWide)), y: Int(y * CGFloat(rep.pixelsHigh)))?.usingColorSpace(.sRGB) }
    for spot in [color(0.15, 0.5), color(0.83, 0.17)] {      // the mark, and the dot at the top right
        let c = try #require(spot)
        #expect(c.alphaComponent == 1 && c.blueComponent > 0.8 && c.redComponent < 0.4)
    }
    #expect(color(0.7, 0.8)?.alphaComponent == 0)
}
