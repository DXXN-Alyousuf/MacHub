import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What is cut out of a photo, and what is behind it then. The photo itself never changes, so each part can be taken back.
struct PhotoBackground: Equatable {
    enum Fill: String, CaseIterable { case none = "None", colour = "Colour", blur = "Blur", picture = "Picture" }
    struct Other: Equatable {
        let picture: CGImage, name: String
        static func == (a: Other, b: Other) -> Bool { a.picture === b.picture }
    }

    /// Off: the photo has its own background.
    var on = false
    /// The numbers of the subjects that stay.
    var chosen = IndexSet()
    var strokes: [Stroke] = []
    var fill = Fill.none
    /// Red, green and blue from 0 to 1.
    var colour: [CGFloat] = [1, 1, 1]
    var blur = 0.4
    var other: Other?

    var backdrop: Backdrop {
        switch fill {
        case .none: .transparent
        case .colour: .colour(CGColor(srgbRed: colour[0], green: colour[1], blue: colour[2], alpha: 1))
        case .blur: .blur(blur)
        case .picture: other.map { .picture($0.picture) } ?? .transparent
        }
    }
}

/// Cuts out of one photo, and keeps the masks for the next time. Finding and `draw` belong on the editor's queue.
final class PhotoCutter: @unchecked Sendable {
    private let cutout: Cutout
    private var looked = false
    private var mask: (chosen: IndexSet, image: CGImage)?
    /// The mask on the screen with every stroke but the last. While that one is painted, the others needn't be drawn again.
    private var painted: (chosen: IndexSet, strokes: [Stroke], image: CGImage)?

    init(_ picture: CGImage) { cutout = Cutout(picture) }

    /// None is no failure: the brush still works.
    func findSubjects() -> IndexSet {
        if !looked { looked = true; try? cutout.findSubjects() }
        return cutout.subjects
    }
    func middle(of subject: Int) -> CGPoint? { cutout.middles[subject] }
    func subject(at point: CGPoint) -> Int? { cutout.subject(at: point) }

    /// At full size, without the strokes.
    func mask(of chosen: IndexSet) throws -> CGImage {
        if let mask, mask.chosen == chosen { return mask.image }
        let image = try cutout.mask(of: chosen)
        mask = (chosen, image)
        return image
    }

    /// For the screen, as large as `picture`.
    func draw(_ background: PhotoBackground, from picture: CGImage, ghost: Bool) throws -> CGImage {
        let mask = try mask(of: background.chosen), done = Array(background.strokes.dropLast()), w = picture.width, h = picture.height
        if painted.map({ $0.chosen != background.chosen || $0.strokes != done || $0.image.width != w }) ?? true {
            painted = (background.chosen, done, try cutout.touchedUp(mask, done, width: w, height: h).image())
        }
        let all = try cutout.touchedUp(painted!.image, Array(background.strokes.suffix(1)), width: w, height: h).image()
        return try Cutout(picture).render(mask: all, on: background.backdrop, ghost: ghost)
    }

    /// The finished one, on any thread. `mask` is that of the chosen subjects.
    func finish(_ background: PhotoBackground, from picture: CGImage, mask: CGImage) throws -> CGImage {
        let all = try cutout.touchedUp(mask, background.strokes, width: picture.width, height: picture.height).image()
        return try Cutout(picture).render(mask: all, on: background.backdrop)
    }
}

/// Writes the picture when it is dropped somewhere, not when the drag begins.
nonisolated final class PhotoPromise: NSObject, NSFilePromiseProviderDelegate {
    private let name: String, write: (URL) throws -> Void, done: @MainActor () -> Void
    private let queue = OperationQueue()
    private init(_ name: String, _ write: @escaping (URL) throws -> Void, _ done: @escaping @MainActor () -> Void) { (self.name, self.write, self.done) = (name, write, done) }

    /// The provider keeps its delegate only weakly, so it gets it as its user info too.
    static func provider(_ name: String, write: @escaping (URL) throws -> Void, done: @escaping @MainActor () -> Void) -> NSFilePromiseProvider {
        let promise = PhotoPromise(name, write, done), type = UTType(filenameExtension: (name as NSString).pathExtension) ?? .png
        let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: promise)
        provider.userInfo = promise
        return provider
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { name }
    func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { queue }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        DispatchQueue.main.async { ActionRunner.jobs += 1 }
        let result = Result { try write(url) }, done = done
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                ActionRunner.jobs -= 1
                switch result {
                case .success: done()
                case .failure(let error): Toast.show(error.localizedDescription, ok: false)
                }
            }
        }
        if case .failure(let error) = result { completionHandler(error) } else { completionHandler(nil) }
    }
}

/// The part of the photo editor's panel that takes the background away.
struct BackgroundCard: View {
    @Bindable var editor: PhotoEditor
    let toggle: (PhotoEditor.Tool) -> Binding<Bool>
    private var background: PhotoBackground { editor.edit.background }

    var body: some View {
        Card(title: "Background", symbol: "person.and.background.dotted") {
            if background.on {
                if editor.subjects.count > 1 { subjects }
                HStack(spacing: 6) {
                    Toggle(isOn: toggle(.select)) { Text("Select") }
                    Toggle(isOn: toggle(.erase)) { Text("Erase") }
                    Toggle(isOn: toggle(.keep)) { Text("Keep") }
                }
                .toggleStyle(.button)
                switch editor.tool {
                case .select: Hint("Drag the photo out of the window to put it in a folder or another app.")
                case .erase: Hint("Paint over what should go. Pinch or ⌘-scroll to zoom in.")
                case .keep: Hint((editor.subjects.isEmpty ? "No subject found. " : "") + "Paint over what should come back. Pinch or ⌘-scroll to zoom in.")
                default: EmptyView()
                }
                if [.erase, .keep].contains(editor.tool) { Amount(title: "Brush", value: $editor.brush, range: 6...150) }
                fill
                HStack {
                    // Only with these tools, or it would take ⌘C from the text field under Draw.
                    Button("Copy") { editor.copy() }.keyboardShortcut(editor.tool.cuts ? KeyboardShortcut("c") : nil)
                    Spacer()
                    Button("Put It Back") { editor.putBackgroundBack() }.help("Show the photo's own background again")
                }
            } else {
                Button("Remove Background") { editor.removeBackground() }
                Hint("Finds the people and things in the photo. It runs on your Mac.")
            }
        }
    }

    private var subjects: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 34), alignment: .leading)], alignment: .leading) {
                ForEach(editor.subjects, id: \.self) { subject in
                    Toggle(isOn: Binding(get: { background.chosen.contains(subject) }, set: { _ in editor.toggle(subject) })) { Text("\(subject)") }
                        .toggleStyle(.button).accessibilityLabel("Subject \(subject)")
                }
            }
            Hint("Click a number, or the subject in the photo with Select, to keep it or leave it out.")
        }
    }

    @ViewBuilder private var fill: some View {
        let _ = editor.revision      // puts the control back when no picture was chosen
        Picker("New background", selection: Binding(get: { background.fill }, set: { editor.use($0) })) {
            ForEach(PhotoBackground.Fill.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden()
        switch background.fill {
        case .none: Hint("See-through. The squares are only a sign for that.")
        case .colour:
            ColourWell(title: "Colour", colour: background.colour, set: editor.recolour)
        case .blur: Amount(title: "Amount", value: editor.binding(\.background.blur), range: 0...1, editing: editor.slide)
        case .picture:
            HStack {
                Text(background.other?.name ?? "").lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Change…") { editor.chooseOther() }
            }
        }
    }
}
