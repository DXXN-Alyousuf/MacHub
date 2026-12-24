import Foundation
import Testing
@testable import MacHubCore

private let cleaner: URLCleaner = {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../Resources/clearurls-rules.json")
    return URLCleaner(rules: try! Data(contentsOf: file))!
}()

@Test(arguments: [
    ("https://example.com/?utm_source=x&q=a+b", "https://example.com/?q=a+b"),
    ("https://example.com/?&utm_source=x&utm_medium=y&a=1&&b=2&", "https://example.com/?&a=1&&b=2&"),
    ("https://example.com/?utm_source=x", "https://example.com/"),
    ("https://example.com/page#utm_source=x", "https://example.com/page"),
    ("https://www.amazon.com/dp/B000/ref=sr_1_1?utm_source=x&tag=aff-20", "https://www.amazon.com/dp/B000?tag=aff-20"),
    ("https://www.google.com/url?q=https%3A%2F%2Fexample.org%2Fa&sa=D", "https://example.org/a"),
    ("http://192.168.1.1/?utm_source=x", "http://192.168.1.1/?utm_source=x"),
    ("https://münchen.de/ü?a=%20b&utm_source=x", "https://münchen.de/ü?a=%20b"),
])
func cleansURL(input: String, expected: String) {
    #expect(cleaner.clean(input) == expected)
}

@Test func cleansOnlyTheLinksInText() {
    #expect(cleaner.cleanLinks(in: "see https://example.com/?utm_source=x&q=1 now, example.com too")
            == "see https://example.com/?q=1 now, example.com too")
}
