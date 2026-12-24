import Foundation

/// Strips tracking parameters from URLs using the ClearURLs rules format.
/// Written from the format, not translated from the extension's code.
/// Query and fragment are edited as strings: URLComponents would re-encode the rest of the URL.
public struct URLCleaner: Sendable {
    private struct Provider {
        let url: NSRegularExpression
        let rules, rawRules, exceptions, redirections: [NSRegularExpression]
    }
    private let providers: [Provider]

    public init?(rules data: Data) {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = root["providers"] as? [String: [String: Any]] else { return nil }
        func compile(_ value: Any?, full: Bool = false) -> [NSRegularExpression] {
            (value as? [String] ?? []).compactMap {
                try? NSRegularExpression(pattern: full ? "^(?:\($0))$" : $0, options: .caseInsensitive)
            }
        }
        providers = list.keys.sorted().compactMap { name in
            let p = list[name]!
            guard let pattern = p["urlPattern"] as? String, let url = compile([pattern]).first else { return nil }
            // referralMarketing rules are left out on purpose: affiliate tags are kept (ClearURLs' default).
            return Provider(url: url, rules: compile(p["rules"], full: true), rawRules: compile(p["rawRules"]),
                            exceptions: compile(p["exceptions"]), redirections: compile(p["redirections"]))
        }
    }

    /// Cleans every http(s) URL found in `text`, leaving the rest as it was.
    public func cleanLinks(in text: String) -> String {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return text }
        var result = text
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            let link = String(result[range])
            guard link.lowercased().hasPrefix("http") else { continue }
            result.replaceSubrange(range, with: clean(link))
        }
        return result
    }

    public func clean(_ url: String) -> String {
        var current = url
        for _ in 0..<5 {
            let next = pass(current)
            if next == current { break }
            current = next
        }
        return current
    }

    private func pass(_ input: String) -> String {
        var url = input
        for p in providers {
            guard matches(p.url, url), !p.exceptions.contains(where: { matches($0, url) }), !isLocal(url) else { continue }
            for redirect in p.redirections {
                if let target = redirectTarget(redirect, url) { return target }
            }
            for raw in p.rawRules {
                url = raw.stringByReplacingMatches(in: url, range: NSRange(url.startIndex..., in: url), withTemplate: "")
            }
            url = strip(url, p.rules)
        }
        return url
    }

    private func matches(_ regex: NSRegularExpression, _ s: String) -> Bool {
        regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    private func redirectTarget(_ regex: NSRegularExpression, _ url: String) -> String? {
        guard let m = regex.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)),
              m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: url) else { return nil }
        var target = String(url[r])
        while let decoded = target.removingPercentEncoding, decoded != target { target = decoded }
        let lower = target.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return target }
        // A bare host gets a scheme; javascript:, data:, file: and the like are refused.
        let host = target.prefix { !"/?#".contains($0) }
        return host.contains(".") && !host.contains(":") ? "http://" + target : nil
    }

    private func isLocal(_ url: String) -> Bool {
        guard let host = URL(string: url)?.host?.lowercased() else { return false }
        if host == "localhost" { return true }
        let n = host.split(separator: ".").compactMap { Int($0) }
        guard n.count == 4 else { return false }
        return n[0] == 10 || n[0] == 127 || (n[0] == 172 && (16...31).contains(n[1])) || (n[0] == 192 && n[1] == 168)
            || (n[0] == 100 && (64...127).contains(n[1])) || (n[0] == 169 && n[1] == 254)
    }

    private func strip(_ url: String, _ rules: [NSRegularExpression]) -> String {
        guard !rules.isEmpty else { return url }
        let hash = url.firstIndex(of: "#")
        var base = String(url[..<(hash ?? url.endIndex)])
        var fragment = hash.map { String(url[url.index(after: $0)...]) }
        if let q = base.firstIndex(of: "?") {
            let query = String(base[base.index(after: q)...])
            if let kept = filter(query, rules) {
                base = String(base[..<q]) + (kept.isEmpty ? "" : "?" + kept)
            }
        }
        if let f = fragment, let kept = filter(f, rules) { fragment = kept.isEmpty ? nil : kept }
        return base + (fragment.map { "#" + $0 } ?? "")
    }

    /// The "&"-separated string without the matching names, or nil when nothing matched.
    private func filter(_ fields: String, _ rules: [NSRegularExpression]) -> String? {
        let parts = fields.split(separator: "&", omittingEmptySubsequences: false).map(String.init)
        let kept = parts.filter { part in
            guard !part.isEmpty else { return true }
            let raw = String(part.prefix { $0 != "=" })
            let name = raw.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? raw
            return !rules.contains { matches($0, name) }
        }
        guard kept.count != parts.count else { return nil }
        return kept.allSatisfy(\.isEmpty) ? "" : kept.joined(separator: "&")
    }
}
