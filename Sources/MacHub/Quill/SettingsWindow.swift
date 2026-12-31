import AppKit
import SwiftUI
import MacHubCore
import Carbon

private final class FlippedView: NSView { override var isFlipped: Bool { true } }

@MainActor private enum UI {

    static func text(_ string: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: string)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.preferredMaxLayoutWidth = 520
        return field
    }

    static func card(_ title: String, _ caption: String? = nil, _ views: [NSView]) -> NSView {
        let box = Surface(fill: Look.card, line: Look.edge, radius: Look.corner)
        var content: [NSView] = [text(title, size: 13, weight: .semibold)]
        if let caption { content.append(text(caption, size: 11, color: .secondaryLabelColor)) }
        let stack = NSStackView(views: content + views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 18), stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: box.topAnchor, constant: 16), stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -16),
        ])
        return box
    }

    /// A tinted well with a sample inside, like the feature previews on betterwispr.com.
    static func well(_ view: NSView) -> NSView {
        let box = Surface(fill: .quaternarySystemFill, line: nil, radius: 8)
        view.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(view)
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            view.topAnchor.constraint(equalTo: box.topAnchor, constant: 18), view.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -18),
            box.heightAnchor.constraint(greaterThanOrEqualToConstant: 90),
        ])
        return box
    }

    static func page(_ views: [NSView]) -> NSView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 0, bottom: 0, right: 0)
        for view in views { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return stack
    }

    static func row(_ label: String, _ views: [NSView]) -> NSStackView {
        let title = text(label)
        title.alignment = .right
        title.widthAnchor.constraint(equalToConstant: 110).isActive = true
        let stack = NSStackView(views: [title] + views)
        stack.spacing = 8
        stack.alignment = .centerY
        return stack
    }

    @MainActor static func segmented(_ labels: [String], target: AnyObject, action: Selector) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: target, action: action)
        control.segmentStyle = .rounded
        return control
    }
}

@MainActor
final class SettingsWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSComboBoxDelegate {
    static let shared = SettingsWindow()
    var onShortcut: (() -> Void)?
    var onSpeechModel: (() -> Void)?
    var onCleanupModel: (() -> Void)?

    private let prefs = Prefs.shared
    private let store = DataStore.shared
    private let container = NSView()
    private var tabs: [NSView] = []
    private var selectedTab = 0
    private weak var marked: NSView?
    static let tabItems = ["General", "Style", "Vocabulary", "History", "Insights"]

    // General
    private let overlayEnabled = NSButton(checkboxWithTitle: "Show the floating bar", target: nil, action: nil)
    private let overlayBubble = NSButton(checkboxWithTitle: "Show the text bubble above it", target: nil, action: nil)
    private let overlayButtons = NSButton(checkboxWithTitle: "Show ✕ cancel and ✓ done buttons", target: nil, action: nil)
    private let overlayPosition = NSPopUpButton()
    private static let positions = [("bottomCenter", "Bottom center"), ("topCenter", "Top center"), ("bottomLeft", "Bottom left"),
                                    ("bottomRight", "Bottom right"), ("topLeft", "Top left"), ("topRight", "Top right")]
    private let accessibility = UI.text("", size: 12, color: .secondaryLabelColor)
    private let mode = NSPopUpButton()
    private let ollama = NSPopUpButton(), speech = NSPopUpButton(), output = NSPopUpButton()
    private let language = NSPopUpButton(), microphone = NSPopUpButton(), extra = NSTextField()
    private var languages: [String] = [], microphones: [AudioInputDevice?] = [nil]
    private let status = UI.text("", size: 12, color: .secondaryLabelColor)
    private static let speechModels = SpeechModel.catalog
    // What Whisper-type models know, for speech recognition online.
    private static let onlineLanguages = ["af", "ar", "az", "be", "bg", "bs", "ca", "cs", "cy", "da", "de", "el", "en", "es", "et", "fa", "fi", "fr", "gl",
                                          "he", "hi", "hr", "hu", "hy", "id", "is", "it", "ja", "kk", "kn", "ko", "lt", "lv", "mi", "mk", "mr", "ms", "ne", "nl",
                                          "no", "pl", "pt", "ro", "ru", "sk", "sl", "sr", "sv", "sw", "ta", "th", "tl", "tr", "uk", "ur", "vi", "zh"]

