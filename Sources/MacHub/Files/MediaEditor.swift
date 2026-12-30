import AVFoundation
import AVKit
import SwiftUI

/// What is done to a video or a sound.
struct MediaEdit: Equatable {
    /// In seconds of the original.
    var start = 0.0
    var end: Double
    var speed = 1.0
    var muted = false

    /// Endings that a cut can be written to.
    static let writes: Set<String> = ["mp4", "mov", "m4v", "mkv", "webm", "avi", "wmv", "mpg", "flv", "ts", "3gp", "mp3", "m4a", "wav", "flac", "aac", "aiff", "ogg", "opus", "caf", "wma", "ac3", "m4r"]

    /// Endings that are cut without loss, as long as the speed stays.
    static let exact: Set<String> = ["mp4", "mov", "m4v", "m4a", "m4r", "mp3", "aac", "ac3", "wav", "aiff", "caf", "flac"]

    func write(_ input: URL, isVideo: Bool, to out: URL) throws {
        let ext = Converter.normalize(out.pathExtension)
        // Apple's own formats are cut without making the picture anew, so nothing is lost.
        if ["mp4", "mov", "m4v", "m4a", "m4r"].contains(ext) {
            do { return try cut(input, isVideo: isVideo, ext, to: out) } catch {
                try? FileManager.default.removeItem(at: out)
                if Task.isCancelled { throw error }
            }
        }
        let info = try FFmpeg.info(input), range = ["-ss", String(format: "%.3f", start), "-t", String(format: "%.3f", end - start)]
        if isVideo, muted, info.video == nil { throw Converter.Failure(message: "Nothing would be left") }
        let ways = isVideo ? Media.movie(ext, info, copies: false) : Media.cut(ext, info, copies: speed == 1)
        _ = try FFmpeg.make(input, out: out, seconds: (end - start) / speed, before: range, tries: ways.map(paced))
    }

    /// The arguments with the speed in them.
    func paced(_ args: [String]) -> [String] {
        var out = args
        if speed != 1 {
            let slower = "setpts=(PTS-STARTPTS)/\(speed)"
            if let i = out.firstIndex(of: "-vf"), i + 1 < out.count { out[i + 1] = slower + "," + out[i + 1] }
            else if !out.contains("-vn"), !out.contains("attached_pic") { out += ["-vf", slower] }
            // Subtitles would keep their old times.
            if let i = out.firstIndex(of: "0:s?") { out.removeSubrange(i - 1...i) }
            // One step of it goes from half to double.
            var rest = speed, steps: [String] = []
            while rest < 0.5 { steps.append("atempo=0.5"); rest /= 0.5 }
            while rest > 2 { steps.append("atempo=2"); rest /= 2 }
            if !muted { out += ["-af", (steps + ["atempo=\(rest)"]).joined(separator: ",")] }
        }
        return muted ? out + ["-an"] : out
    }

    private func cut(_ input: URL, isVideo: Bool, _ ext: String, to out: URL) throws {
        let asset = AVURLAsset(url: input, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]), mix = AVMutableComposition()
        let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 60_000), end: CMTime(seconds: end, preferredTimescale: 60_000))
        for type in (isVideo ? [AVMediaType.video] : []) + (muted ? [] : [.audio]) {
            for track in asset.tracks(withMediaType: type) {
                let part = range.intersection(track.timeRange)
                guard part.duration > .zero, let new = mix.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                try new.insertTimeRange(part, of: track, at: part.start - range.start)
                new.preferredTransform = track.preferredTransform
            }
        }
        guard !mix.tracks.isEmpty else { throw Converter.Failure(message: "Nothing would be left") }
        if speed != 1 { mix.scaleTimeRange(CMTimeRange(start: .zero, duration: mix.duration), toDuration: CMTimeMultiplyByFloat64(mix.duration, multiplier: 1 / speed)) }
        let preset = speed == 1 ? AVAssetExportPresetPassthrough : isVideo ? AVAssetExportPresetHighestQuality : AVAssetExportPresetAppleM4A
        try MediaDocs.export(mix, name: input.lastPathComponent, preset: preset, type: ext == "mov" ? .mov : ext == "m4v" ? .m4v : ["m4a", "m4r"].contains(ext) ? .m4a : .mp4, to: out, metadata: asset.metadata)
    }
}

/// Cut, speed up, slow down and silence a video or a sound.
@MainActor @Observable
final class MediaEditor: NSObject, FileEditor {
    struct Loaded { let playable: URL, seconds: Double, isVideo: Bool; var subtitles = false }

    let copyOnly: String?
    let ext: String
    let seconds: Double
    let isVideo: Bool
    private let subtitles: Bool
    private(set) var edit: MediaEdit
    private(set) var position = 0.0
    private(set) var savingFrame = false
    private var history = History<(old: MediaEdit, new: MediaEdit)>()

