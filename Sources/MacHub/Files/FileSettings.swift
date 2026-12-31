import SwiftUI

/// What is chosen in Settings → File Editor & Viewer.
@MainActor @Observable
final class FileSettings {
    static let shared = FileSettings()
    @ObservationIgnored private let store: UserDefaults

    /// Files open in Edit and not in View.
    var edits: Bool { didSet { store.set(edits, forKey: "filesEdit") } }
    var recents: Bool { didSet { store.set(recents, forKey: "filesShowRecent") } }
    /// Saving never writes over the file.
    var copies: Bool { didSet { store.set(copies, forKey: "filesCopies") } }
    /// Where converted files go. nil: beside the original.
    var folder: URL? { didSet { store.set(folder?.path, forKey: "filesFolder") } }
    /// STL models, in millimetres. The converter reads them itself, away from the main thread.
    var thickness: Double { didSet { store.set(thickness, forKey: Converter.SolidSize.thicknessKey) } }
    var side: Double { didSet { store.set(side, forKey: Converter.SolidSize.sideKey) } }
    var textSize: Double { didSet { store.set(textSize, forKey: "filesTextSize"); (FileDesk.shared.editor as? TextFileEditor)?.useTextSize() } }
    /// What is behind a cut-out at first.
    var fill: PhotoBackground.Fill { didSet { store.set(fill.rawValue, forKey: "filesCutFill") } }
    var colour: [CGFloat] { didSet { store.set(colour.map(Double.init), forKey: "filesCutColour") } }

    init(_ store: UserDefaults = .standard) {
        self.store = store
        edits = store.bool(forKey: "filesEdit")
        recents = store.object(forKey: "filesShowRecent") as? Bool ?? true
        copies = store.bool(forKey: "filesCopies")
        folder = store.string(forKey: "filesFolder").map { URL(fileURLWithPath: $0, isDirectory: true) }
        let solid = Converter.SolidSize(store)
        (thickness, side) = (solid.thickness, solid.side)
        textSize = store.object(forKey: "filesTextSize") as? Double ?? 14
        fill = store.string(forKey: "filesCutFill").flatMap(PhotoBackground.Fill.init) ?? .none
        let saved = (store.array(forKey: "filesCutColour") as? [Double])?.map { CGFloat($0) } ?? []
        colour = saved.count == 3 ? saved : [1, 1, 1]
    }
}

/// A colour picker for red, green and blue from 0 to 1.
struct ColourWell: View {
    let title: String
    let colour: [CGFloat]
    let set: ([CGFloat]) -> Void

    var body: some View {
        ColorPicker(title, selection: Binding(get: { Color(cgColor: CGColor(srgbRed: colour[0], green: colour[1], blue: colour[2], alpha: 1)) }, set: { set(Self.parts($0)) }), supportsOpacity: false)
    }

    static func parts(_ colour: Color) -> [CGFloat] {
        let c = NSColor(colour).usingColorSpace(.sRGB) ?? .red
        return [c.redComponent, c.greenComponent, c.blueComponent]
    }
}
