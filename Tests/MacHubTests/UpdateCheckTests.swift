import Foundation
import Testing
@testable import MacHub

@Test func isNewerFollowsSemverOrder() {
    let ordered = [("1.4.2", "2.0.0-beta.1"), ("2.0.0-beta.1", "2.0.0-beta.2"), ("2.0.0-beta.2", "2.0.0-beta.10"),
                   ("2.0.0-beta.10", "2.0.0"), ("2.0.0", "2.0.1"), ("1.9", "1.10"),
                   ("2.0.0-alpha", "2.0.0-beta"), ("2.0.0-beta", "2.0.0-beta.1"), ("2.0.0-1", "2.0.0-alpha")]
    for (a, b) in ordered {
        #expect(UpdateCheck.isNewer(b, than: a))
        #expect(!UpdateCheck.isNewer(a, than: b))
    }
    #expect(!UpdateCheck.isNewer("v1.4.2", than: "1.4.2") && !UpdateCheck.isNewer("1.4.2", than: "v1.4.2"))
    #expect(!UpdateCheck.isNewer("2.0", than: "2.0.0") && !UpdateCheck.isNewer("2.0.0", than: "2.0"))
    for text in ["latest", ""] {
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