    // OpenRouter
    private let key = NSSecureTextField(), keyStatus = UI.text("", size: 12, color: .secondaryLabelColor)
    private let removeKey = NSButton(title: "Remove", target: nil, action: nil)
    private let routerSpeech = NSButton(checkboxWithTitle: "Recognise speech online with", target: nil, action: nil)
    private let routerTidy = NSButton(checkboxWithTitle: "Tidy text online with", target: nil, action: nil)
    private let routerSpeechModel = NSComboBox(), routerTextModel = NSComboBox()
    private static let outputs = [("pasteKeep", "Paste, and keep a copy on the clipboard"), ("paste", "Paste only (restore my clipboard)"), ("clipboard", "Clipboard only")]

    // Style
    private var cleanup = NSSegmentedControl(), context = NSSegmentedControl(), tone = NSSegmentedControl()
    private let cleanupSample = UI.text("", size: 14), cleanupCaption = UI.text("", size: 12, color: .secondaryLabelColor)
    private let toneSample = UI.text("", size: 14)

    // Vocabulary, History, Insights
    private let vocabTable = NSTableView(), historyTable = NSTableView()
    private let rawLabel = UI.text("Select a dictation to see what you said.", size: 12, color: .secondaryLabelColor)
    private let insights = NSStackView()

    /// The view holding one of the tabs, for Mac Hub's settings window. Built on first use.
    func view(forTab index: Int) -> NSView {
        if tabs.isEmpty { tabs = [generalTab(), styleTab(), vocabularyTab(), historyTab(), insightsTab()] }
        if selectedTab != index || container.subviews.isEmpty {
            if !container.subviews.isEmpty { commit() }      // the next tab reads everything again
            selectedTab = index
            tabChanged()
        }
        return container
    }

