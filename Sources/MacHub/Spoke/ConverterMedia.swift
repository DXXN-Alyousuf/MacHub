import AppKit
import AVFoundation
import ImageIO
import ModelIO
import PDFKit
import QuickLookThumbnailing
import SceneKit
import SceneKit.ModelIO
import UniformTypeIdentifiers

/// 3D models, audio, video, iWork previews and Quick Look previews.
enum MediaDocs {
    // MARK: Quick Look preview (any file macOS can preview: Office, 3D, Keynote…)

    static func previewPNG(_ input: URL) throws -> URL {
        let req = QLThumbnailGenerator.Request(fileAt: input, size: CGSize(width: 1024, height: 1024), scale: 1,
                                               representationTypes: .thumbnail)
        let box = Box<CGImage?>(nil)
        let sem = DispatchSemaphore(value: 0)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
            box.value = rep?.cgImage
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 30)
        guard let cg = box.value else { throw Converter.Failure(message: "No preview available for \(input.lastPathComponent)") }
        return try Converter.write(cg, type: .png, to: Converter.outputURL(for: input, ext: "png"))
    }

    final class Box<T>: @unchecked Sendable {
        var value: T
        init(_ v: T) { value = v }
    }

    // MARK: 3D

    static func convert3D(_ input: URL, _ target: String) throws -> URL {
        if target == "png" { return try previewPNG(input) }
        let ext = input.pathExtension.lowercased()
        // macOS knows neither 3MF nor glTF, but STL.
        if ["3mf", "glb", "gltf"].contains(ext) {
            let mesh = try Mesh.read(input)
            if ["stl", "3mf", "glb", "obj"].contains(target) {
                let out = Converter.outputURL(for: input, ext: target)
                try mesh.data(as: target).write(to: out)
                return out
            }
            let dir = try DataDocs.tempDir(), stl = dir.appendingPathComponent("model.stl")
            defer { try? FileManager.default.removeItem(at: dir) }
            try mesh.data(as: "stl").write(to: stl)
            return try Converter.$original.withValue(Converter.original ?? input) { try convert3D(stl, target) }
        }
        if target == "3mf" || target == "glb" {
            if ext == "stl" {
                let out = Converter.outputURL(for: input, ext: target)
                try Mesh.read(input).data(as: target).write(to: out)
                return out
            }
            let dir = try DataDocs.tempDir(), model = dir.appendingPathComponent("model." + ext)
            defer { try? FileManager.default.removeItem(at: dir) }
            try FileManager.default.createSymbolicLink(at: model, withDestinationURL: input)
            let stl = try Converter.apart { try convert3D(model, "stl") }
            return try Converter.$original.withValue(Converter.original ?? input) { try convert3D(stl, target) }
        }
        let out = Converter.outputURL(for: input, ext: target), noShape = Converter.Failure(message: "\(input.lastPathComponent) has no 3D shape in it that can be read")
        do {
            if ["usdz", "dae", "scn"].contains(target) {
                let scene = try SCNScene(url: input, options: nil)
                guard !scene.rootNode.childNodes(passingTest: { node, _ in node.geometry != nil }).isEmpty else { throw noShape }
                guard scene.write(to: out, options: nil, delegate: nil, progressHandler: nil) else {
                    throw Converter.Failure(message: "This Mac couldn't write .\(target)")
                }
            } else {
                let asset: MDLAsset
                if ["dae", "scn"].contains(ext) {
                    asset = MDLAsset(scnScene: try SCNScene(url: input, options: nil))
                } else {
                    guard MDLAsset.canImportFileExtension(ext) else { throw Converter.Failure(message: "This Mac can't read .\(ext) models") }
                    asset = MDLAsset(url: input)
                }
                // What can't be read opens as a model with nothing in it.
                guard asset.childObjects(of: MDLMesh.self).contains(where: { ($0 as? MDLMesh)?.vertexCount ?? 0 > 0 }) else { throw noShape }
                guard MDLAsset.canExportFileExtension(target) else { throw Converter.Failure(message: "This Mac can't write .\(target)") }
                try asset.export(to: out)
            }
        } catch {
            try? FileManager.default.removeItem(at: out)
            throw error
        }
        guard (try? out.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) ?? 0 > 0 else {
            try? FileManager.default.removeItem(at: out)
            throw Converter.Failure(message: "The model came out empty (it may have no meshes)")
        }
        return out
    }

    // MARK: Audio (afconvert)

    static let audioFormats: [String: (file: String, data: String, ext: String, extra: [String])] = [
        "wav": ("WAVE", "LEI16", "wav", []),
        "aiff": ("AIFF", "BEI16", "aiff", []),
        "caf": ("caff", "LEI16", "caf", []),
        "flac": ("flac", "flac", "flac", []),
        "alac": ("m4af", "alac", "m4a", []),
        "aac": ("adts", "aac", "aac", []),
        "m4r": ("m4af", "aac", "m4r", []),
    ]

    static func convertAudio(_ input: URL, _ target: String) throws -> URL {
        guard let f = audioFormats[target] else { throw Converter.Failure(message: "Unknown audio format “\(target)”") }
        var source = input
        var temp: URL?
        defer { if let t = temp { try? FileManager.default.removeItem(at: t.deletingLastPathComponent()) } }
        if Converter.kind(of: input) == .video {
            // Pull the sound track out first (afconvert reads audio files).
            let dir = try DataDocs.tempDir()
            let m4a = dir.appendingPathComponent("audio.m4a")
            try export(input, preset: AVAssetExportPresetAppleM4A, type: .m4a, to: m4a)
            source = m4a
            temp = m4a
        }
        let out = Converter.outputURL(for: input, ext: f.ext)
        do {
            try DataDocs.run("/usr/bin/afconvert", ["-f", f.file, "-d", f.data] + f.extra + [source.path, out.path])
        } catch {
            try? FileManager.default.removeItem(at: out)
            throw error
        }
        return out
    }

    // MARK: Video

    static func export(_ input: URL, preset: String, type: AVFileType, to out: URL) throws {
        try export(AVURLAsset(url: input), name: input.lastPathComponent, preset: preset, type: type, to: out)
    }

    static func export(_ asset: AVAsset, name: String, preset: String, type: AVFileType, to out: URL, metadata: [AVMetadataItem]? = nil) throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw Converter.Failure(message: "Can't export \(name) with that setting")
        }
        if let metadata { session.metadata = metadata }
        session.outputURL = out
        session.outputFileType = session.supportedFileTypes.contains(type) ? type : (session.supportedFileTypes.first ?? type)
        let sem = DispatchSemaphore(value: 0)
        session.exportAsynchronously { sem.signal() }
        while sem.wait(timeout: .now() + 0.25) == .timedOut {
            Converter.progress?(Double(session.progress))
            if Task.isCancelled { session.cancelExport() }
        }
        guard session.status == .completed else {
            try? FileManager.default.removeItem(at: out)
            throw Converter.Failure(message: session.error?.localizedDescription ?? "Export failed")
        }
    }

    static let videoTargets: Set<String> = ["mp4", "mov", "m4v", "hevc", "720p", "1080p", "480p", "m4a", "gif", "png", "jpeg", "wav", "aiff", "caf", "flac", "alac", "aac", "m4r"]

    static func convertVideo(_ input: URL, _ target: String) throws -> URL {
        switch target {
        case "mp4": return try exportVideo(input, AVAssetExportPresetHighestQuality, .mp4, "mp4")
        case "mov": return try exportVideo(input, AVAssetExportPresetHighestQuality, .mov, "mov")
        case "m4v": return try exportVideo(input, AVAssetExportPresetHighestQuality, .m4v, "m4v")
        case "hevc": return try exportVideo(input, AVAssetExportPresetHEVCHighestQuality, .mp4, "mp4")
        case "720p": return try exportVideo(input, AVAssetExportPreset1280x720, .mp4, "mp4")
        case "1080p": return try exportVideo(input, AVAssetExportPreset1920x1080, .mp4, "mp4")
        case "480p": return try exportVideo(input, AVAssetExportPreset640x480, .mp4, "mp4")
        case "m4a": return try exportVideo(input, AVAssetExportPresetAppleM4A, .m4a, "m4a")
        case "gif": return try gif(input)
        case "png", "jpeg": return try frame(input, target)
        default: return try convertAudio(input, target)
        }
    }

    private static func exportVideo(_ input: URL, _ preset: String, _ type: AVFileType, _ ext: String) throws -> URL {
        let out = Converter.outputURL(for: input, ext: ext)
        try export(input, preset: preset, type: type, to: out)
        return out
    }

    private static func generator(_ asset: AVURLAsset, maxSide: CGFloat) -> AVAssetImageGenerator {
        let g = AVAssetImageGenerator(asset: asset)
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: maxSide, height: maxSide)
        g.requestedTimeToleranceBefore = CMTime(seconds: 0.2, preferredTimescale: 600)
        g.requestedTimeToleranceAfter = CMTime(seconds: 0.2, preferredTimescale: 600)
        return g
    }

    /// A still from about a tenth of the way in.
    private static func frame(_ input: URL, _ target: String) throws -> URL {
        let asset = AVURLAsset(url: input)
        let t = CMTime(seconds: max(0, CMTimeGetSeconds(asset.duration) * 0.1), preferredTimescale: 600)
        guard let cg = try? generator(asset, maxSide: 4096).copyCGImage(at: t, actualTime: nil) else {
            throw Converter.Failure(message: "Couldn't read a frame from \(input.lastPathComponent)")
        }
        return try Converter.write(cg, type: target == "png" ? .png : .jpeg, to: Converter.outputURL(for: input, ext: target))
    }

    static let gifSeconds = 10.0
    static func isLongerThanGIF(_ input: URL) -> Bool {
        guard Converter.kind(of: input) == .video else { return false }
        let known = Media.apple.contains(input.pathExtension.lowercased())
        return (known ? CMTimeGetSeconds(AVURLAsset(url: input).duration) : (try? FFmpeg.info(input).seconds) ?? 0) > gifSeconds + 0.1
    }

    /// Animated GIF of the first 10 seconds, 10 frames a second, up to 480 px.
    private static func gif(_ input: URL) throws -> URL {
        let asset = AVURLAsset(url: input)
        let duration = CMTimeGetSeconds(asset.duration)
        guard duration.isFinite, duration > 0 else { throw Converter.Failure(message: "Can't read the length of \(input.lastPathComponent)") }
        let fps = 10.0
        let count = max(1, Int(min(duration, gifSeconds) * fps))
        let gen = generator(asset, maxSide: 480)
        let out = Converter.outputURL(for: input, ext: "gif")
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.gif.identifier as CFString, count, nil) else {
            throw Converter.Failure(message: "Can't create a GIF")
        }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps]] as CFDictionary
        var added = 0
        for i in 0..<count {
            Converter.progress?(Double(i) / Double(count))
            let t = CMTime(seconds: Double(i) / fps, preferredTimescale: 600)
            if let cg = try? gen.copyCGImage(at: t, actualTime: nil) { CGImageDestinationAddImage(dest, cg, frameProps); added += 1 }
        }
        guard added > 0, CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: out)
            throw Converter.Failure(message: "Couldn't make a GIF from \(input.lastPathComponent)")
        }
        return out
    }

    // MARK: Pages, Numbers, Keynote (the preview stored inside the file)

    static func convertIWork(_ input: URL, _ target: String) throws -> URL {
        let dir = try DataDocs.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try DataDocs.unzip(input, into: dir)
        var pdf: URL?, image: URL?
        let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)
        while let u = walker?.nextObject() as? URL {
            let n = u.lastPathComponent.lowercased()
            if n == "preview.pdf", pdf == nil { pdf = u }
            if ["preview.jpg", "preview.jpeg", "preview.png", "thumbnail.jpg", "thumbnail.png"].contains(n), image == nil { image = u }
        }
        let out = Converter.outputURL(for: input, ext: target)
        if target == "pdf", let pdf { try FileManager.default.copyItem(at: pdf, to: out); return out }
        var cg: CGImage?
        if let image, let src = CGImageSourceCreateWithURL(image as CFURL, nil) { cg = CGImageSourceCreateImageAtIndex(src, 0, nil) }
        if cg == nil, let pdf, let page = PDFDocument(url: pdf)?.page(at: 0) {
            let box = page.bounds(for: .mediaBox)
            let img = page.thumbnail(of: CGSize(width: box.width * 2, height: box.height * 2), for: .mediaBox)
            cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        guard let cg else { throw Converter.Failure(message: "\(input.lastPathComponent) has no preview inside it") }
        if target == "pdf" {
            guard let page = PDFPage(image: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))) else {
                throw Converter.Failure(message: "Couldn't build the PDF")
            }
            let doc = PDFDocument()
            doc.insert(page, at: 0)
            guard doc.write(to: out) else { throw Converter.Failure(message: "Couldn't write the PDF") }
            return out
        }
        return try Converter.write(cg, type: target == "png" ? .png : .jpeg, to: out)
    }
}
