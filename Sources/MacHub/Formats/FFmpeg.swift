import Foundation
import os

/// The FFmpeg inside the app (Contents/Helpers), for formats that macOS can't read or write itself.
/// Media files are a favourite way in for attackers, so it runs shut in: no network, no other files, no other programs.
enum FFmpeg {
    struct Info {
        var seconds: Double?
        var video: String?, audio: String?
        var size = CGSize.zero, fps = 30.0
        /// 8-bit 4:2:0, the only kind that players and Apple's decoders all take.
        var plainPixels = true
        /// The "video" is only a cover picture.
        var cover = false
    }

    static let tool: URL? = {
        let inApp = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ffmpeg")
        if FileManager.default.isExecutableFile(atPath: inApp.path) { return inApp }
        #if DEBUG
        let built = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../tools/ffmpeg/out/ffmpeg").standardizedFileURL
        if FileManager.default.isExecutableFile(atPath: built.path) { return built }
        #endif
        return nil
    }()

    /// The last rule that fits counts.
    private static let sandbox = """
    (version 1)
    (allow default)
    (deny network*)
    (deny appleevent-send)
    (deny process-fork)
    (deny process-exec*)
    (allow process-exec* (literal (param "TOOL")))
    (deny file-write*)
    (allow file-write* (subpath (param "WORK")) (literal "/dev/null"))
    (deny file-read-data (subpath "/Users") (subpath "/Volumes") (subpath (param "HOME")))
    (allow file-read-data (literal (param "INPUT")) (subpath (param "WORK")) (literal (param "TOOL")))
    """

    private static let running = OSAllocatedUnfairLock(initialState: Set<pid_t>())
    /// Nothing may keep working after Mac Hub quits.
    static func stopAll() { running.withLock { $0 }.forEach { kill($0, SIGKILL) } }

    /// The sandbox compares real paths, and /tmp is a link to /private/tmp.
    static func realPath(_ url: URL) -> String {
        guard let p = realpath(url.path, nil) else { return url.path }
        defer { free(p) }
        return String(cString: p)
    }