    @ObservationIgnored private let source: URL
    @ObservationIgnored let player: AVPlayer
    @ObservationIgnored private var before: MediaEdit?
    @ObservationIgnored private var observer: Any?

    var version: Int { history.version }
    /// What saving costs, or nil.
    var loss: String? {
        let anew = edit.speed != 1 || !MediaEdit.exact.contains(Converter.normalize(ext)) ? "\(isVideo ? "Picture and sound are" : "The sound is") made anew for this, which costs a little quality." : nil
        let all = [anew, subtitles ? "The subtitles in this file can't come along." : nil].compactMap { $0 }
        return all.isEmpty ? nil : all.joined(separator: " ")
    }
    var canUndo: Bool { history.canUndo }
    var canRedo: Bool { history.canRedo }

    /// What macOS can't play is made playable first. `work` is a folder for that.
    nonisolated static func load(_ url: URL, isVideo: Bool, work: URL) throws -> Loaded {
        let playable = Media.apple.contains(url.pathExtension.lowercased()) && AVURLAsset(url: url).isPlayable ? url : try Media.playable(url, in: work)
        let seconds = CMTimeGetSeconds(AVURLAsset(url: playable, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]).duration)
        guard seconds.isFinite, seconds > 0.05 else { throw Converter.Failure(message: "\(url.lastPathComponent) has no length, so it can't be cut") }
        let words = playable == url && [AVMediaType.subtitle, .text, .closedCaption].contains { !AVURLAsset(url: url).tracks(withMediaType: $0).isEmpty }
        return Loaded(playable: playable, seconds: seconds, isVideo: isVideo, subtitles: words)
    }

    init(_ loaded: Loaded, source: URL) {
        self.source = source
        seconds = loaded.seconds
        isVideo = loaded.isVideo
        subtitles = loaded.subtitles
        edit = MediaEdit(end: loaded.seconds)
        let own = source.pathExtension.lowercased(), can = MediaEdit.writes.contains(Converter.normalize(own))
        ext = can ? own : loaded.isVideo ? "mp4" : "m4a"
        copyOnly = can ? nil : "Mac Hub can't write .\(own), so your changes go into a new .\(loaded.isVideo ? "mp4" : "m4a") file."
        player = AVPlayer(url: loaded.playable)
        super.init()
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.moved(to: CMTimeGetSeconds(time)) }
        }
    }

    func close() {
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        player.replaceCurrentItem(with: nil)
    }

    private func moved(to time: Double) {
        position = min(max(time, 0), seconds)
        // Playing ends where the cut does.
        if player.rate > 0, time >= edit.end, time < edit.end + 0.5 { player.pause() }
    }

    // MARK: Changes

    func change(_ how: (inout MediaEdit) -> Void) {
        let old = edit
        how(&edit)
        if edit != old { history.add((old, edit)); follow() }
    }

    /// While a handle or a slider moves. Letting go makes one step of it.
    func slide(_ on: Bool) {
        if on { before = before ?? edit; return }
        guard let old = before else { return }
        before = nil
        if edit != old { history.add((old, edit)) }
    }

    /// The least that can be left.
    private var least: Double { min(0.1, seconds / 2) }

    func setStart(_ t: Double) { edit.start = min(max(t, 0), edit.end - least); seek(edit.start) }
    func setEnd(_ t: Double) { edit.end = max(min(t, seconds), edit.start + least); seek(edit.end) }

    func undo() { if let s = history.undo() { edit = s.old; follow() } }
    func redo() { if let s = history.redo() { edit = s.new; follow() } }

    private func follow() {
        player.isMuted = edit.muted
        player.defaultRate = Float(edit.speed)
        if player.rate > 0 { player.rate = Float(edit.speed) }
    }

    func seek(_ t: Double) { player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }

    func playCut() {
        seek(edit.start)
        player.rate = Float(edit.speed)
    }

    func saveFrame() {
        guard !savingFrame else { return }
        savingFrame = true
        let source = source, at = position
        ActionRunner.jobs += 1
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try Media.frame(source, at: at) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    ActionRunner.jobs -= 1
                    self?.savingFrame = false
                    switch result {
                    case .success(let url): Toast.show("Saved \(url.lastPathComponent)")
                    case .failure(let error): Toast.show(error.localizedDescription, ok: false)
                    }
                }
            }
        }
    }

    func output() throws -> (URL) throws -> Void {
        player.pause()
        let edit = edit, source = source, isVideo = isVideo
        return { try edit.write(source, isVideo: isVideo, to: $0) }
    }

    func saved(over: Bool) {
        guard over else { return }
        // The file is another one now, with another length.
        FileDesk.shared.reopen()
    }

    // MARK: Views

    var canvas: AnyView { AnyView(Canvas(editor: self)) }
    var panel: AnyView { AnyView(Panel(editor: self)) }

    nonisolated static func clock(_ t: Double) -> String {
        let tenths = Int((max(t, 0) * 10).rounded()), s = tenths / 10
        return (s >= 3600 ? "\(s / 3600):" + String(format: "%02d", s / 60 % 60) : "\(s / 60)") + String(format: ":%02d.%d", s % 60, tenths % 10)
    }

    private struct Player: NSViewRepresentable {
        let player: AVPlayer
        func makeNSView(context: Context) -> AVPlayerView {
            let view = AVPlayerView()
            view.player = player
            view.controlsStyle = .inline
            return view
        }
        func updateNSView(_ view: AVPlayerView, context: Context) {}
        static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) { view.player = nil }
    }

    private struct Canvas: View {
        let editor: MediaEditor

        var body: some View {
            VStack(spacing: 12) {
                Player(player: editor.player)
                CutBar(editor: editor).frame(height: 44).padding(.horizontal, 12)
                HStack {
                    Text(MediaEditor.clock(editor.edit.start))
                    Spacer()
                    Text("\(MediaEditor.clock((editor.edit.end - editor.edit.start) / editor.edit.speed)) long").foregroundStyle(.secondary)
                    Spacer()
                    Text(MediaEditor.clock(editor.edit.end))
                }
                .font(.callout.monospacedDigit()).padding(.horizontal, 12)
            }
            .padding(.bottom, 12)
        }
    }

    /// The whole length, with a handle at each end of the part that stays.
    private struct CutBar: View {
        let editor: MediaEditor

        var body: some View {
            GeometryReader { space in
                let width = max(space.size.width - 24, 1), height = space.size.height
                let x = { (t: Double) in 12 + width * t / editor.seconds }
                let time = { (p: CGFloat) in (p - 12) / width * editor.seconds }
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: Look.card)).stroke(Color(nsColor: Look.edge))
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { editor.seek(min(max(time($0.location.x), 0), editor.seconds)) })
                    Rectangle().fill(Color.accentColor.opacity(0.3)).frame(width: max(x(editor.edit.end) - x(editor.edit.start), 0), height: height)
                        .offset(x: x(editor.edit.start)).allowsHitTesting(false)
                    Rectangle().fill(Color.primary).frame(width: 2, height: height).offset(x: x(editor.position) - 1).allowsHitTesting(false)
                    handle("Start", editor.edit.start, height, x(editor.edit.start) - 12) { editor.setStart(time($0)) }
                    handle("End", editor.edit.end, height, x(editor.edit.end)) { editor.setEnd(time($0)) }
                }
                .coordinateSpace(name: "cut")
            }
        }

        private func handle(_ name: String, _ value: Double, _ height: CGFloat, _ x: CGFloat, _ set: @escaping (CGFloat) -> Void) -> some View {
            RoundedRectangle(cornerRadius: 4).fill(Color.accentColor)
                .overlay(RoundedRectangle(cornerRadius: 1).fill(.white).frame(width: 2, height: 16))
                .frame(width: 12, height: height)
                .offset(x: x)
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("cut")).onChanged { editor.slide(true); set($0.location.x) }.onEnded { _ in editor.slide(false) })
                .accessibilityElement().accessibilityLabel(name).accessibilityValue(MediaEditor.clock(value))
                .accessibilityAdjustableAction { direction in
                    let by = direction == .increment ? 1.0 : -1.0
                    editor.slide(true)
                    if name == "Start" { editor.setStart(value + by) } else { editor.setEnd(value + by) }
                    editor.slide(false)
                }
        }
    }

    private struct Panel: View {
        let editor: MediaEditor

        var body: some View {
            Card(title: "Cut", symbol: "scissors") {
                HStack {
                    Button("Start Here") { let t = editor.position; editor.slide(true); editor.setStart(t); editor.slide(false) }
                    Button("End Here") { let t = editor.position; editor.slide(true); editor.setEnd(t); editor.slide(false) }
                }
                Button("Play the Cut") { editor.playCut() }
                Hint("Drag the blue handles, or stop the player at the right place and use the buttons.")
            }
            Card(title: "Speed and sound", symbol: "speedometer") {
                Choice(title: "Speed", selection: Binding(get: { editor.edit.speed }, set: { new in editor.change { $0.speed = new } })) {
                    ForEach([0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 4], id: \.self) { Text($0 == 1 ? "Normal" : "\($0.formatted())×").tag($0) }
                }
                if editor.isVideo {
                    Toggle("No sound", isOn: Binding(get: { editor.edit.muted }, set: { new in editor.change { $0.muted = new } })).toggleStyle(RowToggle())
                }
            }
            if let loss = editor.loss { Hint(loss) }
            if editor.isVideo {
                Card(title: "Picture", symbol: "photo") {
                    HStack {
                        Button("Save This Frame") { editor.saveFrame() }
                        if editor.savingFrame { ProgressView().controlSize(.small) }
                    }
                    Hint("Saves what the player shows as a PNG beside the video.")
                }
            }
        }
    }
}
