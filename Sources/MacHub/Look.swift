import AppKit
import SwiftUI

/// The pie's look for every other window: one sheet of glass, flat pieces with a thin edge on it, and blue for what is
/// chosen. The pie is always dark; these follow the Mac's light or dark mode.
enum Look {
    static let card = color(light: NSColor(white: 1, alpha: 0.6), dark: NSColor(white: 0, alpha: 0.42))
    static let edge = color(light: NSColor(white: 0, alpha: 0.13), dark: NSColor(white: 1, alpha: 0.16))
    /// Over the blur, so that small text stays readable on any wallpaper.
    static let wash = color(light: NSColor(white: 1, alpha: 0.35), dark: NSColor(white: 0, alpha: 0.3))
    static let corner: CGFloat = 12

    private static func color(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }

    /// A window of glass from edge to edge. The title is hidden, but VoiceOver and Mission Control still use it.
    @MainActor static func window(_ title: String, size: NSSize, _ content: some View) -> NSWindow {
        let w = NSWindow(contentViewController: NSHostingController(rootView: content.background(GlassSheet().ignoresSafeArea())))
        w.title = title
        w.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.setContentSize(size)
        return w
    }
}

/// A flat piece that follows light and dark mode, also while it is on screen.
final class Surface: NSView {
    private let fill: NSColor, line: NSColor?
    init(fill: NSColor, line: NSColor?, radius: CGFloat) {
        self.fill = fill; self.line = line
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        if line != nil { layer?.borderWidth = 0.75 }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fill.cgColor
            layer?.borderColor = line?.cgColor
        }
    }

    /// Puts the piece behind everything in `view`, and keeps it as large as `view`.
    func fillBack(of view: NSView) {
        frame = view.bounds
        autoresizingMask = [.width, .height]
        view.addSubview(self, positioned: .below, relativeTo: nil)
    }
}

/// The sheet of glass for AppKit panels. A radius gives it the thin edge too.
class GlassView: NSVisualEffectView {
    init(frame: NSRect = .zero, radius: CGFloat = 0) {
        super.init(frame: frame)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        Surface(fill: Look.wash, line: radius > 0 ? Look.edge : nil, radius: radius).fillBack(of: self)
    }
    required init?(coder: NSCoder) { fatalError() }
}

private struct GlassSheet: NSViewRepresentable {
    func makeNSView(context: Context) -> GlassView { GlassView() }
    func updateNSView(_ view: GlassView, context: Context) {}
}

/// A settings page. macOS's own grouped Form draws its boxes itself and can't take the pie's look.
struct Page<Content: View>: View {
    let title: String
    /// The page that this one belongs to.
    var back: SettingsPane?
    @ViewBuilder var content: Content

    var body: some View {
        ScrollViewReader { proxy in
            scroll.onAppear { reveal(proxy) }.onChange(of: SettingsModel.shared.finds) { reveal(proxy) }
        }
    }

    /// Goes to what was opened from the search, after the page has its size.
    private func reveal(_ proxy: ScrollViewProxy) {
        guard SettingsModel.shared.marking, let found = SettingsModel.shared.found else { return }
        DispatchQueue.main.async {
            proxy.scrollTo("top", anchor: .bottom)      // for a page or a wheel, which are not on the page themselves
            proxy.scrollTo(found, anchor: .center)
        }
    }

    private var scroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let back {
                    Button { SettingsModel.shared.pane = back } label: { Label("Back", systemImage: "chevron.left") }.buttonStyle(.borderless)
                }
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader).id("top")
                content
            }
            .padding([.horizontal, .bottom], 20)
        }
        .toggleStyle(RowToggle()).labeledContentStyle(RowContent())
    }
}

struct Card<Content: View>: View {
    var title: String?
    var symbol: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack(spacing: 6) {
                    if let symbol { Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true) }
                    Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                }
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(RoundedRectangle(cornerRadius: Look.corner, style: .continuous)
            .fill(Color(nsColor: Look.card)).stroke(Color(nsColor: Look.edge), lineWidth: 0.75))
    }
}

/// The name on the left and the control on the right, as in System Settings.
private struct RowContent: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            configuration.label
            Spacer(minLength: 0)
            configuration.content
        }
    }
}

struct RowToggle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 16) {
            configuration.label.accessibilityHidden(true)      // the switch says it
            Spacer(minLength: 0)
            Toggle(isOn: configuration.$isOn) { configuration.label }.labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}

struct Field: View {
    let title: String
    @Binding var text: String
    var prompt: String?
    var axis = Axis.horizontal

    var body: some View {
        LabeledContent {
            TextField(title, text: $text, prompt: prompt.map { Text($0) }, axis: axis)
                .labelsHidden().textFieldStyle(.roundedBorder).frame(maxWidth: 320)
        } label: { Text(title).accessibilityHidden(true) }      // the field says it
    }
}

struct Choice<Value: Hashable, Content: View>: View {
    let title: String
    @Binding var selection: Value
    @ViewBuilder var content: Content

    var body: some View {
        LabeledContent { Picker(title, selection: $selection) { content }.labelsHidden().fixedSize() } label: { Text(title).accessibilityHidden(true) }
    }
}
