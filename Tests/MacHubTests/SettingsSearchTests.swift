import Foundation
import Testing
@testable import MacHub

@MainActor @Suite struct SettingsSearchTests {
    let wheels = [Wheel(name: "Tools", trigger: [], wedges: []), Wheel(name: "Médias", trigger: [], wedges: [])]
    func titles(_ typed: String) -> [String] { Setting.hits(typed, wheels).map(\.title) }

    @Test func findsByNameTextAndOtherWords() {
        #expect(titles("  ").isEmpty)
        #expect(titles("qwertz").isEmpty)
        #expect(titles("LOGIN") == ["Open at login"])
        #expect(titles("startup") == ["Open at login"], "a related word")
        #expect(titles("affiliate") == ["Clean links as you copy them"], "from its text")
        #expect(titles("updates check") == ["Check for updates automatically", "Updates"], "all the words, in any order")
        #expect(titles("medias") == ["Médias"], "a wheel, without its accent")
        #expect(Setting.hits("tools", wheels).contains { $0.pane == .wheel(wheels[0].id) })
        for word in ["shortcut", "hotkeys"] {
            let found = Setting.hits(word, wheels)
            for one in Shortcut.allCases { #expect(found.filter { $0 == Setting(one) }.count == 1, "\(word): \(one)") }
        }
    }

    @Test func findsThePermissionByItsOldName() {
        #expect(Setting.hits("accessibility", wheels).contains(Setting(Permission.accessibility)), "newer macOS calls it something else")
    }

    @Test func findsWhatIsWrittenOnThePage() {
        #expect(titles("Show the text bubble above it") == [Setting.bubble.title])
        #expect(titles("Recognise speech online with") == [Setting.onlineSpeech.title])
        for label in ["Opens when you drag files and hold", "Also include wedges from"] { #expect(titles(label) == [Setting.yourWheels.title], "on the page of a wheel") }
    }

    @Test func aResultOpensItsPageAndTheKeysGoThroughTheList() {
        let ui = SettingsModel()
        ui.show(.tone)
        #expect(ui.pane == .dictation && ui.dictationTab == 1 && ui.found == .tone && ui.marking && ui.finds == 1)
        ui.show(.tone)
        #expect(ui.finds == 2, "the same one again")
        ui.search = "edge"
        #expect(ui.found == nil)
        ui.step(0); #expect(ui.found == .edgeOpens && ui.pane == .shelf, "Return opens the first one")
        ui.step(-1); #expect(ui.found == .edgeOpens)
        ui.step(1); #expect(ui.found == .edge)
        ui.step(1); #expect(ui.found == .edge, "the last one")
        ui.search = "qwertz"
        ui.step(1); #expect(ui.found == nil)
    }

    @Test func theBestComesFirst() {
        #expect(titles("shelf").first == "Shelf", "the page")
        let edge = titles("edge")
        #expect(edge.prefix(2) == [Setting.edgeOpens.title, "Edge"])
        #expect(!edge.contains(Setting.yourWheels.title), "wedges")
        let qr = Setting.hits("qr code", wheels)
        #expect(qr.first == Setting(.qr) && qr[1].pane == .menu, "the menu repeats it")
        #expect(qr.last == Setting(Permission.screen), "only its text has it")
    }

    @Test func everyPageIsInTheSidebarOnce() {
        let all: [SettingsPane] = [.wheels, .shelf, .fileDesk, .general, .menu, .dictation, .capture, .clipboard, .permissions, .whatsNew]
        #expect(SettingsPane.pages.count == all.count && Set(SettingsPane.pages) == Set(all))
        let settings = Setting.all(wheels)
        #expect(Set(settings).count == settings.count)
    }

    /// A new setting must be findable, and what the search finds must be on a page.
    @Test func pagesAndSearchHaveTheSameSettings() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/MacHub")
        func source(_ name: String) throws -> String { try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) }
        let index = try source("SettingsSearch.swift"), view = try source("Spoke/SettingsView.swift"), panes = try source("Spoke/SettingsPanes.swift")
        let editor = try #require(view.range(of: "// MARK: - Wheel editor")), shelf = try #require(view.range(of: "// MARK: - Shelf"))
        let pages = view[..<editor.lowerBound] + view[shelf.lowerBound...] + panes
        #expect(pages.matches(of: #/(?:Toggle\(|Choice\(title: |KeyList\(title: |Field\(title: )"([^"]+)"/#).map { String($0.1) } == [], "not in the search")

        let names = index.matches(of: #/static let (\w+) = Setting\(\.(\w+)/#)
        #expect(names.count == Setting.fixed.count)
        for name in names where name.2 != "dictation" { #expect(pages.contains(".setting(.\(name.1))"), "\(name.1) is on no page") }

        // Dictation is AppKit: the search goes to what is written there.
        let labels = Set(Setting.all([]).filter { $0.pane == .dictation }.map(\.label))
        let written = Set(try source("Quill/SettingsWindow.swift").matches(of: #/(?:UI\.row\(|UI\.card\(|checkboxWithTitle: )"([^"]+)"/#).map { String($0.1) })
        let headings: Set = ["Dictate anywhere", "Models", "OpenRouter (online, optional)", "Floating bar", "Output", "Pasting"]
        #expect(written.subtracting(labels) == headings, "not in the search")
        #expect(labels.subtracting(written) == ["Dictation"], "in the search, but not on the page (Dictation is the page itself)")
    }
}