    /// For the search: scrolls to the row, the switch or the heading with this label, and marks it for a moment.
    @discardableResult func mark(_ label: String) -> NSView? {
        func find(_ view: NSView) -> NSView? {
            if (view as? NSTextField)?.stringValue == label || (view as? NSButton)?.title == label { return view }
            for sub in view.subviews { if let hit = find(sub) { return hit } }
            return nil
        }
        container.window?.contentView?.layoutSubtreeIfNeeded()
        guard let hit = find(container) else { return nil }
        let row = hit.superview as? NSStackView, target = row?.orientation == .horizontal ? row! : hit
        target.scrollToVisible(target.bounds.insetBy(dx: 0, dy: -120))
        let mark = Surface(fill: .controlAccentColor.withAlphaComponent(0.3), line: nil, radius: 8)
        mark.frame = target.convert(target.bounds, to: target.superview).insetBy(dx: -6, dy: -4)
        marked?.removeFromSuperview()
        marked = mark
        target.superview?.addSubview(mark, positioned: .below, relativeTo: target)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            NSAnimationContext.runAnimationGroup { _ in mark.animator().alphaValue = 0 } completionHandler: { mark.removeFromSuperview() }
        }
        return target
    }

    /// Saves text fields that are still being edited.
    func commit() {
        guard !tabs.isEmpty else { return }
        extraChanged(); routerModelsChanged()
    }

    @objc private func tabChanged() {
        container.subviews.forEach { $0.removeFromSuperview() }
        let view = tabs[selectedTab]
        view.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = false
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(view)
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        container.addSubview(scroll)
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: container.topAnchor), scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            document.topAnchor.constraint(equalTo: clip.topAnchor), document.leadingAnchor.constraint(equalTo: clip.leadingAnchor), document.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            view.topAnchor.constraint(equalTo: document.topAnchor), view.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -12), view.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -8),
        ])
        reload()
    }

    private func generalTab() -> NSView {
        speech.addItems(withTitles: Self.speechModels.map { "\($0.name) (\($0.sizeLabel))" })
        speech.target = self; speech.action = #selector(speechChanged)
        output.addItems(withTitles: Self.outputs.map(\.1))
        output.target = self; output.action = #selector(outputChanged)
        ollama.target = self; ollama.action = #selector(ollamaChanged)
        language.target = self; language.action = #selector(languageChanged)
        microphone.target = self; microphone.action = #selector(microphoneChanged)
        // Plugging in a microphone shows up the next time the list opens.
        NotificationCenter.default.addObserver(self, selector: #selector(reloadMicrophones), name: NSPopUpButton.willPopUpNotification, object: microphone)
        extra.placeholderString = "e.g. “Use British spelling.”"; extra.target = self; extra.action = #selector(extraChanged)
        extra.widthAnchor.constraint(greaterThanOrEqualToConstant: 330).isActive = true
        mode.addItems(withTitles: ["Hold to talk", "Press to toggle"])
        mode.target = self; mode.action = #selector(modeChanged)
        for (box, action) in [(overlayEnabled, #selector(overlayChanged)), (overlayBubble, #selector(overlayChanged)), (overlayButtons, #selector(overlayChanged))] {
            box.target = self; box.action = action
        }
        overlayPosition.addItems(withTitles: Self.positions.map(\.1))
        overlayPosition.target = self; overlayPosition.action = #selector(overlayChanged)
        let preview = NSButton(title: "Preview", target: self, action: #selector(previewOverlay))
        let refresh = NSButton(title: "Refresh", target: self, action: #selector(reloadOllama))
        let download = NSButton(title: "Download / load", target: self, action: #selector(downloadSpeech))
        return UI.page([
            UI.card("Dictate anywhere", Setting(.dictate).about, [UI.row("Shortcut", [NSHostingView(rootView: ShortcutField(shortcut: .dictate))]), UI.row("Mode", [mode]), UI.row("Microphone", [microphone])]),
            UI.card("Models", Setting.speechModel.about, [
                UI.row("Speech model", [speech, download]), UI.row("Cleanup model", [ollama, refresh]), UI.row("Language", [language]), status]),
            routerCard(),
            UI.card("Floating bar", Setting.floatingBar.about, [overlayEnabled, UI.row("Position", [overlayPosition, preview]), overlayBubble, overlayButtons]),
            UI.card("Output", nil, [UI.row("After dictating", [output]), UI.row("Cleanup notes", [extra]), UI.row("Pasting", [accessibility, NSButton(title: "Open settings", target: self, action: #selector(openAccessibility))])]),
        ])
    }

    private func routerCard() -> NSView {
        key.widthAnchor.constraint(equalToConstant: 260).isActive = true
        key.target = self; key.action = #selector(saveKey)
        removeKey.target = self; removeKey.action = #selector(deleteKey)
        for (box, combo) in [(routerSpeech, routerSpeechModel), (routerTidy, routerTextModel)] {
            box.target = self; box.action = #selector(routerChanged)
            combo.completes = true; combo.numberOfVisibleItems = 14; combo.delegate = self
            combo.target = self; combo.action = #selector(routerModelsChanged)
            combo.widthAnchor.constraint(equalToConstant: 290).isActive = true
            box.widthAnchor.constraint(equalToConstant: 215).isActive = true
        }
        return UI.card("OpenRouter (online, optional)", Setting.apiKey.about, [
            UI.row("API key", [key, NSButton(title: "Save", target: self, action: #selector(saveKey)), removeKey, NSButton(title: "Get a key…", target: self, action: #selector(getKey))]),
            keyStatus, NSStackView(views: [routerSpeech, routerSpeechModel]), NSStackView(views: [routerTidy, routerTextModel]),
            UI.text("If speech recognition online fails, the speech model above is used.", size: 11, color: .secondaryLabelColor),
        ])
    }

    private func styleTab() -> NSView {
        cleanup = UI.segmented(["None", "Light", "Medium"], target: self, action: #selector(cleanupChanged))
        context = UI.segmented(["Personal", "Work", "Email", "Other"], target: self, action: #selector(contextChanged))
        tone = UI.segmented(["Formal", "Casual", "Very casual"], target: self, action: #selector(toneChanged))
        let cleanupBox = NSStackView(views: [cleanup, cleanupSample])
        cleanupBox.orientation = .vertical; cleanupBox.spacing = 14
        let toneBox = NSStackView(views: [context, toneSample])
        toneBox.orientation = .vertical; toneBox.spacing = 14
        return UI.page([
            UI.card("Cleanup you choose", nil, [UI.well(cleanupBox), cleanupCaption]),
            UI.card("A style for every app", Setting.tone.about, [UI.well(toneBox), tone]),
        ])
    }

    private func vocabularyTab() -> NSView {
        configure(vocabTable, columns: [("phrase", "When I say", 230), ("replacement", "Write", 230)], editable: true)
        let add = NSButton(title: "Add", target: self, action: #selector(addVocabulary))
        let remove = NSButton(title: "Remove", target: self, action: #selector(removeVocabulary))
        return UI.page([UI.card("Vocabulary", Setting.vocabulary.about,
                                [scroll(vocabTable, height: 300), NSStackView(views: [add, remove])])])
    }

    private func historyTab() -> NSView {
        configure(historyTable, columns: [("date", "When", 175), ("text", "Text", 285)], editable: false)
        let copy = NSButton(title: "Copy", target: self, action: #selector(copyCleaned))
        let original = NSButton(title: "Copy original", target: self, action: #selector(copyOriginal))
        let delete = NSButton(title: "Delete", target: self, action: #selector(deleteHistory))
        let clear = NSButton(title: "Clear all", target: self, action: #selector(clearHistory))
        return UI.page([UI.card("History", Setting.history.about,
                                [scroll(historyTable, height: 250), rawLabel, NSStackView(views: [copy, original, delete, clear])])])
    }

    private func insightsTab() -> NSView {
        insights.orientation = .vertical
        insights.alignment = .leading
        insights.spacing = 14
        return UI.page([UI.card("Insights", Setting.insights.about, [UI.well(insights)])])
    }

    private func configure(_ table: NSTableView, columns: [(String, String, CGFloat)], editable: Bool) {
        for (id, title, width) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title; column.width = width; column.isEditable = editable
            table.addTableColumn(column)
        }
        table.dataSource = self; table.delegate = self
        table.backgroundColor = .clear
        table.rowHeight = 24
    }

    private func scroll(_ table: NSTableView, height: CGFloat) -> NSView {
        let frame = Surface(fill: .controlBackgroundColor, line: Look.edge, radius: 8), scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autoresizingMask = [.width, .height]
        frame.addSubview(scroll)
        frame.layer?.masksToBounds = true      // rounds the header's corners too
        frame.heightAnchor.constraint(equalToConstant: height).isActive = true
        frame.widthAnchor.constraint(equalToConstant: 540).isActive = true
        return frame
    }

    // MARK: Reload

    private func reload() {
        mode.selectItem(at: prefs.mode == "toggle" ? 1 : 0)
        overlayEnabled.state = prefs.overlayEnabled ? .on : .off
        overlayBubble.state = prefs.overlayBubble ? .on : .off
        overlayButtons.state = prefs.overlayButtons ? .on : .off
        if let index = Self.positions.firstIndex(where: { $0.0 == prefs.overlayPosition }) { overlayPosition.selectItem(at: index) }
        for box in [overlayBubble, overlayButtons, overlayPosition] as [NSControl] { box.isEnabled = prefs.overlayEnabled }
        if let index = Self.speechModels.firstIndex(where: { $0.id == prefs.speechModel }) { speech.selectItem(at: index) }
        if let index = Self.outputs.firstIndex(where: { $0.0 == prefs.output }) { output.selectItem(at: index) }
        reloadLanguages()
        reloadMicrophones()
        reloadRouter()
        accessibility.stringValue = AXIsProcessTrusted() ? "Allowed ✓" : "Not allowed yet. Turn it on in Settings → Permissions."
        extra.stringValue = prefs.extraInstructions
        reloadOllama()
        cleanup.selectedSegment = CleanupLevel.allCases.firstIndex { $0.rawValue == prefs.cleanup } ?? 2
        if context.selectedSegment < 0 { context.selectedSegment = 0 }
        refreshStyle()
        vocabTable.reloadData()
        historyTable.reloadData()
        refreshInsights()
    }

    private var selectedContext: StyleContext { StyleContext.allCases[max(0, context.selectedSegment)] }

    private func refreshStyle() {
        let level = CleanupLevel(rawValue: prefs.cleanup) ?? .medium
        let words: [(String, Bool)] = [("and", false), ("uh uh", true), ("we can build", false), ("um", true), ("the export.", false)]
        let sample = NSMutableAttributedString()
        for (word, struck) in words {
            var attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor]
            if struck && level != .none {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                attributes[.foregroundColor] = NSColor.tertiaryLabelColor
            }
            sample.append(NSAttributedString(string: word + " ", attributes: attributes))
        }
        cleanupSample.attributedStringValue = sample
        cleanupCaption.stringValue = switch level {
        case .none: "None keeps every word."
        case .light: "Light drops English ums, repeats and false starts."
        case .medium: "Medium also edits for clarity with your cleanup model."
        }
        let tones = selectedContext.tones
        tone.segmentCount = tones.count
        for (index, item) in tones.enumerated() { tone.setLabel(Self.name(item), forSegment: index) }
        tone.selectedSegment = tones.firstIndex(of: prefs.tone(for: selectedContext)) ?? 0
        toneSample.stringValue = StyleFormatter.apply(tones[max(0, tone.selectedSegment)], to: "Hey, are you around for dinner tonight? Let's do 7 if that works for you.")
    }

    private static func name(_ tone: StyleTone) -> String {
        switch tone { case .formal: "Formal"; case .casual: "Casual"; case .veryCasual: "Very casual"; case .excited: "Excited" }
    }

    private func refreshInsights() {
        insights.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let history = store.history
        let words = history.reduce(0) { $0 + $1.words }
        let minutes = history.reduce(0) { $0 + $1.duration } / 60
        let cleaned = history.reduce(0) { $0 + $1.cleanedWords }
        let calendar = Calendar.current
        let days = Set(history.map { calendar.startOfDay(for: $0.date) })
        var streak = 0
        var day = calendar.startOfDay(for: Date())
        if !days.contains(day) { day = calendar.date(byAdding: .day, value: -1, to: day)! }
        while days.contains(day) { streak += 1; day = calendar.date(byAdding: .day, value: -1, to: day)! }
        func stat(_ value: String, _ label: String) -> NSView {
            let stack = NSStackView(views: [UI.text(value, size: 26, weight: .regular), UI.text(label, size: 12, color: .secondaryLabelColor)])
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 0
            return stack
        }
        let numbers = NSStackView(views: [stat(words.formatted(), "words"), stat(minutes > 0 ? Int(Double(words) / minutes).formatted() : "0", "wpm"),
                                          stat(cleaned.formatted(), "words cleaned"), stat("🔥 \(streak)", "day streak")])
        numbers.spacing = 40
        insights.addArrangedSubview(numbers)
        insights.addArrangedSubview(DotGrid(history: history))
    }

    /// The languages the chosen speech model knows. Keeps the chosen language when it can.
    private func reloadLanguages() {
        Task {
            let id = prefs.speechModel, online = prefs.routerSpeech
            let model = SpeechModel.catalog.first { $0.id == id }
            var ids = if online { Self.onlineLanguages } else if model?.engine == .apple { await AppleSpeechProvider.languages() } else { model?.languages ?? ["en"] }
            guard id == prefs.speechModel, online == prefs.routerSpeech else { return }      // changed meanwhile: a later call fills the list
            let name = { (id: String) in Locale.current.localizedString(forIdentifier: id) ?? id }
            ids.sort { name($0).localizedCompare(name($1)) == .orderedAscending }
            if online || ids.count > 1 { ids.insert("auto", at: 0) }
            let choice = Self.choice(prefs.language, in: ids)
            languages = choice.ids
            language.removeAllItems()
            // Not addItems(withTitles:), which drops a title it already has.
            for (i, id) in choice.ids.enumerated() {
                let title = id != "auto" ? name(id) : online || model?.engine != .apple ? "Find it automatically"
                    : "This Mac’s language: \(name(Locale.current.identifier))"      // Apple's engine can't find it by itself
                language.menu?.addItem(withTitle: i == choice.index && !choice.known ? "\(title) (not known by this model)" : title, action: nil, keyEquivalent: "")
            }
            language.selectItem(at: choice.index)
            guard choice.known else { return }
            // "en" becomes "en_US" for Apple's engine; "en_GB" stays, because every model understands it.
            let shown = choice.ids[choice.index]
            if prefs.language != "auto", !prefs.language.contains("_"), prefs.language != shown { prefs.language = shown }      // saving also marks it as chosen
            await checkLanguage()
        }
    }

    /// What the list shows for the saved language. One that the model doesn't know is added at the end, so looking at
    /// another model never changes your choice.
    static func choice(_ saved: String, in ids: [String]) -> (ids: [String], index: Int, known: Bool) {
        if saved == "auto", !ids.contains("auto") { return (ids, 0, true) }      // a model for one language
        if let i = closest(to: saved, in: ids), SpeechModel.engineLanguage(ids[i]) == SpeechModel.engineLanguage(saved) { return (ids, i, true) }
        return (ids + [saved], ids.count, false)
    }

    /// "en" → "en_US" and "en_GB" → "en": the same language in the form a model lists it.
    static func closest(to wanted: String, in ids: [String]) -> Int? {
        let code = SpeechModel.engineLanguage(wanted) ?? "en"
        let region = Locale.Language(identifier: code).maximalIdentifier.split(separator: "-").last ?? ""
        return ids.firstIndex(of: wanted) ?? ids.firstIndex(of: "\(code)_\(region)")
            ?? ids.firstIndex { SpeechModel.engineLanguage($0) == code } ?? ids.firstIndex { SpeechModel.engineLanguage($0) == "en" } ?? ids.indices.first
    }

    private func checkLanguage() async {
        let old = status.stringValue.hasSuffix(Self.needsDownload)
        guard !prefs.routerSpeech, prefs.speechModel == "apple", await !AppleSpeechProvider.isInstalled(prefs.spokenLanguage) else {
            if old { status.stringValue = "" }
            return
        }
        status.stringValue = "\(language.titleOfSelectedItem ?? prefs.language)\(Self.needsDownload)"
    }
    private static let needsDownload = " has to be downloaded first. Click Download / load."

    @objc private func reloadMicrophones() {
        microphones = [nil] + AudioInputs.available().map(Optional.some)
        let saved = prefs.microphone
        if let saved, !microphones.contains(where: { $0?.id == saved.id }) { microphones.append(saved) }
        let connected = Set(AudioInputs.available().map(\.id))
        microphone.removeAllItems()
        for device in microphones {
            let title = device.map { connected.contains($0.id) ? $0.name : "\($0.name) (not connected, so Automatic is used)" }
                ?? "Automatic (\(AudioInputs.systemDefault()?.name ?? "no microphone"))"
            microphone.menu?.addItem(withTitle: title, action: nil, keyEquivalent: "")
        }
        microphone.selectItem(at: microphones.firstIndex { $0?.id == saved?.id } ?? 0)
    }

    private func reloadRouter() {
        let saved = APIKey.exists
        key.placeholderString = saved ? "Saved in your keychain" : "Paste your key here"
        removeKey.isHidden = !saved
        routerSpeech.state = prefs.routerSpeech ? .on : .off
        routerTidy.state = prefs.routerTidy ? .on : .off
        for box in [routerSpeech, routerTidy] { box.isEnabled = saved || box.state == .on }
        routerSpeechModel.stringValue = prefs.routerSpeechModel
        routerTextModel.stringValue = prefs.routerTextModel
        guard saved, routerTextModel.numberOfItems == 0 else { return }
        Task {   // the public model lists; the key isn't sent
            if let models = try? await OpenRouter.speechModels() { routerSpeechModel.removeAllItems(); routerSpeechModel.addItems(withObjectValues: models) }
            if let models = try? await OpenRouter.textModels() { routerTextModel.removeAllItems(); routerTextModel.addItems(withObjectValues: models) }
        }
    }

    // MARK: Actions

    @objc private func saveKey() {
        let value = key.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        keyStatus.stringValue = "Checking the key…"
        Task {
            var unchecked = ""
            do { try await OpenRouter(key: value).checkKey() }
            catch OpenRouterError.badKey { keyStatus.stringValue = "OpenRouter didn’t accept that key, so it wasn’t saved."; return }
            catch { unchecked = " It couldn’t be checked: \(error.localizedDescription)." }
            guard APIKey.save(value) else { keyStatus.stringValue = "macOS didn’t let Mac Hub save the key."; return }
            key.stringValue = ""
            keyStatus.stringValue = "Key saved in your keychain." + unchecked
            reloadRouter()
        }
    }
    @objc private func deleteKey() {
        guard APIKey.save(nil) else { keyStatus.stringValue = "macOS didn’t let Mac Hub remove the key."; return }
        prefs.routerSpeech = false; prefs.routerTidy = false
        keyStatus.stringValue = "Key removed. Dictation runs on this Mac again."
        reloadRouter(); reloadLanguages()
    }
    @objc private func getKey() { NSWorkspace.shared.open(URL(string: "https://openrouter.ai/settings/keys")!) }
    @objc private func routerChanged() {
        prefs.routerSpeech = routerSpeech.state == .on
        prefs.routerTidy = routerTidy.state == .on
        keyStatus.stringValue = prefs.routerTidy && prefs.cleanup != "medium" ? "Tidying needs the Medium cleanup level. Choose it under Style." : ""
        reloadLanguages()
    }
    @objc private func routerModelsChanged() {
        for (combo, path) in [(routerSpeechModel, \Prefs.routerSpeechModel), (routerTextModel, \Prefs.routerTextModel)] {
            let value = combo.stringValue.trimmingCharacters(in: .whitespaces)
            if value.isEmpty { combo.stringValue = prefs[keyPath: path] } else { prefs[keyPath: path] = value }
        }
    }
    func comboBoxSelectionDidChange(_ notification: Notification) {
        // The text still holds the old choice at this point.
        DispatchQueue.main.async { MainActor.assumeIsolated { self.routerModelsChanged() } }
    }
    @objc private func microphoneChanged() { prefs.microphone = microphones[microphone.indexOfSelectedItem] }
    @objc private func reloadOllama() {
        Task {
            if !(await OllamaControl.isUp()) {
                status.stringValue = "Starting Ollama…"
                _ = await OllamaControl.ensureRunning()
                status.stringValue = ""
            }
            let installed = (try? await Ollama.installedModels()) ?? []
            ollama.removeAllItems()
            ollama.addItem(withTitle: "Off (no AI cleanup)")
            var names = installed
            if !prefs.ollamaModel.isEmpty, !names.contains(prefs.ollamaModel) { names.append(prefs.ollamaModel) }
            ollama.addItems(withTitles: names)
            ollama.selectItem(withTitle: prefs.ollamaModel.isEmpty ? "Off (no AI cleanup)" : prefs.ollamaModel)
            if installed.isEmpty { status.stringValue = "Couldn’t list Ollama models. Is Ollama running?" }
            else if status.stringValue.hasPrefix("Couldn") { status.stringValue = "" }
        }
    }
    @objc private func ollamaChanged() {
        let title = ollama.titleOfSelectedItem ?? ""
        prefs.ollamaModel = title.hasPrefix("Off") ? "" : title
        onCleanupModel?()
    }
    @objc private func speechChanged() {
        prefs.speechModel = Self.speechModels[speech.indexOfSelectedItem].id
        status.stringValue = ""
        onSpeechModel?()
        reloadLanguages()
    }
    @objc private func downloadSpeech() {
        let model = Self.speechModels[speech.indexOfSelectedItem]
        prefs.speechModel = model.id
        status.stringValue = "Downloading \(model.name) (\(model.sizeLabel))…"
        Task {
            ActionRunner.jobs += 1
            defer { ActionRunner.jobs -= 1 }
            let name = model.engine == .apple ? language.titleOfSelectedItem ?? model.name : model.name
            do {
                try await model.install(language: prefs.language) { self.status.stringValue = "Downloading \(name): \(Int($0 * 100))%" }
                status.stringValue = "\(model.name) is installed."
                onSpeechModel?()
            } catch { status.stringValue = "Download failed: \(error.localizedDescription)" }
        }
    }
    @objc private func modeChanged() {
        prefs.mode = mode.indexOfSelectedItem == 1 ? "toggle" : "hold"
        onShortcut?()
    }
    @objc private func overlayChanged() {
        prefs.overlayEnabled = overlayEnabled.state == .on
        prefs.overlayBubble = overlayBubble.state == .on
        prefs.overlayButtons = overlayButtons.state == .on
        prefs.overlayPosition = Self.positions[overlayPosition.indexOfSelectedItem].0
        for box in [overlayBubble, overlayButtons, overlayPosition] as [NSControl] { box.isEnabled = prefs.overlayEnabled }
        previewOverlay()
    }
    @objc private func previewOverlay() {
        Overlay.shared.show(text: "Can we move the design review to Thursday at 3?", live: false, controls: .both, hideAfter: 2.5)
    }
    @objc private func openAccessibility() {
        QuillController.requestAccessibility()   // first, so macOS lists Mac Hub
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc private func outputChanged() { prefs.output = Self.outputs[output.indexOfSelectedItem].0 }
    @objc private func languageChanged() {
        prefs.language = languages[language.indexOfSelectedItem]
        Task { await checkLanguage() }
    }
    @objc private func extraChanged() { prefs.extraInstructions = extra.stringValue }
    @objc private func cleanupChanged() { prefs.cleanup = CleanupLevel.allCases[cleanup.selectedSegment].rawValue; refreshStyle() }
    @objc private func contextChanged() { refreshStyle() }
    @objc private func toneChanged() {
        prefs.setTone(selectedContext.tones[tone.selectedSegment], for: selectedContext)
        refreshStyle()
    }
    @objc private func addVocabulary() {
        store.vocabulary.append(VocabularyEntry(phrase: "", replacement: ""))
        vocabTable.reloadData()
        vocabTable.editColumn(0, row: store.vocabulary.count - 1, with: nil, select: true)
    }
    @objc private func removeVocabulary() {
        let row = vocabTable.selectedRow
        guard row >= 0 else { return }
        store.vocabulary.remove(at: row)
        vocabTable.reloadData()
    }
    private var selectedHistory: HistoryItem? { historyTable.selectedRow >= 0 ? store.history[historyTable.selectedRow] : nil }
    @objc private func copyCleaned() { copy(selectedHistory?.text) }
    @objc private func copyOriginal() { copy(selectedHistory?.raw) }
    private func copy(_ text: String?) {
        guard let text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    @objc private func deleteHistory() {
        guard historyTable.selectedRow >= 0 else { return }
        store.history.remove(at: historyTable.selectedRow)
        historyTable.reloadData(); refreshInsights()
    }
    @objc private func clearHistory() {
        store.history = []
        historyTable.reloadData(); refreshInsights()
    }

    // MARK: Tables

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === vocabTable ? store.vocabulary.count : store.history.count }

    func tableView(_ tableView: NSTableView, objectValueFor column: NSTableColumn?, row: Int) -> Any? {
        if tableView === vocabTable {
            let entry = store.vocabulary[row]
            return column?.identifier.rawValue == "phrase" ? entry.phrase : entry.replacement
        }
        let item = store.history[row]
        return column?.identifier.rawValue == "date" ? item.date.formatted(date: .abbreviated, time: .shortened) : item.text
    }

    func tableView(_ tableView: NSTableView, setObjectValue object: Any?, for column: NSTableColumn?, row: Int) {
        guard tableView === vocabTable, let value = object as? String else { return }
        if column?.identifier.rawValue == "phrase" { store.vocabulary[row].phrase = value } else { store.vocabulary[row].replacement = value }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard (notification.object as? NSTableView) === historyTable else { return }
        rawLabel.stringValue = selectedHistory.map { "Original: \($0.raw)" } ?? "Select a dictation to see what you said."
    }

}

/// Weeks of dictation as dots, stronger for busier days: darker in light mode, brighter in dark mode.
private final class DotGrid: NSView {
    private let counts: [Date: Int]

    init(history: [HistoryItem]) {
        let calendar = Calendar.current
        counts = Dictionary(history.map { (calendar.startOfDay(for: $0.date), $0.words) }, uniquingKeysWith: +)
        super.init(frame: NSRect(x: 0, y: 0, width: 470, height: 96))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 470).isActive = true
        heightAnchor.constraint(equalToConstant: 96).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let columns = 26, rows = 7
        let peak = max(1, counts.values.max() ?? 1)
        for column in 0..<columns {
            for row in 0..<rows {
                let offset = (columns - 1 - column) * 7 + (rows - 1 - row)
                guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
                let share = Double(counts[day] ?? 0) / Double(peak)
                let strength: CGFloat = share == 0 ? 0.1 : share < 0.34 ? 0.35 : share < 0.67 ? 0.6 : 1
                NSColor.textColor.withAlphaComponent(strength).setFill()
                NSBezierPath(ovalIn: NSRect(x: CGFloat(column) * 18 + 2, y: CGFloat(rows - 1 - row) * 13 + 2, width: 9, height: 9)).fill()
            }
        }
    }
}