    /// Runs FFmpeg on one file. Gives what it wrote to its log.
    private static func launch(_ args: [String], input: URL, work: URL, seconds: Double?) throws -> (ok: Bool, log: String) {
        guard let tool else { throw Converter.Failure(message: "A part of Mac Hub is missing. Install it again") }
        let log = work.appendingPathComponent("ffmpeg.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let errors = try FileHandle(forWritingTo: log), output = Pipe(), p = Process()
        defer { try? errors.close() }
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        p.arguments = ["TOOL": realPath(tool), "WORK": realPath(work), "INPUT": realPath(input), "HOME": realPath(FileManager.default.homeDirectoryForCurrentUser)]
            .flatMap { ["-D", "\($0.key)=\($0.value)"] } + ["-p", sandbox, realPath(tool), "-hide_banner", "-nostdin", "-nostats", "-progress", "pipe:1"] + args
        p.environment = ["PATH": "/usr/bin:/bin"]
        p.currentDirectoryURL = work
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = output
        p.standardError = errors
        try p.run()
        let pid = p.processIdentifier, reader = output.fileHandleForReading
        running.withLock { _ = $0.insert(pid) }
        defer { running.withLock { _ = $0.remove(pid) } }
        var heard = Date(), rest = "", stopped: Error?
        while true {
            var wait = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&wait, 1, 250)
            if Task.isCancelled { stopped = CancellationError() }
            // It reports twice a second, also when a file is hard work. Silence means that the file has it stuck.
            else if Date().timeIntervalSince(heard) > 90 { stopped = Converter.Failure(message: "\(input.lastPathComponent) couldn't be read to the end") }
            if stopped != nil { kill(pid, SIGKILL); break }
            guard ready > 0 else { continue }
            let data = reader.availableData
            if data.isEmpty { break }
            heard = Date()
            rest += String(decoding: data, as: UTF8.self)
            var lines = rest.components(separatedBy: "\n")
            rest = String(lines.removeLast().suffix(4096))
            if let seconds, seconds > 0, let us = lines.last(where: { $0.hasPrefix("out_time_us=") }).flatMap({ Double($0.dropFirst(12)) }) {
                Converter.progress?(min(max(us / 1_000_000 / seconds, 0), 1))
            }
        }
        p.waitUntilExit()
        if let stopped { throw stopped }
        let text = (try? FileHandle(forReadingFrom: log)).flatMap { h in try? h.read(upToCount: 1 << 20) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
        return (p.terminationStatus == 0, text)
    }

    /// What is in the file.
    static func info(_ input: URL) throws -> Info {
        let work = try DataDocs.tempDir()
        defer { try? FileManager.default.removeItem(at: work) }
        let log = try launch(["-i", "file:" + realPath(input)], input: input, work: work, seconds: nil).log
        let info = read(log)
        guard info.video != nil || info.audio != nil else { throw Converter.Failure(message: "\(input.lastPathComponent) is damaged, or not what its name says") }
        return info
    }

    static func read(_ log: String) -> Info {
        func match(_ pattern: String, _ s: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern: pattern), let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
            return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
        }
        var info = Info()
        if let t = match(#"Duration: (\d+):(\d+):(\d+\.?\d*)"#, log), let h = Double(t[0]), let m = Double(t[1]), let s = Double(t[2]) { info.seconds = h * 3600 + m * 60 + s }
        for line in log.split(separator: "\n").map(String.init) where line.contains("Stream #") {
            if info.video == nil, let v = match(#"Stream #\d+:\d+.*?: Video: ([a-z0-9_]+)"#, line), v[0] != "none" {
                info.video = v[0]
                info.cover = line.contains("(attached pic)")
                info.plainPixels = line.contains("yuv420p(") || line.contains("yuv420p,") || line.contains("yuvj420p")
                if let s = match(#", (\d{1,5})x(\d{1,5})"#, line), let w = Double(s[0]), let h = Double(s[1]) { info.size = CGSize(width: w, height: h) }
                if let f = match(#"([\d.]+) fps"#, line).flatMap({ Double($0[0]) }), f > 0 { info.fps = f }
            }
            if info.audio == nil, let a = match(#"Stream #\d+:\d+.*?: Audio: ([a-z0-9_]+)"#, line), a[0] != "none" { info.audio = a[0] }
        }
        return info
    }

    /// One new file, made in a place of its own and then moved beside the original. Each set of arguments is tried until one works.
    static func make(_ input: URL, out: URL, seconds: Double?, before: [String] = [], tries: [[String]]) throws -> URL {
        let work = try DataDocs.tempDir()
        defer { try? FileManager.default.removeItem(at: work) }
        let made = work.appendingPathComponent("out." + out.pathExtension)
        var log = ""
        for args in tries {
            try? FileManager.default.removeItem(at: made)
            let r = try launch(["-y"] + before + ["-i", "file:" + realPath(input)] + args + ["file:" + realPath(work) + "/" + made.lastPathComponent], input: input, work: work, seconds: seconds)
            let size = (try? FileManager.default.attributesOfItem(atPath: made.path))?[.size] as? Int ?? 0
            if r.ok, size > 0 {
                try FileManager.default.moveItem(at: made, to: out)
                return out
            }
            log = r.log
        }
        throw Converter.Failure(message: reason(log, input))
    }

    static func reason(_ log: String, _ input: URL) -> String {
        let name = input.lastPathComponent
        if log.contains("No space left on device") { return "The disk is full" }
        if log.contains("Operation not permitted") && log.contains("Error opening input") { return "Mac Hub isn't allowed to read \(name)" }
        if log.contains("Output file does not contain any stream") || log.contains("matches no streams") { return "\(name) has no sound or picture for that" }
        if log.contains("Invalid data found") || log.contains("moov atom not found") || log.contains("could not find codec parameters") { return "\(name) is damaged, or not what its name says" }
        return "\(name) couldn't be converted"
    }
}

/// Sound, video and pictures through FFmpeg.
enum Media {
    /// Endings that FFmpeg reads, and macOS mostly doesn't.
    static let video: Set<String> = ["mkv", "webm", "avi", "divx", "wmv", "asf", "flv", "f4v", "mpg", "mpeg", "mpe", "m1v", "m2v", "vob", "mts", "m2ts", "m2t", "mod", "tod",
                                     "3gp", "3g2", "ogv", "ogm", "rm", "rmvb", "dv", "mxf", "wtv", "amv", "y4m", "mjpeg", "mjpg", "nut", "ivf", "roq", "bik", "nsv"]
    static let audio: Set<String> = ["ogg", "oga", "opus", "spx", "wma", "mka", "weba", "amr", "awb", "ape", "tta", "wv", "mpc", "dsf", "dff", "au", "snd", "voc", "w64", "ra", "dts", "thd",
                                     "mp1", "mp2", "mp3", "m4b", "ac3", "eac3", "gsm", "adx", "aax", "aa", "tak", "shn", "sln"]
    static let pictures: Set<String> = ["qoi", "pcx", "dds", "xwd", "xpm", "xbm", "ppm", "pgm", "pbm", "pnm", "pam", "pfm", "dpx", "ras", "sun", "sgi", "wbmp", "farbfeld", "ff", "cur"]
    /// Pictures that only FFmpeg can write.
    static let writes: Set<String> = ["webp", "ppm", "qoi", "pcx"]

    /// What Apple's own tools read. Those are quicker, so they go first.
    static let apple: Set<String> = ["mp4", "m4v", "mov", "qt", "m4a", "m4b", "mp3", "aac", "wav", "wave", "aif", "aiff", "aifc", "caf", "flac", "ac3", "eac3", "3gp", "3g2", "au", "snd"]

    /// ".ts" is a TV recording or TypeScript. A recording has the letter G every 188 bytes.
    static func isTransportStream(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url), let d = try? h.read(upToCount: 1024) else { return false }
        try? h.close()
        return d.count >= 377 && (0..<188).contains { d[$0] == 0x47 && d[$0 + 188] == 0x47 && ($0 + 376 >= d.count || d[$0 + 376] == 0x47) }
    }

    static func fileExtension(_ target: String) -> String {
        switch target { case "alac": return "m4a"; case "hevc", "1080p", "720p", "480p": return "mp4"; default: return target }
    }

    static func convert(_ input: URL, _ target: String) throws -> URL {
        let info = try FFmpeg.info(input), out = Converter.outputURL(for: input, ext: fileExtension(target))
        if let sound = sound(target) {
            guard info.audio != nil else { throw Converter.Failure(message: "\(input.lastPathComponent) has no sound") }
            // A song keeps its cover, where the new kind of file can hold one.
            let cover = info.cover && ["mp3", "flac", "m4a", "alac"].contains(target) ? [["-map", "0:a:0", "-map", "0:v:0", "-c:v", "copy", "-disposition:v", "attached_pic"] + sound] : []
            return try FFmpeg.make(input, out: out, seconds: info.seconds, tries: cover + [["-map", "0:a:0", "-vn", "-sn", "-dn"] + sound])
        }
        guard info.video != nil, !info.cover else { throw Converter.Failure(message: "\(input.lastPathComponent) has no picture in it") }
        if target == "png" || target == "jpeg" {
            let at = String(format: "%.3f", (info.seconds ?? 0) * 0.1)
            return try FFmpeg.make(input, out: out, seconds: nil, before: ["-ss", at], tries: [["-map", "0:v:0", "-frames:v", "1", "-update", "1", "-q:v", "2"]])
        }
        if target == "gif" || target == "webp" {
            let first = ["-t", String(MediaDocs.gifSeconds), "-map", "0:v:0"]
            return try FFmpeg.make(input, out: out, seconds: min(info.seconds ?? MediaDocs.gifSeconds, MediaDocs.gifSeconds), tries: [target == "webp"
                ? first + ["-vf", "fps=12,scale='min(640,iw)':-2:flags=lanczos", "-c:v", "libwebp_anim", "-q:v", "70", "-loop", "0"]
                : first + ["-vf", "fps=10,scale='min(480,iw)':-1:flags=lanczos,split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse", "-loop", "0"]])
        }
        return try FFmpeg.make(input, out: out, seconds: info.seconds, tries: movie(target, info))
    }

    static func sound(_ target: String) -> [String]? {
        switch target {
        case "mp3": return ["-c:a", "libmp3lame", "-q:a", "2", "-id3v2_version", "3"]
        case "ogg": return ["-c:a", "libvorbis", "-q:a", "6"]
        case "opus": return ["-c:a", "libopus", "-b:a", "160k"]
        case "wma": return ["-c:a", "wmav2", "-b:a", "192k", "-ar", "44100", "-ac", "2"]
        case "ac3": return ["-c:a", "ac3", "-b:a", "384k"]
        case "m4a", "m4r": return ["-c:a", "aac", "-b:a", "256k", "-f", "ipod"]
        case "alac": return ["-c:a", "alac", "-f", "ipod"]
        case "aac": return ["-c:a", "aac", "-b:a", "256k", "-f", "adts"]
        case "wav": return ["-c:a", "pcm_s16le"]
        case "aiff": return ["-c:a", "pcm_s16be"]
        case "caf": return ["-c:a", "pcm_s16le"]
        case "flac": return ["-c:a", "flac"]
        default: return nil
        }
    }

    /// Ways to cut a sound, best first: as it is, with its cover, and in the quality that it has.
    static func cut(_ target: String, _ info: FFmpeg.Info, copies: Bool) -> [[String]] {
        let codec = info.audio ?? "", plain = sound(target) ?? []
        var ways: [[String]] = []
        // These are rows of small pieces, so one can be cut off after any of them.
        if copies, codec == target, ["mp3", "aac", "ac3"].contains(target) { ways.append(["-c:a", "copy"] + (target == "mp3" ? ["-id3v2_version", "3"] : target == "aac" ? ["-f", "adts"] : [])) }
        // 24 bits stay 24 bits.
        if ["wav", "aiff", "caf"].contains(target), codec.hasPrefix("pcm_") || (codec == "alac" && target == "caf") { ways.append(["-c:a", codec]) }
        ways.append(plain)
        let base = ["-map", "0:a:0", "-sn", "-dn"], cover = ["-map", "0:v:0", "-c:v", "copy", "-disposition:v", "attached_pic"]
        return (info.cover && ["mp3", "flac", "m4a", "m4r"].contains(target) ? ways.map { base + cover + $0 } : []) + ways.map { base + ["-vn"] + $0 }
    }

    /// Something that macOS can play, made in `folder`: the same data in another box if it can be, or else a small video.
    static func playable(_ input: URL, in folder: URL, first seconds: Double? = nil) throws -> URL {
        let info = try FFmpeg.info(input), name = UUID().uuidString, limit = seconds.map { ["-t", String($0)] } ?? []
        guard info.video != nil, !info.cover else {
            return try FFmpeg.make(input, out: folder.appendingPathComponent(name + ".m4a"), seconds: info.seconds, tries: [["-map", "0:a:0", "-vn"] + (sound("m4a") ?? [])])
        }
        let ways = movie("mp4", info), copies = ways.count > 1 ? [ways[0]] : []
        return try FFmpeg.make(input, out: folder.appendingPathComponent(name + ".mp4"), seconds: seconds ?? info.seconds, tries: copies + movie("720p", info).map { limit + $0 })
    }

    /// One picture of a video, beside it.
    static func frame(_ input: URL, at time: Double) throws -> URL {
        let out = Converter.uniqueURL(dir: input.deletingLastPathComponent(), base: input.deletingPathExtension().lastPathComponent + " (frame)", ext: "png")
        // Right at the end there may be no picture any more.
        for t in [time, max(0, time - 0.2), max(0, time - 1)] {
            if let made = try? FFmpeg.make(input, out: out, seconds: nil, before: ["-ss", String(format: "%.3f", t)], tries: [["-map", "0:v:0", "-frames:v", "1", "-update", "1"]]) { return made }
        }
        throw Converter.Failure(message: "Couldn't read that frame")
    }

    /// Ways to make a video, best first: copying what is there loses nothing and takes seconds. Without `copies`, all of it is made anew.
    static func movie(_ target: String, _ info: FFmpeg.Info, copies: Bool = true) -> [[String]] {
        copies ? ways(target, info) : ways(target, info, own: true).filter { !$0.contains("copy") || $0.contains("0:s?") && $0.contains("-b:v") }
    }

    /// `own`: the file already is of this kind and is only cut, so it isn't made smaller as well.
    private static func ways(_ target: String, _ info: FFmpeg.Info, own: Bool = false) -> [[String]] {
        let base = ["-map", "0:v:0", "-map", "0:a:0?", "-sn", "-dn"], w = max(info.size.width, 16), h = max(info.size.height, 16), fps = min(max(info.fps, 1), 60)
        func fit(_ width: Int, _ height: Int) -> [String] {
            ["-vf", "scale='min(\(width),iw)':'min(\(height),ih)':force_original_aspect_ratio=decrease:force_divisible_by=2,format=yuv420p"]
        }
        /// H.264 and HEVC come from macOS. It wants to be told how many bits a second to spend.
        func apple(_ codec: String, _ width: Int = 4096, _ height: Int = 4096) -> [String] {
            let scale = min(1, Double(width) / w, Double(height) / h), pixels = w * h * scale * scale
            let bits = Int(min(max(pixels * fps * (codec == "hevc" ? 0.08 : 0.13), 600_000), 60_000_000))
            return ["-c:v", codec + "_videotoolbox", "-allow_sw", "1", "-b:v", String(bits)] + (codec == "hevc" ? ["-tag:v", "hvc1"] : []) + fit(width, height)
        }
        let aac = ["-c:a", "aac", "-b:a", "192k"], rate = ["-r", String(format: "%.3f", fps)]
        let copyVideo = ["h264", "hevc"].contains(info.video ?? "") && info.plainPixels ? ["-c:v", "copy"] + (info.video == "hevc" ? ["-tag:v", "hvc1"] : []) : nil
        let copyAudio = ["aac", "mp3", "ac3", "alac"].contains(info.audio ?? "") ? ["-c:a", "copy"] : aac
        let start = ["-movflags", "+faststart"], most = own ? 4096 : 1920
        switch target {
        case "mp4", "mov", "m4v":
            return [copyVideo.map { base + $0 + copyAudio + start }, base + apple("h264") + aac + start].compactMap { $0 }
        case "hevc": return [base + apple("hevc") + aac + start]
        case "1080p": return [base + apple("h264", 1920, 1080) + aac + start]
        case "720p": return [base + apple("h264", 1280, 720) + aac + start]
        case "480p": return [base + apple("h264", 854, 480) + aac + start]
        case "3gp": return [base + (own ? apple("h264") : apple("h264", 640, 480)) + ["-c:a", "aac", "-b:a", "128k", "-ac", "2"]]
        case "mkv":
            // Holds nearly everything, so all the sound tracks and subtitles come along.
            let every = ["-map", "0:v:0", "-map", "0:a?", "-map", "0:s?", "-dn"], all = every + ["-c", "copy"]
            return own ? [every + apple("h264") + aac + ["-c:s", "copy"], base + apple("h264") + aac] : [all, all + ["-c:s", "srt"], base + ["-c", "copy"], base + apple("h264") + aac]
        case "flv": return [base + apple("h264") + ["-c:a", "aac", "-b:a", "192k", "-ar", "44100"]]
        case "ts": return [copyVideo.map { base + $0.prefix(2) + aac }, base + apple("h264") + aac].compactMap { $0 }
        case "webm":
            let copy = ["vp8", "vp9", "av1"].contains(info.video ?? "") && ["opus", "vorbis", ""].contains(info.audio ?? "") ? [base + ["-c", "copy"]] : []
            return copy + [base + ["-c:v", "libvpx-vp9", "-b:v", "0", "-crf", "32", "-deadline", "good", "-cpu-used", "5", "-row-mt", "1", "-tile-columns", "2"] + fit(3840, 3840) + ["-c:a", "libopus", "-b:a", "160k"]]
        case "avi": return [base + ["-c:v", "mpeg4", "-vtag", "xvid", "-q:v", "3"] + rate + fit(most, most) + ["-c:a", "libmp3lame", "-q:a", "2", "-ac", "2"]]
        case "wmv": return [base + ["-c:v", "wmv2", "-q:v", "3"] + rate + fit(most, most) + ["-c:a", "wmav2", "-b:a", "192k", "-ar", "44100", "-ac", "2"]]
        case "mpg":
            // MPEG-2 knows these speeds only.
            let known = [24000 / 1001.0: "24000/1001", 24: "24", 25: "25", 30000 / 1001.0: "30000/1001", 30: "30", 50: "50", 60000 / 1001.0: "60000/1001", 60: "60"]
            let nearest = known.min { abs($0.key - fps) < abs($1.key - fps) }!.value
            return [base + ["-c:v", "mpeg2video", "-q:v", "3", "-maxrate", "20M", "-bufsize", "8M", "-r", nearest] + fit(1920, 1088) + ["-c:a", "mp2", "-b:a", "256k", "-ar", "48000", "-ac", "2"]]
        default: return []
        }
    }
}
