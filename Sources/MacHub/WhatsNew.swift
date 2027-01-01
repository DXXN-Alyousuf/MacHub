import SwiftUI

/// ROADMAP.md, the list that GitHub shows too: a "## " heading for each version, and "- [x]" lines under it.
struct Release: Identifiable {
    struct Item { var text: String; var done: Bool; var isDetail: Bool }
    var title: String
    var items: [Item] = []
    var id: String { title }
    var isPlanned: Bool { items.contains { !$0.done } }

    static let all = Bundle.main.url(forResource: "ROADMAP", withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) }.map(parse) ?? []

    static func parse(_ text: String) -> [Release] {
        text.split(separator: "\n").reduce(into: []) { list, line in
            if line.hasPrefix("## ") { list.append(Release(title: String(line.dropFirst(3)))); return }
            guard !list.isEmpty, let item = line.wholeMatch(of: #/( *)- (?:\[([ x])\] )?(.+)/#) else { return }
            list[list.count - 1].items.append(Item(text: String(item.3), done: item.2 != " ", isDetail: !item.1.isEmpty))
        }
    }

    /// "4 (beta)" covers 4.B1, "2.0 (beta)" covers 2.0.0-beta.4, and "1.4.2" only itself.
    func covers(_ version: String) -> Bool {
        let number = title.prefix { $0 != " " }
        return version == number || version.hasPrefix(number + ".") && !Self.all.contains { $0.title == version }
    }
}

/// Settings → What's New: what each version changed, and what is planned.
struct WhatsNewPane: View {
    var body: some View {
        let versions = Release.all.filter { !$0.isPlanned }
        Page(title: "What's New") {
            if let newest = versions.first {
                Card(title: heading(newest), symbol: "sparkles") { items(newest) }
            }
            ForEach(Release.all.filter(\.isPlanned)) { plan in
                Card(title: plan.title, symbol: "map") { items(plan) }
            }
            if versions.count > 1 {
                Card(title: "Older versions", symbol: "clock.arrow.circlepath") {
                    ForEach(versions.dropFirst()) { version in
                        DisclosureGroup(heading(version)) {
                            VStack(alignment: .leading, spacing: 10) { items(version) }
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                        }
                    }
                }
            }
            Card {
                HStack {
                    Link("All Releases on GitHub", destination: URL(string: "https://github.com/DXXN-Alyousuf/MacHub/releases")!)
                    Spacer()
                    Link("Suggest Something", destination: URL(string: "https://github.com/DXXN-Alyousuf/MacHub/issues/new")!)
                }
            }
        }
    }

    private func heading(_ version: Release) -> String {
        "Version \(version.title)" + (version.covers(AppVersion.short) ? " · installed" : "")
    }

    private func items(_ release: Release) -> some View {
        ForEach(Array(release.items.enumerated()), id: \.offset) { _, item in
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: item.isDetail ? "circle.fill" : item.done ? "checkmark.circle.fill" : "circle.dashed")
                    .font(.system(size: item.isDetail ? 4 : 13)).frame(width: 16)
                    .foregroundStyle(item.isDetail ? Color.secondary : .accentColor)
                    .accessibilityHidden(true)
                Text((try? AttributedString(markdown: item.text)) ?? AttributedString(item.text))
                    .foregroundStyle(item.isDetail ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, item.isDetail ? 26 : 0)
        }
    }
}
